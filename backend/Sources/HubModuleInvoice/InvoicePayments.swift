import Vapor
import Fluent
import SQLKit
import HubCore

// WP-R3: Zahlungen, ausdrückliche Zuordnung („nie still“) und Skonto. Eine Zahlung entsteht immer ohne Zuordnung; Vorschläge sind reine Abfragen.
// Gebucht wird ausschließlich mit `POST payments/{id}/allocations` und `confirmed: true`, mit Betrag und (falls gewährt) Skontobetrag aus der Anfrage:
// der Server leitet weder Beleg noch Betrag noch Skonto selbst ab. Sperrreihenfolge: Zahlung, dann Beleg. Beträge nur als Dezimal-Strings.

enum InvoicePayments {
    static let spec = InvoiceMasterSpec(segment: "payments", audit: "payment", table: "invoice_payments", fields: [
        .init(name: "amount", kind: .decimal(intDigits: 14, min: Decimal(string: "0.01"), max: nil), required: true), .init(name: "paid_on", kind: .date, required: true),
        .init(name: "assigned_year", kind: .int(1...9999)),
        .init(name: "currency", kind: .currency, defaultValue: .text("EUR")),
        .init(name: "method", kind: .oneOf(["bank_transfer", "cash", "card", "direct_debit", "other"]), defaultValue: .text("bank_transfer")),
        .init(name: "reference", kind: .text(max: 500)), .init(name: "note", kind: .text(max: 5000)), .init(name: "contact_id", kind: .ref(table: "contacts")),
        // WP-R7b: Rückzahlung an den Kunden (`out`) und Erstattung durch das Finanzamt (`tax_refund`, immer eingehend).
        .init(name: "direction", kind: .oneOf(["in", "out"]), defaultValue: .text("in")),
        .init(name: "kind", kind: .oneOf(["customer", "tax_refund"]), defaultValue: .text("customer"))], order: "")

    // MARK: Salden (in der Datenbank gerechnet)

    /// Je finaler Rechnung: bezahlt, Skonto, Gutschriften (positiv), an den Kunden zurückgezahlt (WP-R7b), Restbetrag und höchstens zulässiges Skonto.
    /// Referenz: `balances.json`. Eine Rückzahlung auf eine Gutschrift gleicht deren Guthaben aus und zählt deshalb wieder zum Rest.
    static let balances = """
        SELECT d.*, p.paid, p.skonto, c.credited, r.refunded, d.gross_total - p.paid - p.skonto - c.credited + r.refunded AS remaining,
               round((d.gross_total - c.credited) * d.skonto_percent / 100, 2) AS skonto_max, d.issue_date + d.skonto_days AS skonto_deadline
        FROM invoice_documents d
        CROSS JOIN LATERAL (SELECT coalesce(sum(a.amount), 0) AS paid, coalesce(sum(a.skonto_amount), 0) AS skonto
                            FROM invoice_payment_allocations a WHERE a.document_id = d.id AND a.revoked_at IS NULL) p
        CROSS JOIN LATERAL (SELECT coalesce(-sum(n.gross_total), 0) AS credited FROM invoice_document_links l JOIN invoice_documents n ON n.id = l.to_document_id
                            WHERE l.from_document_id = d.id AND l.kind = 'credit_note' AND n.status = 'final') c
        CROSS JOIN LATERAL (SELECT coalesce(sum(a.amount), 0) AS refunded FROM invoice_document_links l
                            JOIN invoice_payment_allocations a ON a.document_id = l.to_document_id AND a.revoked_at IS NULL
                            WHERE l.from_document_id = d.id AND l.kind = 'credit_note') r
        """

    /// The lists and `payment_state` of a balance also mark overdue balances and invoices settled entirely by credit notes (nothing was paid, or all of it went back).
    static func paymentStatus(alias: String, includesListStates: Bool = false) -> String {
        let overdue = includesListStates ? "WHEN \(alias).remaining > 0 AND \(pastDue(alias)) THEN 'overdue'" : ""
        let settled = includesListStates ? "CASE WHEN \(alias).paid = \(alias).refunded AND \(alias).skonto = 0 THEN 'credited' ELSE 'settled' END" : "'settled'"
        return """
            CASE \(overdue)
              WHEN \(alias).remaining < 0 THEN 'overpaid'
              WHEN \(alias).remaining = 0 THEN \(settled)
              WHEN \(alias).paid + \(alias).skonto + \(alias).credited > 0 THEN 'partial'
              ELSE 'open' END
            """
    }

    // MARK: Antwort-JSON

    static let paymentJSON = """
        jsonb_build_object('id', upper(r.id::text), 'contact_id', upper(r.contact_id::text), 'paid_on', r.paid_on::text, 'assigned_year', y.assigned_year, 'amount', round(r.amount, 2)::text, 'currency', r.currency,
          'method', r.method, 'direction', r.direction, 'kind', r.kind, 'reference', r.reference, 'note', r.note, 'created_at', r.created_at, 'created_by', upper(r.created_by::text),
          'voided_at', r.voided_at, 'voided_by', upper(r.voided_by::text), 'void_reason', r.void_reason,
          'allocated', round(x.allocated, 2)::text, 'unallocated', round(CASE WHEN r.voided_at IS NULL THEN r.amount - x.allocated ELSE 0 END, 2)::text,
          'allocations', coalesce((SELECT jsonb_agg(jsonb_build_object('id', upper(a.id::text), 'document_id', upper(a.document_id::text), 'document_number', d.number,
              'amount', round(a.amount, 2)::text, 'skonto_amount', round(a.skonto_amount, 2)::text, 'overpayment', a.overpayment,
              'confirmed_at', a.confirmed_at, 'confirmed_by', upper(a.confirmed_by::text), 'revoked_at', a.revoked_at, 'revoked_by', upper(a.revoked_by::text))
              ORDER BY a.confirmed_at, a.id) FROM invoice_payment_allocations a JOIN invoice_documents d ON d.id = a.document_id WHERE a.payment_id = r.id), '[]'::jsonb))::text
        """
    static let paymentFrom = """
        invoice_payments r LEFT JOIN invoice_payment_report_years y ON y.tenant_id = r.tenant_id AND y.payment_id = r.id
        CROSS JOIN LATERAL (SELECT coalesce(sum(amount), 0) AS allocated FROM invoice_payment_allocations WHERE payment_id = r.id AND revoked_at IS NULL) x
        """

