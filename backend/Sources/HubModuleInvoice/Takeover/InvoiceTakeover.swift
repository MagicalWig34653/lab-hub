import Vapor
import Fluent
import SQLKit
import HubCore

// Card 2197CF55: takes over customers and articles from the previous invoice program. The page reads them from its database in the browser; here every
// entry carries a stable `origin_ref`. What was taken over once stays as it is now in LAB hub: a second run adds only what is new.
// The preview is the same run, rolled back at the end, so its numbers are the numbers of the real one.

struct TakeoverBody: Content, Sendable {
    struct Customer: Content, Sendable {
        var origin_ref: String?
        var kind: String?, name: String?, first_name: String?, last_name: String?, vat_id: String?, note: String?, is_supplier: Bool?, is_customer: Bool?
        var addresses: [AddressDTO]?, emails: [EmailDTO]?, bank_accounts: [BankAccountDTO]?
    }
    struct Item: Content, Sendable {
        var origin_ref: String?
        var sku: String?, name: String?, description: String?, unit: String?, unit_price: String?, price_includes_tax: Bool?, tax_rate: String?
    }
    var format: String?
    var version: Int?
    var dry_run: Bool?
    /// Used for articles without a tax rate of their own; without it they are not taken over.
    var default_tax_rate: String?
    var customers: [Customer]?
    var items: [Item]?
}

struct TakeoverReport: Content, Sendable {
    struct Counts: Content, Sendable {
        /// `linked`: an entry with the same name (articles: number and name) existed already and is used further.
        var created = 0, linked = 0, present = 0, rejected = 0
    }
    struct Note: Content, Sendable {
        enum Code: String, Content, Sendable { case linked, rejected, number_taken, tax_rate_missing }
        let kind: String
        let name: String
        let code: Code
        /// Only for `rejected`: the field that does not fit.
        let field: String?
    }
    var dry_run: Bool
    var customers = Counts(), items = Counts()
    var notes: [Note] = []
}

enum InvoiceTakeover {
    static let format = "lab-hub-master-data", version = 1
    static let maxEntries = 10_000

    private struct Preview: Error { let report: TakeoverReport }
    private struct Context: Sendable { let tenant: UUID, actor: UUID, requestID: String }

    static func run(_ body: TakeoverBody, tenant: UUID, actor: UUID, requestID: String, on db: any Database) async throws -> TakeoverReport {
        guard body.format == format, body.version == version else { throw InvoiceError.invalid("format", "unknown") }
        let customers = body.customers ?? [], items = body.items ?? []
        guard !customers.isEmpty || !items.isEmpty else { throw InvoiceError.invalid("customers", "required") }
        guard customers.count + items.count <= maxEntries else { throw InvoiceError.invalid("customers", "too_many") }
        for (field, refs) in [("customers", customers.map(\.origin_ref)), ("items", items.map(\.origin_ref))] {
            guard refs.allSatisfy({ (1...200).contains($0?.count ?? 0) && $0?.contains("\0") == false }) else { throw InvoiceError.invalid("\(field).origin_ref") }
            guard Set(refs).count == refs.count else { throw InvoiceError.invalid("\(field).origin_ref", "duplicate") }
        }
        var tax: String?
        if let raw = body.default_tax_rate, !raw.isEmpty {
            guard let rate = InvoiceValidation.decimal(raw, intDigits: 3, min: 0, max: 100) else { throw InvoiceError.invalid("default_tax_rate") }
            tax = rate
        }
        let context = Context(tenant: tenant, actor: actor, requestID: requestID), dryRun = body.dry_run ?? true, defaultTax = tax
        do {
            return try await db.transaction { tx in
                let s = try sql(tx)
                // Two runs at once (double click, two people) come one after the other; the second finds everything present.
                try await s.raw("SELECT pg_advisory_xact_lock(hashtextextended(\(bind: "invoice.takeover:" + tenant.uuidString), 0))").run()
                var report = TakeoverReport(dry_run: dryRun)
                for customer in customers { try await take(customer, context, into: &report, on: tx) }
                for item in items { try await take(item, defaultTax: defaultTax, context, into: &report, on: s) }
                if dryRun { throw Preview(report: report) }
                try await AuditLog.record(AuditEvent(action: "invoice.takeover.finished", actor: actor, tenant: tenant, subjectType: "invoice.takeover", subjectID: nil,
                                                     meta: ["customers": .number(Int64(report.customers.created)), "items": .number(Int64(report.items.created))], requestID: requestID), on: s)
                return report
            }
        } catch let preview as Preview { return preview.report }
    }

