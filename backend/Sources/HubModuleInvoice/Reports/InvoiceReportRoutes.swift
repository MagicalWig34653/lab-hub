import Vapor
import Fluent
import SQLKit
import HubCore

// WP-R7: Berichte `reports/euer` und `reports/vat`. Reine Berechnung aus den gespeicherten Daten (kein gespeicherter Zustand, auf jeder Instanz gleich).
// Die Routen laden finale Belege, aktive Zuordnungen und Ausgaben des Zeitraums in der Mandantenwährung und rechnen mit `InvoiceReportCalculator`.

enum InvoiceReportRoutes {
    private static func period(_ req: Request, allowYear: Bool) throws -> InvoiceReportPeriod {
        let raw: String? = req.query["period"] ?? (allowYear ? req.query["year"] : nil)
        guard let raw else { throw InvoiceError.invalid("period", "required") }
        guard let p = InvoiceReportPeriod.parse(raw) else { throw InvoiceError.invalid("period") }
        return p
    }

    private static func dec(_ row: any SQLRow, _ column: String) throws -> Decimal {
        guard let d = InvoiceDecimal.parse(try row.decode(column: column, as: String.self)) else { throw Abort(.internalServerError) }
        return d
    }

    /// Lädt alles, was den Zeitraum berühren kann; die Zeitregeln selbst stehen nur im Rechenkern.
    static func load(tenant: UUID, period p: InvoiceReportPeriod, includeAssignedYears: Bool = false, on s: any SQLDatabase) async throws -> (InvoiceReportInput, String) {
        let currency = try await s.raw("SELECT currency FROM invoice_settings WHERE tenant_id = \(bind: tenant)").first()?.decode(column: "currency", as: String.self) ?? "EUR"
        let inPeriod: (String) -> SQLQueryString = { col in "\(unsafeRaw: col) BETWEEN \(bind: p.from)::text::date AND \(bind: p.to)::text::date" }
        let paidInPeriod: (String, String) -> SQLQueryString = { col, assignedYear in
            let normal = inPeriod(col)
            guard includeAssignedYears else { return normal }
            return """
                (\(normal) OR (\(unsafeRaw: assignedYear) IS NOT NULL AND \(unsafeRaw: col)
                BETWEEN \(bind: p.from)::text::date - 10 AND \(bind: p.to)::text::date + 10))
                """
        }
        var input = InvoiceReportInput()
        input.settings = try await InvoiceReportingSettings.load(tenant: tenant, on: s)
        var aq: SQLQueryString = """
            SELECT upper(a.id::text) AS id, upper(a.payment_id::text) AS pid, upper(a.document_id::text) AS did, p.paid_on::text AS paid_on, a.amount::text AS amount, a.skonto_amount::text AS skonto, p.direction, y.assigned_year
            FROM invoice_payment_allocations a JOIN invoice_payments p ON p.id = a.payment_id AND p.tenant_id = a.tenant_id
            LEFT JOIN invoice_payment_report_years y ON y.tenant_id = p.tenant_id AND y.payment_id = p.id
            WHERE a.tenant_id = \(bind: tenant) AND a.revoked_at IS NULL AND p.voided_at IS NULL AND p.currency = \(bind: currency) AND
            """
        aq += " ("; aq += paidInPeriod("p.paid_on", "y.assigned_year")
        // Soll: Anzahlungen vor einer Leistung im Zeitraum mindern deren Steuer (§ 13 Abs. 1 Nr. 1 Buchst. a Satz 4 UStG), auch wenn sie vorher gezahlt wurden.
        aq += " OR (p.direction = 'in' AND EXISTS (SELECT 1 FROM invoice_documents d WHERE d.id = a.document_id AND d.tenant_id = a.tenant_id AND p.paid_on < coalesce(d.delivery_date, d.issue_date) AND "
        aq += inPeriod("coalesce(d.delivery_date, d.issue_date)"); aq += ")))"
        aq += " ORDER BY p.paid_on, a.id"
        for r in try await s.raw(aq).all() {
            input.allocations.append(InvoiceReportAllocation(id: try r.decode(column: "id", as: String.self), paymentID: try r.decode(column: "pid", as: String.self),
                                                             documentID: try r.decode(column: "did", as: String.self), paidOn: try r.decode(column: "paid_on", as: String.self),
                                                             amount: try dec(r, "amount"), skonto: try dec(r, "skonto"),
                                                             direction: InvoicePaymentDirection(rawValue: try r.decode(column: "direction", as: String.self)) ?? .in,
                                                             assignedYear: try r.decode(column: "assigned_year", as: Int?.self)))
        }
        // WP-R7b: Erstattungen des Finanzamts (Zahlungen `tax_refund`, nie zugeordnet).
        var tq: SQLQueryString = """
            SELECT upper(p.id::text) AS id, p.paid_on::text AS paid_on, p.amount::text AS amount, y.assigned_year FROM invoice_payments p
            LEFT JOIN invoice_payment_report_years y ON y.tenant_id = p.tenant_id AND y.payment_id = p.id
            WHERE p.tenant_id = \(bind: tenant) AND p.kind = 'tax_refund' AND p.voided_at IS NULL AND p.currency = \(bind: currency) AND
            """
        tq += " "; tq += paidInPeriod("p.paid_on", "y.assigned_year")
        tq += " ORDER BY p.paid_on, p.id"
        for r in try await s.raw(tq).all() {
            input.taxRefunds.append(InvoiceReportTaxRefund(id: try r.decode(column: "id", as: String.self), paidOn: try r.decode(column: "paid_on", as: String.self), amount: try dec(r, "amount"), assignedYear: try r.decode(column: "assigned_year", as: Int?.self)))
        }
        var dq: SQLQueryString = """
            SELECT upper(d.id::text) AS id, d.number, d.kind, d.issue_date::text AS issue_date, d.delivery_date::text AS delivery_date, coalesce(d.tax_regime, 'standard') AS regime,
              d.gross_total::text AS gross,
              (SELECT coalesce(original.delivery_date, original.issue_date)::text FROM invoice_document_links l
                JOIN invoice_documents original ON original.id = l.from_document_id AND original.tenant_id = l.tenant_id
                WHERE l.tenant_id = d.tenant_id AND l.to_document_id = d.id AND l.kind = 'credit_note'
                ORDER BY l.id LIMIT 1) AS original_service_date,
              coalesce((SELECT jsonb_agg(jsonb_build_array(t.rate::text, t.net::text, t.tax::text, t.gross::text) ORDER BY t.rate)
                FROM invoice_tax_totals t WHERE t.document_id = d.id AND t.tenant_id = d.tenant_id), '[]'::jsonb)::text AS totals
            FROM invoice_documents d
            WHERE d.tenant_id = \(bind: tenant) AND d.status = 'final' AND d.kind IN ('invoice', 'credit_note') AND d.currency = \(bind: currency) AND (
            """
        dq += " "; dq += inPeriod("coalesce(d.delivery_date, d.issue_date)")
        dq += " OR upper(d.id::text) = ANY(string_to_array(\(bind: Set(input.allocations.map(\.documentID)).sorted().joined(separator: ",")), ','))) ORDER BY d.issue_date, d.number"
        for r in try await s.raw(dq).all() {
            let totals = (try JSONSerialization.jsonObject(with: Data(try r.decode(column: "totals", as: String.self).utf8))) as? [[String]] ?? []
            input.documents.append(InvoiceReportDocument(
                id: try r.decode(column: "id", as: String.self), number: try r.decode(column: "number", as: String.self), kind: try r.decode(column: "kind", as: String.self),
                issueDate: try r.decode(column: "issue_date", as: String.self), deliveryDate: try r.decode(column: "delivery_date", as: String?.self),
                regime: InvoiceTaxRegime(rawValue: try r.decode(column: "regime", as: String.self)) ?? .standard, grossTotal: try dec(r, "gross"),
                taxTotals: totals.compactMap { t in
                    guard t.count == 4, let rate = InvoiceDecimal.parse(t[0]), let net = InvoiceDecimal.parse(t[1]), let tax = InvoiceDecimal.parse(t[2]), let gross = InvoiceDecimal.parse(t[3])
                    else { return nil }
                    return InvoiceReportTaxTotal(rate: rate, net: net, tax: tax, gross: gross)
                }, originalServiceDate: try r.decode(column: "original_service_date", as: String?.self)))
        }
        // Steuerregime einer Ausgabe: Steuerzeitraum am Rechnungsdatum, sonst Regelbesteuerung (wie beim Finalisieren eines Belegs).
        var eq: SQLQueryString = """
            SELECT upper(e.id::text) AS id, e.expense_date::text AS expense_date, e.paid_on::text AS paid_on, e.category, e.gross_amount::text AS gross, e.tax_amount::text AS tax, e.supplier, e.reference, e.rev, e.reverse_charge, e.useful_life_years, e.assigned_year,
              coalesce((SELECT tp.regime FROM invoice_tax_periods tp WHERE tp.tenant_id = e.tenant_id AND daterange(tp.valid_from, tp.valid_to, '[]') @> e.expense_date
                        ORDER BY tp.valid_from DESC LIMIT 1), 'standard') AS regime
            FROM invoice_expenses e WHERE e.tenant_id = \(bind: tenant) AND e.currency = \(bind: currency) AND (
            """
        eq += " "; eq += inPeriod("e.expense_date"); eq += " OR "; eq += paidInPeriod("e.paid_on", "e.assigned_year")
        // Anlagegüter schreiben auch in Folgejahren ab (WP-R7b).
        eq += " OR (e.useful_life_years IS NOT NULL AND e.expense_date <= \(bind: p.to)::text::date)"
        eq += ") ORDER BY e.expense_date, e.id"
        for r in try await s.raw(eq).all() {
            let gross = try dec(r, "gross"), tax = try dec(r, "tax"), reverseCharge = try r.decode(column: "reverse_charge", as: Bool.self)
            guard let category = InvoiceExpenseCategory(rawValue: try r.decode(column: "category", as: String.self)) else { continue }
            input.expenses.append(InvoiceReportExpense(id: try r.decode(column: "id", as: String.self), expenseDate: try r.decode(column: "expense_date", as: String.self),
                                                       paidOn: try r.decode(column: "paid_on", as: String?.self), category: category,
                                                       regime: InvoiceTaxRegime(rawValue: try r.decode(column: "regime", as: String.self)) ?? .standard,
                                                       net: reverseCharge ? gross : gross - tax, tax: tax, gross: gross, supplier: try r.decode(column: "supplier", as: String?.self),
                                                       reference: try r.decode(column: "reference", as: String?.self), rev: try r.decode(column: "rev", as: Int.self),
                                                       reverseCharge: reverseCharge, usefulLifeYears: try r.decode(column: "useful_life_years", as: Int?.self),
                                                       assignedYear: try r.decode(column: "assigned_year", as: Int?.self)))
        }
        return (input, currency)
    }

