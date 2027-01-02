import Vapor
import Fluent
import SQLKit
import HubCore

// WP-R7: Ausgaben erfassen (CRUD). Der Client sendet Brutto und Steuersatz, optional die Steuer laut Beleg; Netto und (ohne Angabe) die Steuer rechnet der Server.
// Felder prüft die Stammdaten-Prüfung (`InvoiceMasterSpec`), unbekannte Felder (auch `net_amount`) sind 422 `unknown_field`.

enum InvoiceExpenses {
    static let spec = InvoiceMasterSpec(segment: "expenses", audit: "expense", table: "invoice_expenses", fields: [
        .init(name: "expense_date", kind: .date, required: true), .init(name: "paid_on", kind: .date),
        .init(name: "assigned_year", kind: .int(1...9999)),
        .init(name: "category", kind: .oneOf(InvoiceExpenseCategory.allCases.map(\.rawValue)), required: true),
        .init(name: "supplier", kind: .text(max: 200)), .init(name: "description", kind: .text(max: 2000)), .init(name: "reference", kind: .text(max: 200)),
        .init(name: "currency", kind: .currency, defaultValue: .text("EUR")),
        .init(name: "gross_amount", kind: .decimal(intDigits: 14, min: Decimal(string: "0.01"), max: nil), required: true),
        .init(name: "tax_rate", kind: .decimal(intDigits: 3, min: 0, max: 100), required: true),
        .init(name: "tax_amount", kind: .decimal(intDigits: 14, min: 0, max: nil)),
        // WP-R7b: § 13b UStG (Steuerschuld des Leistungsempfängers); Brutto ist dann der gezahlte Nettobetrag.
        .init(name: "reverse_charge", kind: .bool, defaultValue: .bool(false)),
        // WP-R7b: Anlagegut mit Nutzungsdauer in Jahren (null = gewöhnliche Ausgabe).
        .init(name: "useful_life_years", kind: .int(1...50))], order: "r.expense_date DESC, r.id")

    static let json = """
        jsonb_build_object('id', upper(r.id::text), 'expense_date', r.expense_date::text, 'paid_on', r.paid_on::text, 'assigned_year', r.assigned_year, 'category', r.category,
          'supplier', r.supplier, 'description', r.description, 'reference', r.reference, 'currency', r.currency,
          'gross_amount', round(r.gross_amount, 2)::text, 'tax_rate', r.tax_rate::text, 'tax_amount', round(r.tax_amount, 2)::text,
          'net_amount', round(CASE WHEN r.reverse_charge THEN r.gross_amount ELSE r.gross_amount - r.tax_amount END, 2)::text, 'reverse_charge', r.reverse_charge, 'useful_life_years', r.useful_life_years, 'rev', r.rev, 'created_at', r.created_at, 'updated_at', r.updated_at)::text
        """

    private static func fetch(_ id: UUID, tenant: UUID, on s: any SQLDatabase, lock: Bool = false) async throws -> String {
        guard let row = try await s.raw("SELECT \(unsafeRaw: json) AS j FROM invoice_expenses r WHERE r.tenant_id = \(bind: tenant) AND r.id = \(bind: id)\(unsafeRaw: lock ? " FOR UPDATE" : "")").first()
        else { throw InvoiceError.notFound }
        return try row.decode(column: "j", as: String.self)
    }

    /// Betrag in Cent (höchstens 2 Nachkommastellen).
    private static func cents(_ v: InvoiceValue?, _ field: String) throws -> Decimal? {
        guard let s = v?.string, let d = InvoiceDecimal.parse(s) else { return nil }
        guard InvoiceRounding.default.apply(d) == d else { throw InvoiceError.invalid(field) }
        return d
    }

    /// Steuer festlegen: angegeben (geprüft) oder aus Brutto und Satz.
    private static func amounts(gross: Decimal, rate: Decimal, tax: Decimal?, reverseCharge: Bool, category: String?) throws -> InvoiceExpenseAmounts.Result {
        if reverseCharge, category == InvoiceExpenseCategory.vatPayment.rawValue { throw InvoiceError.invalid("reverse_charge") }
        switch InvoiceExpenseAmounts.derive(gross: gross, rate: rate, tax: tax, reverseCharge: reverseCharge) {
        case .success(let r): return r
        case .failure(.grossAmount): throw InvoiceError.invalid("gross_amount")
        case .failure(.taxAmount): throw InvoiceError.invalid("tax_amount")
        case .failure(.taxRate): throw InvoiceError.invalid("tax_rate")
        }
    }