    private static func fetch(_ id: UUID, tenant: UUID, on s: any SQLDatabase) async throws -> String {
        guard let row = try await s.raw("SELECT \(unsafeRaw: paymentJSON) AS j FROM \(unsafeRaw: paymentFrom) WHERE r.tenant_id = \(bind: tenant) AND r.id = \(bind: id)").first()
        else { throw InvoiceError.notFound }
        return try row.decode(column: "j", as: String.self)
    }

    /// Sperrt die Zahlung; Rückgabe: storniert?
    private static func lock(_ id: UUID, tenant: UUID, on s: any SQLDatabase) async throws -> Bool { try await locked(id, tenant: tenant, on: s).voided }

    /// Sperrt die Zahlung; Rückgabe: storniert, Richtung, Zahlungsart.
    private static func locked(_ id: UUID, tenant: UUID, on s: any SQLDatabase) async throws -> (voided: Bool, direction: String, kind: String) {
        guard let row = try await s.raw("SELECT voided_at IS NOT NULL AS voided, direction, kind FROM invoice_payments WHERE tenant_id = \(bind: tenant) AND id = \(bind: id) FOR UPDATE").first()
        else { throw InvoiceError.notFound }
        return (try row.decode(column: "voided", as: Bool.self), try row.decode(column: "direction", as: String.self), try row.decode(column: "kind", as: String.self))
    }

    private static func onlyKeys(_ body: [String: InvoiceJSON], _ allowed: Set<String>) throws {
        if let first = Set(body.keys).subtracting(allowed).sorted().first { throw InvoiceError.invalid(first, "unknown_field") }
    }

    /// Geldbetrag der Anfrage: Dezimal-String mit höchstens 2 Nachkommastellen.
    private static func money(_ body: [String: InvoiceJSON], _ field: String, min: Decimal) throws -> Decimal? {
        guard let raw = body[field], raw != .null else { return nil }
        guard case .string(let t) = raw, InvoiceValidation.decimal(t, intDigits: 14, min: min, max: nil) != nil, let d = InvoiceDecimal.parse(t),
              InvoiceRounding.default.apply(d) == d else { throw InvoiceError.invalid(field) }
        return d
    }

    // MARK: Routen

    static func list(_ req: Request) async throws -> Response {
        let tenant = try req.requireTenant().tenantID
        var q: SQLQueryString = "FROM \(unsafeRaw: paymentFrom) WHERE r.tenant_id = \(bind: tenant)"
        if let raw: String = req.query["unassigned"] {
            guard raw == "true" || raw == "false" else { throw InvoiceError.invalid("unassigned") }
            // Erstattungen des Finanzamts werden nie zugeordnet und sind deshalb nie „offen“.
            q += raw == "true" ? " AND r.voided_at IS NULL AND r.kind = 'customer' AND r.amount > x.allocated"
                               : " AND (r.voided_at IS NOT NULL OR r.kind <> 'customer' OR r.amount <= x.allocated)"
        }
        if let contact: String = req.query["contact_id"] {
            guard let id = UUID(uuidString: contact) else { throw InvoiceError.invalid("contact_id") }
            q += " AND r.contact_id = \(bind: id)"
        }
        return try await InvoiceListPage.fetch(q, projection: paymentJSON, order: .paymentCreatedAt, request: req)
    }

    static func get(_ req: Request) async throws -> Response {
        let tenant = try req.requireTenant().tenantID, id = try InvoiceValidation.id(req)
        return invoiceJSONResponse(try await fetch(id, tenant: tenant, on: try sql(req.db)), status: .ok)
    }

    static func create(_ req: Request) async throws -> Response {
        let caller = try InvoiceCaller(req), body = try InvoiceValidation.body(req)
        return try await IdempotencyService.create(req, tenant: caller.tenant) { s in try await fetch(try await insert(body, caller, on: s), tenant: caller.tenant, on: s) }
    }