    private static func money(_ v: Decimal) -> String { InvoiceDecimal.string(v, scale: 2) }

    private static func sources(_ list: [InvoiceReportSource]) -> [[String: Any]] {
        list.map { s in
            ["kind": s.kind.rawValue, "id": s.id, "document_id": s.documentID ?? NSNull(), "number": s.number ?? NSNull(), "supplier": s.supplier ?? NSNull(), "rev": s.rev ?? NSNull(), "date": s.date, "bucket": s.bucket, "assigned_year": s.assignedYear ?? NSNull(),
             "rate": s.rate.map { "\($0)" } ?? NSNull(), "category": s.category?.rawValue ?? NSNull(), "net": money(s.net), "tax": money(s.tax), "amount": money(s.amount), "method": s.method]
        }
    }

    private static func calculation(_ steps: [InvoiceReportStep]) -> [[String: Any]] {
        steps.map { s in
            var o: [String: Any] = ["figure": s.figure, "value": money(s.value)]
            if let field = s.sum { o["sum"] = field.rawValue; o["buckets"] = s.buckets } else { o["add"] = s.add; o["subtract"] = s.subtract }
            if let rate = s.rate { o["rate"] = "\(rate)" }
            if let category = s.category { o["category"] = category.rawValue }
            return o
        }
    }