    // MARK: Customers

    private static func take(_ c: TakeoverBody.Customer, _ x: Context, into report: inout TakeoverReport, on db: any Database) async throws {
        let s = try sql(db), ref = c.origin_ref ?? ""
        // Also a customer deleted or merged here since then counts as present: it does not come back.
        if try await s.raw("""
            SELECT 1 AS x FROM invoice_takeover_origins o JOIN contacts c ON c.id = o.record_id AND c.tenant_id = o.tenant_id
            WHERE o.tenant_id = \(bind: x.tenant) AND o.kind = 'customer' AND o.origin_ref = \(bind: ref)
            """).first() != nil { report.customers.present += 1; return }
        let person = c.kind == "person"
        let input = ContactBody(kind: c.kind ?? "organization", display_name: c.name, first_name: person ? c.first_name : nil, last_name: person ? c.last_name : nil,
                                company_name: person ? nil : c.name, vat_id: c.vat_id, is_customer: c.is_customer ?? true, is_supplier: c.is_supplier ?? false,
                                note: c.note, addresses: c.addresses ?? [], emails: c.emails ?? [], bank_accounts: c.bank_accounts ?? [])
        let fields: ContactFields
        do { fields = try ContactFields(input, creating: true) } catch let e as HubError {
            report.customers.rejected += 1
            report.notes.append(.init(kind: "customer", name: String((c.name ?? "").prefix(200)), code: .rejected, field: e.errors.first?.field))
            return
        }
        let name = (c.name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let id: UUID
        if let existing = try await sameContact(name, addresses: fields.addresses ?? [], tenant: x.tenant, on: s) {
            // The entry in LAB hub wins; only what it does not have yet is added.
            let has = try await ContactService.load(existing, tenant: x.tenant, on: s)
            var added = ContactBody()
            if c.is_customer ?? true { added.is_customer = true }
            if c.is_supplier == true { added.is_supplier = true }
            if (has?.addresses ?? []).isEmpty { added.addresses = c.addresses }
            if (has?.emails ?? []).isEmpty { added.emails = c.emails }
            if (has?.bank_accounts ?? []).isEmpty { added.bank_accounts = c.bank_accounts }
            if has?.note == nil { added.note = c.note }
            if has?.vat_id == nil { added.vat_id = c.vat_id }
            _ = try await ContactService.update(existing, tenant: x.tenant, actor: x.actor, fields: try ContactFields(added, creating: false), requestID: x.requestID, on: db)
            id = existing
            report.customers.linked += 1
            report.notes.append(.init(kind: "customer", name: name, code: .linked, field: nil))
        } else {
            id = try await ContactService.create(tenant: x.tenant, actor: x.actor, fields: fields, requestID: x.requestID, on: db).id
            report.customers.created += 1
        }
        try await remember("customer", ref, id, x.tenant, on: s)
    }

    /// The one contact of the same name that did not come from a takeover. A different postal code means a different customer.
    private static func sameContact(_ name: String, addresses: [AddressDTO], tenant: UUID, on s: any SQLDatabase) async throws -> UUID? {
        let codes = addresses.compactMap(\.postal_code)
        let rows = try await s.raw("""
            SELECT c.id FROM contacts c WHERE c.tenant_id = \(bind: tenant) AND lower(c.display_name) = lower(\(bind: name)) AND c.deleted_at IS NULL AND c.merged_into IS NULL
              AND NOT EXISTS (SELECT 1 FROM invoice_takeover_origins o WHERE o.tenant_id = c.tenant_id AND o.kind = 'customer' AND o.record_id = c.id)
              AND (cardinality(\(bind: codes)::text[]) = 0
                   OR NOT EXISTS (SELECT 1 FROM contact_addresses a WHERE a.tenant_id = c.tenant_id AND a.contact_id = c.id AND a.postal_code IS NOT NULL)
                   OR EXISTS (SELECT 1 FROM contact_addresses a WHERE a.tenant_id = c.tenant_id AND a.contact_id = c.id AND a.postal_code = ANY(\(bind: codes)::text[])))
            LIMIT 2
            """).all()
        return rows.count == 1 ? try rows[0].decode(column: "id", as: UUID.self) : nil
    }

    // MARK: Articles

    private static let itemSpec = InvoiceMasterSpec.all.first { $0.segment == "items" }!

    private static func take(_ i: TakeoverBody.Item, defaultTax: String?, _ x: Context, into report: inout TakeoverReport, on s: any SQLDatabase) async throws {
        let ref = i.origin_ref ?? "", name = (i.name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        func note(_ code: TakeoverReport.Note.Code, _ field: String? = nil) { report.notes.append(.init(kind: "item", name: String(name.prefix(200)), code: code, field: field)) }
        // Like a deleted customer, an article deleted here since then counts as present: it does not come back (card 3FC0EF22).
        if try await s.raw("""
            SELECT 1 AS x FROM invoice_takeover_origins WHERE tenant_id = \(bind: x.tenant) AND kind = 'item' AND origin_ref = \(bind: ref)
            """).first() != nil { report.items.present += 1; return }
        guard let rate = i.tax_rate ?? defaultTax else { report.items.rejected += 1; note(.tax_rate_missing); return }
        var body: [String: InvoiceJSON] = ["name": .string(name), "tax_rate": .string(rate), "price_includes_tax": .bool(i.price_includes_tax ?? false)]
        for (key, value) in [("sku", i.sku), ("description", i.description), ("unit", i.unit), ("unit_price", i.unit_price)] { if let value { body[key] = .string(value) } }
        var values: [String: InvoiceValue]
        do { values = try await itemSpec.checked(body, requireAll: true, tenant: x.tenant, on: s) } catch let e as HubError {
            report.items.rejected += 1; note(.rejected, e.errors.first?.field); return
        }
        if let sku = values["sku"]?.string,
           let taken = try await s.raw("""
               SELECT i.id, lower(i.name) = lower(\(bind: name)) AND NOT EXISTS (SELECT 1 FROM invoice_takeover_origins o WHERE o.tenant_id = i.tenant_id AND o.kind = 'item' AND o.record_id = i.id) AS same
               FROM invoice_items i WHERE i.tenant_id = \(bind: x.tenant) AND lower(i.sku) = lower(\(bind: sku))
               """).first() {
            if try taken.decode(column: "same", as: Bool.self) {
                try await remember("item", ref, try taken.decode(column: "id", as: UUID.self), x.tenant, on: s)
                report.items.linked += 1; note(.linked)
                return
            }
            // Two articles cannot carry the same number: this one comes without it.
            values["sku"] = nil
            note(.number_taken)
        }
        let id = try await itemSpec.insert(values, tenant: x.tenant, actor: x.actor, requestID: x.requestID, on: s)
        try await remember("item", ref, id, x.tenant, on: s)
        report.items.created += 1
    }

    private static func remember(_ kind: String, _ ref: String, _ id: UUID, _ tenant: UUID, on s: any SQLDatabase) async throws {
        try await s.raw("""
            INSERT INTO invoice_takeover_origins (tenant_id, kind, origin_ref, record_id) VALUES (\(bind: tenant), \(bind: kind), \(bind: ref), \(bind: id))
            ON CONFLICT (tenant_id, kind, origin_ref) DO UPDATE SET record_id = EXCLUDED.record_id, created_at = now()
            """).run()
    }

    static func route(_ req: Request) async throws -> Response {
        // Customers belong to the core and have their own rights; the route itself asks for those of the articles.
        for permission in ["contact.contact.create", "contact.contact.update"] where !Permissions.of(try req.requireTenant().role).contains(permission) { throw HubError(.forbidden, "forbidden") }
        guard let body = try? req.content.decode(TakeoverBody.self) else { throw InvoiceError.invalid("body") }
        let report = try await run(body, tenant: try req.requireTenant().tenantID, actor: try req.requireAuth().user.id, requestID: req.requestId, on: req.db)
        return try await report.encodeResponse(for: req)
    }
}