    /// WP-R7b: Eine an das Finanzamt gezahlte Umsatzsteuer ist nie ein Anlagegut.
    private static func assetAllowed(life: InvoiceValue?, category: String?) throws {
        if let life, life != .null, category == InvoiceExpenseCategory.vatPayment.rawValue { throw InvoiceError.invalid("useful_life_years") }
    }

    private static func assignedYear(_ values: [String: InvoiceValue], current: [String: Any] = [:]) throws {
        let year = values["assigned_year"].map { value -> Int? in
            if case .int(let year) = value { return year }
            return nil
        } ?? (current["assigned_year"] as? Int)
        let paidOn = values["paid_on"].map(\.string) ?? (current["paid_on"] as? String)
        try InvoiceAssignedYear.validate(year, paidOn: paidOn)
    }

    /// Audit-Werte einer Ausgabe: Beträge, Satz, Daten, Kategorie und Revision, damit ein früherer Berichtswert nachvollziehbar bleibt.
    /// Lieferant, Beschreibung und Belegnummer sind Freitext und bleiben draußen (AK-K1-8: Audit ohne Nutzdaten).
    private static func auditMeta(_ json: String, prefix: String = "") -> [String: AuditValue] {
        let o = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any] ?? [:]
        var m: [String: AuditValue] = [:]
        for k in ["gross_amount", "tax_amount", "expense_date", "paid_on", "category"] { m[prefix + k] = .safe(o[k] as? String ?? "none") }
        m[prefix + "tax_rate"] = .safe((o["tax_rate"] as? String).flatMap(InvoiceDecimal.parse).map { "\($0)" } ?? "none")
        m[prefix + "reverse_charge"] = .safe((o["reverse_charge"] as? Bool ?? false) ? "true" : "false")
        m[prefix + "useful_life_years"] = .safe((o["useful_life_years"] as? Int).map { "\($0)" } ?? "none")
        m[prefix + "assigned_year"] = (o["assigned_year"] as? Int).map { .number(Int64($0)) } ?? .safe("none")
        if let rev = o["rev"] as? Int { m[prefix + "rev"] = .number(Int64(rev)) }
        return m
    }

    static func list(_ req: Request) async throws -> Response {
        let tenant = try req.requireTenant().tenantID
        var q: SQLQueryString = "FROM invoice_expenses r WHERE r.tenant_id = \(bind: tenant)"
        for (param, op) in [("from", ">="), ("to", "<=")] {
            guard let raw: String = req.query[param] else { continue }
            guard InvoiceValidation.date(raw) else { throw InvoiceError.invalid(param) }
            q += " AND r.expense_date \(unsafeRaw: op) \(bind: raw)::text::date"
        }
        return try await InvoiceListPage.fetch(q, projection: json, order: .expenseDate, request: req)
    }

    static func get(_ req: Request) async throws -> Response {
        let tenant = try req.requireTenant().tenantID, id = try InvoiceValidation.id(req)
        return invoiceJSONResponse(try await fetch(id, tenant: tenant, on: try sql(req.db)), status: .ok)
    }

    static func create(_ req: Request) async throws -> Response {
        let tenant = try req.requireTenant().tenantID, actor = try req.requireAuth().user.id, requestID = req.requestId
        let body = try InvoiceValidation.body(req)
        return try await IdempotencyService.create(req, tenant: tenant) { s in
            var v = try await spec.checked(body, requireAll: true, tenant: tenant, on: s)
            guard let gross = try cents(v["gross_amount"], "gross_amount"), let rate = v["tax_rate"]?.string.flatMap(InvoiceDecimal.parse) else { throw InvoiceError.invalid("gross_amount", "required") }
            let a = try amounts(gross: gross, rate: rate, tax: try cents(v["tax_amount"], "tax_amount"), reverseCharge: v["reverse_charge"] == .bool(true), category: v["category"]?.string)
            try assetAllowed(life: v["useful_life_years"], category: v["category"]?.string)
            v["tax_amount"] = .decimal(InvoiceDecimal.string(a.tax, scale: 2))
            try assignedYear(v)
            var columns: [String] = [], binds: [SQLQueryString] = []
            for f in spec.fields { if let x = v[f.name], x != .null { columns.append(f.name); binds.append(x.sql) } }
            var q: SQLQueryString = "INSERT INTO invoice_expenses (tenant_id"
            for c in columns { q += ", \(unsafeRaw: c)" }
            q += ") VALUES (\(bind: tenant)"
            for b in binds { q += ", "; q += b }
            q += ") RETURNING id"
            guard let row = try await s.raw(q).first() else { throw Abort(.internalServerError) }
            let id = try row.decode(column: "id", as: UUID.self)
            let out = try await fetch(id, tenant: tenant, on: s)
            try await AuditLog.record(AuditEvent(action: "invoice.expense.created", actor: actor, tenant: tenant, subjectType: "invoice.expense", subjectID: id.uuidString,
                                                 meta: auditMeta(out), requestID: requestID), on: s)
            return out
        }
    }

    static func update(_ req: Request) async throws -> Response {
        let tenant = try req.requireTenant().tenantID, actor = try req.requireAuth().user.id, requestID = req.requestId
        let id = try InvoiceValidation.id(req), body = try InvoiceValidation.body(req)
        let out: String = try await invoiceTransaction(req.db) { s in
            let before = try await fetch(id, tenant: tenant, on: s, lock: true)
            let current = (try? JSONSerialization.jsonObject(with: Data(before.utf8))) as? [String: Any] ?? [:]
            var v = try await spec.checked(body, requireAll: false, tenant: tenant, on: s)
            // Steuer neu festlegen, sobald sich Brutto, Satz oder Steuer ändern; ohne angegebene Steuer rechnet der Server sie aus Brutto und Satz.
            if v["gross_amount"] != nil || v["tax_rate"] != nil || v["tax_amount"] != nil || v["reverse_charge"] != nil || v["category"] != nil {
                let gross = try cents(v["gross_amount"], "gross_amount") ?? InvoiceDecimal.parse(current["gross_amount"] as? String ?? "") ?? 0
                let rate = v["tax_rate"]?.string.flatMap(InvoiceDecimal.parse) ?? InvoiceDecimal.parse(current["tax_rate"] as? String ?? "") ?? 0
                let reverseCharge = v["reverse_charge"].map { $0 == .bool(true) } ?? (current["reverse_charge"] as? Bool ?? false)
                // Ohne neue Angabe bleibt die gespeicherte Steuer nur, solange Brutto, Satz und Merkmal gleich bleiben.
                let keepTax = v["gross_amount"] == nil && v["tax_rate"] == nil && v["reverse_charge"] == nil
                let given = try cents(v["tax_amount"], "tax_amount") ?? (keepTax ? InvoiceDecimal.parse(current["tax_amount"] as? String ?? "") : nil)
                let a = try amounts(gross: gross, rate: rate, tax: given, reverseCharge: reverseCharge, category: v["category"]?.string ?? current["category"] as? String)
                v["tax_amount"] = .decimal(InvoiceDecimal.string(a.tax, scale: 2))
            }
            try assetAllowed(life: v["useful_life_years"] ?? (current["useful_life_years"] as? Int).map { InvoiceValue.int($0) }, category: v["category"]?.string ?? current["category"] as? String)
            try assignedYear(v, current: current)
            var q: SQLQueryString = "UPDATE invoice_expenses SET updated_at = now(), rev = rev + 1"
            for f in spec.fields { if let x = v[f.name] { q += ", \(unsafeRaw: f.name) = "; q += x.sql } }
            q += " WHERE tenant_id = \(bind: tenant) AND id = \(bind: id)"
            try await s.raw(q).run()
            let after = try await fetch(id, tenant: tenant, on: s)
            try await AuditLog.record(AuditEvent(action: "invoice.expense.updated", actor: actor, tenant: tenant, subjectType: "invoice.expense", subjectID: id.uuidString,
                                                 meta: auditMeta(before, prefix: "old_").merging(auditMeta(after)) { a, _ in a }, requestID: requestID), on: s)
            return after
        }
        return invoiceJSONResponse(out, status: .ok)
    }

    static func delete(_ req: Request) async throws -> Response {
        let tenant = try req.requireTenant().tenantID, actor = try req.requireAuth().user.id, requestID = req.requestId
        let id = try InvoiceValidation.id(req)
        try await invoiceTransaction(req.db) { s in
            let before = try await fetch(id, tenant: tenant, on: s, lock: true)
            if try await s.raw("""
                SELECT 1 AS linked FROM links WHERE tenant_id = \(bind: tenant) AND removed_at IS NULL AND
                  ((from_type = 'invoice.expense' AND from_id = \(bind: id)) OR (to_type = 'invoice.expense' AND to_id = \(bind: id)))
                LIMIT 1
                """).first() != nil { throw InvoiceError.inUse }

            try await s.raw("DELETE FROM invoice_expenses WHERE tenant_id = \(bind: tenant) AND id = \(bind: id)").run()
            try await AuditLog.record(AuditEvent(action: "invoice.expense.deleted", actor: actor, tenant: tenant, subjectType: "invoice.expense", subjectID: id.uuidString,
                                                 meta: auditMeta(before, prefix: "old_"), requestID: requestID), on: s)
        }
        return Response(status: .noContent)
    }
}