    private static func insert(_ body: [String: InvoiceJSON], _ caller: InvoiceCaller, on s: any SQLDatabase) async throws -> UUID {
        let tenant = caller.tenant
        let v = try await spec.checked(body, requireAll: true, tenant: tenant, on: s)
        _ = try money(body, "amount", min: 0)
        let year: Int?
        if case .int(let value)? = v["assigned_year"] { year = value } else { year = nil }
        try InvoiceAssignedYear.validate(year, paidOn: v["paid_on"]?.string)
        if v["kind"]?.string == "tax_refund", v["direction"]?.string == "out" { throw InvoiceError.invalid("kind") }
        if case .uuid(let contact)? = v["contact_id"] {
            guard try await s.raw("SELECT 1 AS x FROM contacts WHERE tenant_id = \(bind: tenant) AND id = \(bind: contact) AND deleted_at IS NULL AND merged_into IS NULL").first() != nil
            else { throw InvoiceError.invalid("contact_id", "not_found") }
        }
        var columns = ["tenant_id", "created_by", "currency"]
        var values: [SQLQueryString] = ["\(bind: tenant)", "\(bind: caller.user)",
            v["currency"].map { $0.sql } ?? "COALESCE((SELECT currency FROM invoice_settings WHERE tenant_id = \(bind: tenant)), 'EUR')"]
        for f in spec.fields where f.name != "currency" && f.name != "assigned_year" { if let value = v[f.name], value != .null { columns.append(f.name); values.append(value.sql) } }
        var q: SQLQueryString = "INSERT INTO invoice_payments (\(unsafeRaw: columns.joined(separator: ", "))) VALUES ("
        for (i, value) in values.enumerated() { if i > 0 { q += ", " }; q += value }
        q += ") RETURNING id"
        guard let row = try await s.raw(q).first() else { throw Abort(.internalServerError) }
        let id = try row.decode(column: "id", as: UUID.self)
        if let year { try await storeReportYear(year, payment: id, tenant: tenant, on: s) }
        try await AuditLog.record(AuditEvent(action: "invoice.payment.created", actor: caller.user, tenant: tenant, subjectType: "invoice.payment", subjectID: id.uuidString,
                                             meta: ["assigned_year": year.map { .number(Int64($0)) } ?? .safe("none")], requestID: caller.requestID), on: s)
        return id
    }

    private static func storeReportYear(_ year: Int?, payment: UUID, tenant: UUID, on s: any SQLDatabase) async throws {
        if let year {
            try await s.raw("""
                INSERT INTO invoice_payment_report_years (tenant_id, payment_id, assigned_year)
                VALUES (\(bind: tenant), \(bind: payment), \(bind: year))
                ON CONFLICT (tenant_id, payment_id) DO UPDATE SET assigned_year = EXCLUDED.assigned_year
                """).run()
        } else {
            try await s.raw("DELETE FROM invoice_payment_report_years WHERE tenant_id = \(bind: tenant) AND payment_id = \(bind: payment)").run()
        }
    }

    /// The report classification can change independently of the immutable payment and allocations.
    static func assignReportYear(_ req: Request) async throws -> Response {
        let tenant = try req.requireTenant().tenantID, actor = try req.requireAuth().user.id, requestID = req.requestId
        let payment = try InvoiceValidation.id(req), body = try InvoiceValidation.body(req)
        try onlyKeys(body, ["assigned_year"])
        let year: Int?
        switch body["assigned_year"] {
        case .int(let value)?: year = value
        case .null?: year = nil
        case nil: throw InvoiceError.invalid("assigned_year", "required")
        default: throw InvoiceError.invalid("assigned_year")
        }

        let out: String = try await invoiceTransaction(req.db) { s in
            guard let row = try await s.raw("""
                SELECT paid_on::text AS paid_on, voided_at IS NOT NULL AS voided
                FROM invoice_payments WHERE tenant_id = \(bind: tenant) AND id = \(bind: payment) FOR UPDATE
                """).first() else { throw InvoiceError.notFound }
            guard try !row.decode(column: "voided", as: Bool.self) else { throw HubError(.conflict, "payment_voided") }
            try InvoiceAssignedYear.validate(year, paidOn: row.decode(column: "paid_on", as: String.self))
            let previous = try await s.raw("""
                SELECT assigned_year FROM invoice_payment_report_years WHERE tenant_id = \(bind: tenant) AND payment_id = \(bind: payment)
                """).first()?.decode(column: "assigned_year", as: Int.self)
            if previous != year {
                try await storeReportYear(year, payment: payment, tenant: tenant, on: s)
                try await AuditLog.record(AuditEvent(action: "invoice.payment.report_year_changed", actor: actor, tenant: tenant,
                                                     subjectType: "invoice.payment", subjectID: payment.uuidString,
                                                     meta: ["old_assigned_year": previous.map { .number(Int64($0)) } ?? .safe("none"),
                                                            "assigned_year": year.map { .number(Int64($0)) } ?? .safe("none")],
                                                     requestID: requestID), on: s)
            }
            return try await fetch(payment, tenant: tenant, on: s)
        }
        return invoiceJSONResponse(out, status: .ok)
    }

    /// Vorschläge zur Zuordnung: nur Lesen, jeder mit Begründung. Ohne Begründung kein Vorschlag.
    static func suggestions(_ req: Request) async throws -> Response {
        let tenant = try req.requireTenant().tenantID, id = try InvoiceValidation.id(req), s = try sql(req.db)
        guard try await s.raw("SELECT 1 AS x FROM invoice_payments WHERE tenant_id = \(bind: tenant) AND id = \(bind: id)").first() != nil else { throw InvoiceError.notFound }
        let rows = try await s.raw("""
            WITH p AS (SELECT r.*, r.amount - x.allocated AS free FROM \(unsafeRaw: paymentFrom) WHERE r.tenant_id = \(bind: tenant) AND r.id = \(bind: id) AND r.voided_at IS NULL
                  AND r.direction = 'in' AND r.kind = 'customer'),
            c AS (SELECT b.id, b.number, b.issue_date, b.contact_id, b.remaining, b.skonto_max, p.free,
                    coalesce(p.reference ~* ('(^|[^[:alnum:]])' || regexp_replace(b.number, '([^[:alnum:]])', '\\\\\\1', 'g') || '($|[^[:alnum:]])'), false) AS by_number,
                    p.free = b.remaining AS by_amount,
                    coalesce(p.paid_on <= b.skonto_deadline AND b.skonto_max > 0 AND p.free = b.remaining - b.skonto_max, false) AS by_skonto,
                    coalesce(p.contact_id = b.contact_id, false) AS by_contact
                  FROM p JOIN (\(unsafeRaw: balances)) b ON b.tenant_id = p.tenant_id AND b.currency = p.currency AND b.status = 'final' AND b.kind = 'invoice'
                  WHERE p.free > 0 AND b.remaining > 0 AND NOT EXISTS (SELECT 1 FROM invoice_payment_allocations a WHERE a.payment_id = p.id AND a.document_id = b.id AND a.revoked_at IS NULL))
            SELECT jsonb_build_object('document_id', upper(c.id::text), 'document_number', c.number, 'open_amount', round(c.remaining, 2)::text,
                'amount', round(CASE WHEN c.by_skonto THEN c.free ELSE LEAST(c.free, c.remaining) END, 2)::text,
                'skonto_amount', round(CASE WHEN c.by_skonto THEN c.skonto_max ELSE 0 END, 2)::text,
                'reasons', to_jsonb(array_remove(ARRAY[CASE WHEN c.by_number THEN 'number_in_reference' END, CASE WHEN c.by_amount THEN 'amount_matches_open' END,
                    CASE WHEN c.by_skonto THEN 'amount_matches_skonto' END, CASE WHEN c.by_contact THEN 'same_contact' END], NULL)))::text AS j
            FROM c WHERE c.by_number OR c.by_amount OR c.by_skonto OR c.by_contact
            ORDER BY c.by_number::int * 4 + (c.by_amount OR c.by_skonto)::int * 2 + c.by_contact::int DESC, c.issue_date, c.number, c.id LIMIT 20
            """).all().map { try $0.decode(column: "j", as: String.self) }
        return invoiceJSONResponse("{\"items\":[" + rows.joined(separator: ",") + "]}", status: .ok)
    }