    /// Annahmen plus Hinweis auf die Berichtswährung (Beträge in anderen Währungen zählen nicht mit).
    static func notes(_ currency: String, vatBasis: InvoiceVatReport.Basis? = nil) -> [String] {
        // The credit note hint leads the VAT report; under cash taxation it would not apply.
        (vatBasis == .accrual ? [InvoiceReportCalculator.accrualCreditNoteHint] : []) + InvoiceReportCalculator.notes + ["Nur Beträge in \(currency) (Währung der Rechnungseinstellungen); Belege, Zahlungen und Ausgaben in anderen Währungen sind nicht enthalten."]
    }

    private static func respond(_ object: [String: Any]) throws -> Response {
        let data = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        return invoiceJSONResponse(String(decoding: data, as: UTF8.self), status: .ok)
    }

    static func snapshot(_ req: Request, period: InvoiceReportPeriod, euer: Bool) async throws -> (InvoiceReportInput, String) {
        let tenant = try req.requireTenant().tenantID
        return try await invoiceTransaction(req.db) { s in
            try await s.raw("SET TRANSACTION ISOLATION LEVEL REPEATABLE READ READ ONLY").run()
            return try await load(tenant: tenant, period: period, includeAssignedYears: euer, on: s)
        }
    }

    static func euer(_ req: Request) async throws -> Response {
        let format = try InvoiceReportExport.Format(req)
        let p = try period(req, allowYear: true)
        let (input, currency) = try await snapshot(req, period: p, euer: true)
        let r = InvoiceReportCalculator.euer(input, period: p)
        if format == .csv { return InvoiceReportExport(r, currency: currency).csvResponse() }
        return try respond([
            "report": "euer", "currency": currency, "period": ["from": p.from, "to": p.to],
            "income": ["net": money(r.incomeNet), "vat": money(r.incomeVat), "tax_refunds": money(r.incomeTaxRefunds), "total": money(r.incomeTotal)],
            "expenses": ["net": money(r.expenseNet), "input_vat": money(r.expenseInputVat), "vat_payments": money(r.expenseVatPayments), "depreciation": money(r.expenseDepreciation), "total": money(r.expenseTotal)],
            "expense_categories": r.calculation.filter { $0.figure == "expense_categories.net" }.compactMap(\.category).map { c in
                var row = ["category": c.rawValue]
                for step in r.calculation where step.category == c { row[String(step.figure.dropFirst("expense_categories.".count))] = money(step.value) }
                return row
            },
            "profit": money(r.profit), "sources": sources(r.sources), "calculation": calculation(r.calculation), "notes": notes(currency)])
    }