    static func allocate(_ req: Request) async throws -> Response {
        let caller = try InvoiceCaller(req), id = try InvoiceValidation.id(req), body = try InvoiceValidation.body(req)
        return try await IdempotencyService.create(req, tenant: caller.tenant) { s in try await allocate(id, body, caller, on: s) }
    }

    private static func allocate(_ id: UUID, _ body: [String: InvoiceJSON], _ caller: InvoiceCaller, on s: any SQLDatabase) async throws -> String {
        let tenant = caller.tenant, actor = caller.user, requestID = caller.requestID
        let (voided, direction, paymentKind) = try await locked(id, tenant: tenant, on: s)
        try onlyKeys(body, ["document_id", "amount", "skonto_amount", "overpayment", "confirmed"])
        guard body["confirmed"] == .bool(true) else { throw InvoiceError.invalid("confirmed", "required") }
        guard case .string(let rawDocument)? = body["document_id"] else { throw InvoiceError.invalid("document_id", "required") }
        guard let document = UUID(uuidString: rawDocument) else { throw InvoiceError.invalid("document_id") }
        guard let amount = try money(body, "amount", min: Decimal(string: "0.01")!) else { throw InvoiceError.invalid("amount", "required") }
        let skonto = try money(body, "skonto_amount", min: 0) ?? 0
        var overpayment = false
        if let raw = body["overpayment"], raw != .null { guard case .bool(let flag) = raw else { throw InvoiceError.invalid("overpayment") }; overpayment = flag }
        if voided { throw HubError(.conflict, "payment_voided") }
        guard paymentKind == "customer" else { throw InvoiceError.invalid("kind", "not_allocatable") }

        guard let doc = try await s.raw("SELECT kind, status, currency FROM invoice_documents WHERE tenant_id = \(bind: tenant) AND id = \(bind: document) FOR UPDATE").first()
        else { throw InvoiceError.invalid("document_id", "not_found") }
        let refund = direction == "out"
        guard try doc.decode(column: "kind", as: String.self) == (refund ? "credit_note" : "invoice")
        else { throw InvoiceError.invalid("document_id", refund ? "not_a_credit_note" : "not_an_invoice") }
        guard try doc.decode(column: "status", as: String.self) == "final" else { throw HubError(.conflict, "document_not_final") }
        if refund {
            try await checkRefund(tenant: tenant, payment: id, creditNote: document, amount: amount, skonto: skonto, overpayment: overpayment, on: s)
            return try await insertAllocation(tenant: tenant, payment: id, document: document, amount: amount, skonto: 0, exceeds: false, actor: actor, requestID: requestID, on: s)
        }

        let a = InvoiceValue.decimal(InvoiceDecimal.string(amount, scale: 2)).sql, k = InvoiceValue.decimal(InvoiceDecimal.string(skonto, scale: 2)).sql
        var q: SQLQueryString = "SELECT p.currency = b.currency AS same_currency, "
        q += "EXISTS (SELECT 1 FROM invoice_payment_allocations x WHERE x.payment_id = p.id AND x.document_id = b.id AND x.revoked_at IS NULL) AS duplicate, "
        q += "(SELECT coalesce(sum(amount), 0) FROM invoice_payment_allocations x WHERE x.payment_id = p.id AND x.revoked_at IS NULL) + "; q += a
        q += " > p.amount AS over_payment, b.skonto_percent IS NOT NULL AS has_terms, coalesce(p.paid_on <= b.skonto_deadline, false) AS in_time, "
        q += "coalesce("; q += k; q += " <= b.skonto_max, false) AS within_terms, "; q += a; q += " + "; q += k; q += " = b.remaining AS settles, "
        q += a; q += " + "; q += k; q += " > b.remaining AS over_invoice FROM invoice_payments p, (\(unsafeRaw: balances)) b "
        q += "WHERE p.id = \(bind: id) AND b.id = \(bind: document)"
        guard let c = try await s.raw(q).first() else { throw Abort(.internalServerError) }
        func flag(_ column: String) throws -> Bool { try c.decode(column: column, as: Bool.self) }
        guard try flag("same_currency") else { throw InvoiceError.invalid("document_id", "currency_mismatch") }
        if try flag("duplicate") { throw InvoiceError.duplicate }
        if try flag("over_payment") { throw InvoiceError.invalid("amount", "exceeds_payment") }
        if skonto > 0 {
            guard try flag("has_terms") else { throw InvoiceError.invalid("skonto_amount", "skonto_not_allowed") }
            guard try flag("in_time") else { throw InvoiceError.invalid("skonto_amount", "skonto_period_expired") }
            guard try flag("within_terms") else { throw InvoiceError.invalid("skonto_amount", "skonto_exceeds_terms") }
            guard try flag("settles") else { throw InvoiceError.invalid("skonto_amount", "skonto_must_settle") }
        }
        let exceeds = try flag("over_invoice")
        if exceeds, !overpayment { throw InvoiceError.invalid("amount", "exceeds_open_amount") }
        return try await insertAllocation(tenant: tenant, payment: id, document: document, amount: amount, skonto: skonto, exceeds: exceeds, actor: actor, requestID: requestID, on: s)
    }