    static func vat(_ req: Request) async throws -> Response {
        let format = try InvoiceReportExport.Format(req)
        let (r, currency) = try await vatReport(req)
        let p = r.period, basis = r.basis
        if format == .csv { return InvoiceReportExport(r, currency: currency).csvResponse() }
        return try respond([
            "report": "vat", "currency": currency, "period": ["from": p.from, "to": p.to], "basis": basis.rawValue,
            "outputs": r.outputs.map { ["rate": "\($0.rate)", "net": money($0.net), "tax": money($0.tax)] },
            "output_tax": money(r.outputTax), "reverse_charge": ["net": money(r.reverseChargeNet), "tax": money(r.reverseChargeTax)],
            "input_tax": money(r.inputTax), "payable": money(r.payable),
            "small_business_revenue": money(r.smallBusinessRevenue), "zero_rate_undecided": money(r.zeroRateUndecided),
            "sources": sources(r.sources), "calculation": calculation(r.calculation), "notes": notes(currency, vatBasis: basis)])
    }

    static func vatReport(_ req: Request) async throws -> (InvoiceVatReport, String) {
        let p = try period(req, allowYear: false)
        let override: InvoiceVatReport.Basis?
        if let raw: String = req.query["basis"] {
            guard let basis = InvoiceVatReport.Basis(rawValue: raw) else { throw InvoiceError.invalid("basis") }
            override = basis
        } else {
            override = nil
        }
        let (input, currency) = try await snapshot(req, period: p, euer: false)
        let cashFrom = override == nil ? input.settings.cashFrom : nil
        let basis = override ?? (cashFrom.map { p.from >= $0 } == true ? .cash : .accrual)
        return (InvoiceReportCalculator.vat(input, period: p, basis: basis, cashFrom: cashFrom), currency)
    }

    static func euerExport(_ req: Request) async throws -> InvoiceReportExport {
        let p = try period(req, allowYear: true)
        let (input, currency) = try await snapshot(req, period: p, euer: true)
        return InvoiceReportExport(InvoiceReportCalculator.euer(input, period: p), currency: currency)
    }

}