    /// WP-R7b: Grenzen einer Rückzahlung (Zahlung `out` auf eine finale Gutschrift): gleiche Währung, kein Skonto, kein Überzahlungskennzeichen,
    /// höchstens der freie Zahlbetrag und höchstens der noch nicht zurückgezahlte Gutschriftbetrag. Die Datenbank prüft dasselbe noch einmal.
    private static func checkRefund(tenant: UUID, payment id: UUID, creditNote document: UUID, amount: Decimal, skonto: Decimal, overpayment: Bool, on s: any SQLDatabase) async throws {
        guard skonto == 0 else { throw InvoiceError.invalid("skonto_amount", "skonto_not_allowed") }
        guard !overpayment else { throw InvoiceError.invalid("overpayment") }
        let a = InvoiceValue.decimal(InvoiceDecimal.string(amount, scale: 2)).sql
        var q: SQLQueryString = "SELECT p.currency = d.currency AS same_currency, "
        q += "EXISTS (SELECT 1 FROM invoice_payment_allocations x WHERE x.payment_id = p.id AND x.document_id = d.id AND x.revoked_at IS NULL) AS duplicate, "
        q += "(SELECT coalesce(sum(amount), 0) FROM invoice_payment_allocations x WHERE x.payment_id = p.id AND x.revoked_at IS NULL) + "; q += a; q += " > p.amount AS over_payment, "
        q += "(SELECT coalesce(sum(amount), 0) FROM invoice_payment_allocations x WHERE x.document_id = d.id AND x.revoked_at IS NULL) + "; q += a
        q += " > -d.gross_total AS over_refund FROM invoice_payments p, invoice_documents d WHERE p.tenant_id = \(bind: tenant) AND p.id = \(bind: id) AND d.tenant_id = \(bind: tenant) AND d.id = \(bind: document)"
        guard let c = try await s.raw(q).first() else { throw Abort(.internalServerError) }
        guard try c.decode(column: "same_currency", as: Bool.self) else { throw InvoiceError.invalid("document_id", "currency_mismatch") }
        if try c.decode(column: "duplicate", as: Bool.self) { throw InvoiceError.duplicate }
        if try c.decode(column: "over_payment", as: Bool.self) { throw InvoiceError.invalid("amount", "exceeds_payment") }
        if try c.decode(column: "over_refund", as: Bool.self) { throw InvoiceError.invalid("amount", "exceeds_refundable") }
    }

    private static func insertAllocation(tenant: UUID, payment id: UUID, document: UUID, amount: Decimal, skonto: Decimal, exceeds: Bool, actor: UUID, requestID: String?,
                                         on s: any SQLDatabase) async throws -> String {
        let a = InvoiceValue.decimal(InvoiceDecimal.string(amount, scale: 2)).sql, k = InvoiceValue.decimal(InvoiceDecimal.string(skonto, scale: 2)).sql
        var i: SQLQueryString = "INSERT INTO invoice_payment_allocations (tenant_id, payment_id, document_id, amount, skonto_amount, overpayment, confirmed_by) VALUES (\(bind: tenant), \(bind: id), \(bind: document), "
        i += a; i += ", "; i += k; i += ", \(bind: exceeds), \(bind: actor)) RETURNING id"
        guard let row = try await s.raw(i).first() else { throw Abort(.internalServerError) }
        try await AuditLog.record(AuditEvent(action: "invoice.payment.allocated", actor: actor, tenant: tenant, subjectType: "invoice.payment_allocation",
                                             subjectID: try row.decode(column: "id", as: UUID.self).uuidString, requestID: requestID), on: s)
        return try await fetch(id, tenant: tenant, on: s)
    }

    /// Zuordnung zurücknehmen (bleibt in der Historie).
    static func revoke(_ req: Request) async throws -> Response {
        let tenant = try req.requireTenant().tenantID, actor = try req.requireAuth().user.id, requestID = req.requestId
        let id = try InvoiceValidation.id(req)
        guard let allocation = req.parameters.get("allocation", as: UUID.self) else { throw InvoiceError.notFound }
        let out: String = try await invoiceTransaction(req.db) { s in
            _ = try await lock(id, tenant: tenant, on: s)
            guard try await s.raw("""
                UPDATE invoice_payment_allocations SET revoked_at = now(), revoked_by = \(bind: actor)
                WHERE tenant_id = \(bind: tenant) AND payment_id = \(bind: id) AND id = \(bind: allocation) AND revoked_at IS NULL RETURNING id
                """).first() != nil else { throw InvoiceError.notFound }
            try await AuditLog.record(AuditEvent(action: "invoice.payment.allocation_revoked", actor: actor, tenant: tenant, subjectType: "invoice.payment_allocation", subjectID: allocation.uuidString, requestID: requestID), on: s)
            return try await fetch(id, tenant: tenant, on: s)
        }
        return invoiceJSONResponse(out, status: .ok)
    }

    /// Fehlbuchung stornieren; erst nachdem alle Zuordnungen ausdrücklich zurückgenommen wurden.
    static func void(_ req: Request) async throws -> Response {
        let tenant = try req.requireTenant().tenantID, actor = try req.requireAuth().user.id, requestID = req.requestId
        let id = try InvoiceValidation.id(req)
        let body = try InvoiceValidation.body(req)
        let out: String = try await invoiceTransaction(req.db) { s in
            let voided = try await lock(id, tenant: tenant, on: s)
            try onlyKeys(body, ["reason"])
            guard case .string(let raw)? = body["reason"], !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw InvoiceError.invalid("reason", "required") }
            let reason = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard reason.unicodeScalars.count <= 500 else { throw InvoiceError.invalid("reason", "too_long") }
            if voided { throw HubError(.conflict, "payment_voided") }
            guard try await s.raw("SELECT 1 AS x FROM invoice_payment_allocations WHERE payment_id = \(bind: id) AND revoked_at IS NULL LIMIT 1").first() == nil
            else { throw HubError(.conflict, "payment_allocated") }
            try await s.raw("UPDATE invoice_payments SET voided_at = now(), voided_by = \(bind: actor), void_reason = \(bind: reason) WHERE tenant_id = \(bind: tenant) AND id = \(bind: id)").run()
            try await AuditLog.record(AuditEvent(action: "invoice.payment.voided", actor: actor, tenant: tenant, subjectType: "invoice.payment", subjectID: id.uuidString, requestID: requestID), on: s)
            return try await fetch(id, tenant: tenant, on: s)
        }
        return invoiceJSONResponse(out, status: .ok)
    }

    // MARK: Open items (card 3388EE4C)

    /// Days before the due date from which an unpaid invoice counts as "due soon".
    static let openItemWarnDays = 7

    private static func pastDue(_ alias: String) -> String { "\(alias).due_date < current_date" }

    /// Conditions on `balances` (alias `r`); the start page counts and the filtered list share them.
    private static let openItemFilters = [
        "open": "TRUE",
        "overdue": pastDue("r"),
        "due_soon": "r.due_date >= current_date AND r.due_date - current_date <= \(openItemWarnDays)",
    ]
    private static let openItemBase = "r.status = 'final' AND r.kind = 'invoice' AND r.remaining > 0"

    static func openItemsSummary(_ req: Request) async throws -> Response {
        let tenant = try req.requireTenant().tenantID
        let counts = openItemFilters.map { "'\($0.key)', count(*) FILTER (WHERE \($0.value))" }.joined(separator: ", ")
        guard let row = try await sql(req.db).raw("""
            SELECT jsonb_build_object(\(unsafeRaw: counts), 'warn_days', \(unsafeRaw: String(openItemWarnDays)))::text AS j
            FROM (\(unsafeRaw: balances)) r WHERE r.tenant_id = \(bind: tenant) AND \(unsafeRaw: openItemBase)
            """).first() else { throw Abort(.internalServerError) }
        return invoiceJSONResponse(try row.decode(column: "j", as: String.self), status: .ok)
    }

    static func openItems(_ req: Request) async throws -> Response {
        let tenant = try req.requireTenant().tenantID
        let name: String = req.query["filter"] ?? "open"
        guard let condition = openItemFilters[name] else { throw InvoiceError.invalid("filter") }
        return try await LimitedList.jsonResponse("""
            SELECT \(unsafeRaw: InvoiceDocuments.listJSON(paymentState: paymentStatus(alias: "r", includesListStates: true))) AS j FROM (\(unsafeRaw: balances)) r
            WHERE r.tenant_id = \(bind: tenant) AND \(unsafeRaw: openItemBase) AND \(unsafeRaw: condition)
            ORDER BY r.due_date NULLS LAST, r.created_at, r.id
            """, on: sql(req.db))
    }

    // MARK: Payment on an invoice, refund on a credit note, each in one step (cards 87A186A3, 4FFFA48B)

    /// Records a payment and allocates it to the invoice in one transaction, so no payment is left without its invoice. On a credit note the money goes
    /// back to the customer (`direction = out`). Answers with the balance of the document.
    static func record(_ req: Request) async throws -> Response {
        let caller = try InvoiceCaller(req), id = try InvoiceValidation.id(req), body = try InvoiceValidation.body(req)
        return try await IdempotencyService.create(req, tenant: caller.tenant) { s in try await record(id, body, caller, on: s) }
    }

    static func record(_ document: UUID, _ body: [String: InvoiceJSON], _ caller: InvoiceCaller, on s: any SQLDatabase) async throws -> String {
        try onlyKeys(body, ["amount", "paid_on", "method", "note", "overpayment"])
        guard let doc = try await s.raw("SELECT kind, contact_id, currency FROM invoice_documents WHERE tenant_id = \(bind: caller.tenant) AND id = \(bind: document)").first()
        else { throw InvoiceError.notFound }
        var payment = body
        payment["overpayment"] = nil
        payment["currency"] = .string(try doc.decode(column: "currency", as: String.self))
        let refund = try doc.decode(column: "kind", as: String.self) == "credit_note"
        if refund { payment["direction"] = .string("out") }
        // The customer as of today: a merged contact is followed, a deleted one left out (the invoice still names it).
        if let contact = try doc.decode(column: "contact_id", as: UUID?.self) {
            let current = try await ContactService.mergeTarget(of: contact, tenant: caller.tenant, on: s)
            if try await s.raw("SELECT 1 AS x FROM contacts WHERE tenant_id = \(bind: caller.tenant) AND id = \(bind: current) AND deleted_at IS NULL AND merged_into IS NULL").first() != nil {
                payment["contact_id"] = .string(current.uuidString)
            }
        }
        let id = try await insert(payment, caller, on: s)
        if refund, let amount = try money(body, "amount", min: 0) { try await checkCustomerCredit(document, amount: amount, tenant: caller.tenant, on: s) }
        var allocation: [String: InvoiceJSON] = ["document_id": .string(document.uuidString), "confirmed": .bool(true)]
        allocation["amount"] = body["amount"]
        allocation["overpayment"] = body["overpayment"]
        _ = try await allocate(id, allocation, caller, on: s)
        return try await balance(document, tenant: caller.tenant, on: s)
    }

    /// What can still go back to the customer on a final credit note (`n`): the rest of the note, but never more than the credit the customer has on its
    /// invoice. Money that was never paid is not refunded, otherwise the invoice would be open again.
    private static let refundable = """
        SELECT n.*, r.refunded, GREATEST(LEAST(-n.gross_total - r.refunded, coalesce((SELECT -b.remaining FROM invoice_document_links l JOIN (\(balances)) b ON b.id = l.from_document_id
               WHERE l.to_document_id = n.id AND l.kind = 'credit_note'), -n.gross_total - r.refunded)), 0) AS refundable
        FROM invoice_documents n
        CROSS JOIN LATERAL (SELECT coalesce(sum(a.amount), 0) AS refunded FROM invoice_payment_allocations a WHERE a.document_id = n.id AND a.revoked_at IS NULL) r
        """

    /// Locks the credit note and then its invoice (the order of finalizing), so that refunds on several credit notes of one invoice follow each other.
    private static func checkCustomerCredit(_ note: UUID, amount: Decimal, tenant: UUID, on s: any SQLDatabase) async throws {
        guard let doc = try await s.raw("SELECT status FROM invoice_documents WHERE tenant_id = \(bind: tenant) AND id = \(bind: note) FOR UPDATE").first() else { throw InvoiceError.notFound }
        guard try doc.decode(column: "status", as: String.self) == "final" else { throw HubError(.conflict, "document_not_final") }
        _ = try await s.raw("""
            SELECT 1 AS x FROM invoice_documents WHERE tenant_id = \(bind: tenant)
              AND id = (SELECT from_document_id FROM invoice_document_links WHERE to_document_id = \(bind: note) AND kind = 'credit_note') FOR UPDATE
            """).first()
        var q: SQLQueryString = "SELECT "
        q += InvoiceValue.decimal(InvoiceDecimal.string(amount, scale: 2)).sql
        q += " > n.refundable AS too_much FROM (\(unsafeRaw: refundable)) n WHERE n.tenant_id = \(bind: tenant) AND n.id = \(bind: note)"
        guard let row = try await s.raw(q).first() else { throw Abort(.internalServerError) }
        if try row.decode(column: "too_much", as: Bool.self) { throw InvoiceError.invalid("amount", "exceeds_refundable") }
    }

    /// Takes a payment back from the invoice, or a refund from the credit note. One that was recorded for this document alone is voided with it; one that covers more stays as unassigned.
    static func takeBack(_ req: Request) async throws -> Response {
        let caller = try InvoiceCaller(req), id = try InvoiceValidation.id(req)
        guard let payment = req.parameters.get("payment", as: UUID.self) else { throw InvoiceError.notFound }
        return invoiceJSONResponse(try await invoiceTransaction(req.db) { s in try await takeBack(payment, from: id, caller, on: s) }, status: .ok)
    }

    static func takeBack(_ payment: UUID, from document: UUID, _ caller: InvoiceCaller, on s: any SQLDatabase) async throws -> String {
        _ = try await lock(payment, tenant: caller.tenant, on: s)
        guard let row = try await s.raw("""
            UPDATE invoice_payment_allocations a SET revoked_at = now(), revoked_by = \(bind: caller.user) FROM invoice_payments p
            WHERE a.tenant_id = \(bind: caller.tenant) AND a.payment_id = \(bind: payment) AND a.document_id = \(bind: document) AND a.revoked_at IS NULL AND p.id = a.payment_id
            RETURNING a.id, a.amount = p.amount AS whole, p.direction = 'out' AS refund
            """).first() else { throw InvoiceError.notFound }
        try await caller.audit("invoice.payment.allocation_revoked", "invoice.payment_allocation", try row.decode(column: "id", as: UUID.self), on: s)
        if try row.decode(column: "whole", as: Bool.self) {
            let reason = try row.decode(column: "refund", as: Bool.self) ? "Rückzahlung an der Gutschrift zurückgenommen" : "Zahlung an der Rechnung zurückgenommen"
            try await s.raw("""
                UPDATE invoice_payments SET voided_at = now(), voided_by = \(bind: caller.user), void_reason = \(bind: reason)
                WHERE tenant_id = \(bind: caller.tenant) AND id = \(bind: payment)
                """).run()
            try await caller.audit("invoice.payment.voided", "invoice.payment", payment, on: s)
        }
        return try await balance(document, tenant: caller.tenant, on: s)
    }

    /// Refunds on the credit notes that `notes` selects, as part of a balance. The inner aliases start with `r`: `notes` refers to the
    /// document outside, and an inner table of the same name would hide it and list the refunds of every tenant.
    private static func refundsJSON(notes: String) -> String {
        """
        coalesce((SELECT jsonb_agg(jsonb_build_object('id', upper(ra.id::text), 'payment_id', upper(ra.payment_id::text), 'paid_on', rp.paid_on::text, 'method', rp.method,
            'amount', round(ra.amount, 2)::text, 'credit_note_id', upper(rn.id::text), 'credit_note_number', rn.number, 'confirmed_at', ra.confirmed_at,
            'confirmed_by', upper(ra.confirmed_by::text)) ORDER BY rp.paid_on, ra.confirmed_at, ra.id)
            FROM invoice_payment_allocations ra JOIN invoice_payments rp ON rp.id = ra.payment_id JOIN invoice_documents rn ON rn.id = ra.document_id AND rn.tenant_id = ra.tenant_id
            WHERE ra.revoked_at IS NULL AND ra.document_id IN (\(notes))), '[]'::jsonb)
        """
    }

    /// Balance of a final credit note in the same shape: `total_balance` is the credit of the customer that can still be paid back (negative, as on the invoice).
    private static func creditNoteBalance(_ id: UUID, tenant: UUID, on s: any SQLDatabase) async throws -> String {
        guard let row = try await s.raw("""
            SELECT jsonb_build_object('document_id', upper(n.id::text), 'currency', n.currency, 'gross_total', round(n.gross_total, 2)::text, 'paid', '0.00', 'skonto', '0.00',
              'credited', '0.00', 'refunded', round(n.refunded, 2)::text, 'open_balance', round(n.gross_total + n.refunded, 2)::text, 'total_balance', round(-n.refundable, 2)::text,
              'payment_status', CASE WHEN n.refundable > 0 THEN 'overpaid' ELSE 'settled' END, 'payment_state', CASE WHEN n.refundable > 0 THEN 'overpaid' ELSE 'settled' END,
              'skonto_terms', NULL, 'allocations', '[]'::jsonb, 'refunds', \(unsafeRaw: refundsJSON(notes: "n.id")), 'credit_notes', '[]'::jsonb)::text AS j
            FROM (\(unsafeRaw: refundable)) n WHERE n.tenant_id = \(bind: tenant) AND n.id = \(bind: id)
            """).first() else { throw InvoiceError.notFound }
        return try row.decode(column: "j", as: String.self)
    }

    /// Balance of a final invoice or credit note.
    static func balance(_ req: Request) async throws -> Response {
        invoiceJSONResponse(try await balance(try InvoiceValidation.id(req), tenant: try req.requireTenant().tenantID, on: try sql(req.db)), status: .ok)
    }

    static func balance(_ id: UUID, tenant: UUID, on s: any SQLDatabase) async throws -> String {
        guard let doc = try await s.raw("SELECT kind, status FROM invoice_documents WHERE tenant_id = \(bind: tenant) AND id = \(bind: id)").first() else { throw InvoiceError.notFound }
        guard try doc.decode(column: "status", as: String.self) == "final" else { throw HubError(.conflict, "document_not_final") }
        let kind = try doc.decode(column: "kind", as: String.self)
        if kind == "credit_note" { return try await creditNoteBalance(id, tenant: tenant, on: s) }
        guard kind == "invoice" else { throw InvoiceError.invalid("id", "not_an_invoice") }
        guard let row = try await s.raw("""
            SELECT jsonb_build_object('document_id', upper(b.id::text), 'currency', b.currency, 'gross_total', round(b.gross_total, 2)::text, 'paid', round(b.paid, 2)::text,
              'skonto', round(b.skonto, 2)::text, 'credited', round(b.credited, 2)::text, 'refunded', round(b.refunded, 2)::text, 'open_balance', round(b.gross_total - b.paid - b.skonto, 2)::text,
              'total_balance', round(b.remaining, 2)::text,
              'payment_status', \(unsafeRaw: paymentStatus(alias: "b")),
              'payment_state', \(unsafeRaw: paymentStatus(alias: "b", includesListStates: true)),
              'skonto_terms', CASE WHEN b.skonto_percent IS NULL THEN NULL ELSE jsonb_build_object('percent', b.skonto_percent::text, 'days', b.skonto_days,
                  'deadline', b.skonto_deadline::text, 'amount', b.skonto_max::numeric(18,2)::text) END,
              'allocations', coalesce((SELECT jsonb_agg(jsonb_build_object('id', upper(a.id::text), 'payment_id', upper(a.payment_id::text), 'paid_on', p.paid_on::text, 'method', p.method,
                  'amount', round(a.amount, 2)::text, 'skonto_amount', round(a.skonto_amount, 2)::text, 'overpayment', a.overpayment, 'confirmed_at', a.confirmed_at,
                  'confirmed_by', upper(a.confirmed_by::text)) ORDER BY p.paid_on, a.confirmed_at, a.id)
                  FROM invoice_payment_allocations a JOIN invoice_payments p ON p.id = a.payment_id WHERE a.document_id = b.id AND a.revoked_at IS NULL), '[]'::jsonb),
              'refunds', \(unsafeRaw: refundsJSON(notes: "SELECT l.to_document_id FROM invoice_document_links l WHERE l.from_document_id = b.id AND l.kind = 'credit_note'")),
              'credit_notes', coalesce((SELECT jsonb_agg(jsonb_build_object('id', upper(n.id::text), 'number', n.number, 'gross_total', round(n.gross_total, 2)::text) ORDER BY n.number)
                  FROM invoice_document_links l JOIN invoice_documents n ON n.id = l.to_document_id
                  WHERE l.from_document_id = b.id AND l.kind = 'credit_note' AND n.status = 'final'), '[]'::jsonb))::text AS j
            FROM (\(unsafeRaw: balances)) b WHERE b.tenant_id = \(bind: tenant) AND b.id = \(bind: id)
            """).first() else { throw InvoiceError.notFound }
        return try row.decode(column: "j", as: String.self)
    }
}
