import Vapor
import SQLKit
import HubCore

// Card 841EB776: the tables of documents, customers and articles, sorted and filtered over all entries.
// Routes and MCP tools build the same filter values and share these functions, so both answer alike.

/// Filter values of the document list; empty means not set.
struct DocumentFilter: Sendable {
    var q: String?
    /// Exact document number.
    var number: String?
    var kinds: [String] = [], states: [String] = [], contacts: [UUID] = [], currencies: [String] = []
    var from: String?, to: String?, min: String?, max: String?, status: String?
    /// Finished invoices with an open amount: all of them, the overdue ones or those due within the warning days.
    var unpaid: String?

    static let kindOrder = ["quote", "order_confirmation", "delivery_note", "invoice", "credit_note"]
    /// `final`: finished and not payable (quote, order, delivery note, credit note).
    static let stateOrder = ["overdue", "open", "draft", "final", "paid", "cancelled"]
    static let paymentStates: Set<String> = ["overdue", "open", "paid"]
    static let sortKeys = ["created", "date", "number", "kind", "customer", "total", "state", "due"]

    func validate(canSeePayments: Bool) throws {
        if let status, !["draft", "final", "cancelled"].contains(status) { throw InvoiceError.invalid("status") }
        if !kinds.allSatisfy(Self.kindOrder.contains) { throw InvoiceError.invalid("kind") }
        if !states.allSatisfy(Self.stateOrder.contains) { throw InvoiceError.invalid("state") }
        if !currencies.allSatisfy({ $0.range(of: "^[A-Z]{3}$", options: .regularExpression) != nil }) { throw InvoiceError.invalid("currency") }
        for (name, date) in [("from", from), ("to", to)] where date.map({ !InvoiceValidation.date($0) }) == true { throw InvoiceError.invalid(name) }
        for (name, amount) in [("min", min), ("max", max)] where amount.map({ $0.range(of: #"^-?\d{1,12}(\.\d{1,2})?$"#, options: .regularExpression) == nil }) == true {
            throw InvoiceError.invalid(name)
        }
        if let unpaid, InvoicePayments.openItemFilters[unpaid] == nil { throw InvoiceError.invalid("unpaid") }
        // Without the right to see payments, no filter may tell whether an invoice is paid.
        if !canSeePayments, unpaid != nil || states.contains(where: Self.paymentStates.contains) { throw HubError(.forbidden, "forbidden") }
    }
}

struct CustomerFilter: Sendable {
    var q: String?
    var cities: [String] = []
    /// Only customers with an unpaid invoice.
    var open = false

    static let sortKeys = ["name", "city", "email", "open"]
}

struct ItemFilter: Sendable {
    var q: String?
    var units: [String] = [], taxRates: [String] = []
    var active: Bool?

    static let sortKeys = ["name", "sku", "unit", "price", "tax"]
}

private func list(_ values: [String]) -> SQLQueryString {
    var q: SQLQueryString = "("
    for (index, value) in values.enumerated() {
        if index > 0 { q += ", " }
        q += "\(bind: value)"
    }
    q += ")"
    return q
}

private func condition(_ column: String, in values: [String]) -> SQLQueryString {
    var q: SQLQueryString = "\(unsafeRaw: column) IN "
    q += list(values)
    return q
}

/// Documents keep the contact they were written for; after a merge they count for the contact that remains.
private func mergedContacts(tenant: UUID) -> SQLQueryString {
    """
    (WITH RECURSIVE m AS (SELECT id AS source, merged_into AS target FROM contacts WHERE tenant_id = \(bind: tenant) AND merged_into IS NOT NULL
       UNION ALL SELECT m.source, c.merged_into FROM m JOIN contacts c ON c.id = m.target AND c.merged_into IS NOT NULL)
     SELECT m.source, m.target FROM m JOIN contacts t ON t.id = m.target AND t.merged_into IS NULL)
    """
}

private func collated(_ column: String) -> String { "lower(\(column)) COLLATE \"und-x-icu\"" }

enum InvoiceTables {
    private static let itemSpec = InvoiceMasterSpec.all.first { $0.segment == "items" }!

    /// Documents as the API lists them; `item` overrides the JSON of one row (alias `r` of `invoice_documents`).
    static func documents(_ filter: DocumentFilter, page: TableQuery.Page, tenant: UUID, canSeePayments: Bool, item: SQLQueryString? = nil,
                          on s: any SQLDatabase) async throws -> String {
        try filter.validate(canSeePayments: canSeePayments)
        let status = InvoicePayments.paymentStatus(alias: "b", includesListStates: true)
        let kindRank = DocumentFilter.kindOrder.enumerated().map { "WHEN '\($0.element)' THEN \($0.offset)" }.joined(separator: " ")
        let stateRank = DocumentFilter.stateOrder.enumerated().map { "WHEN '\($0.element)' THEN \($0.offset)" }.joined(separator: " ")
        let state = canSeePayments ? """
            CASE WHEN d.status <> 'final' THEN d.status
              WHEN d.kind = 'invoice' THEN CASE (\(status)) WHEN 'overdue' THEN 'overdue' WHEN 'open' THEN 'open' WHEN 'partial' THEN 'open' WHEN 'credited' THEN 'cancelled' ELSE 'paid' END
              ELSE 'final' END
            """ : "d.status"
        var rows: SQLQueryString = """
            SELECT x.*, CASE x.kind \(unsafeRaw: kindRank) END AS kind_rank, CASE x.state \(unsafeRaw: stateRank) END AS state_rank,
              to_char(x.issue_date, 'YYYY') AS year
            FROM (SELECT d.id, d.kind, d.status, coalesce(mg.target, d.contact_id) AS contact_id, d.number, d.issue_date, d.due_date, d.gross_total, d.currency, d.created_at,
                coalesce(d.recipient->>'display_name', c.display_name) AS customer, coalesce(c.display_name, d.recipient->>'display_name') AS contact_label,
                \(unsafeRaw: canSeePayments ? "b.remaining" : "NULL::numeric") AS remaining, \(unsafeRaw: state) AS state
              FROM invoice_documents d
              LEFT JOIN 
            """
        rows += mergedContacts(tenant: tenant)
        rows += " mg ON mg.source = d.contact_id LEFT JOIN contacts c ON c.tenant_id = d.tenant_id AND c.id = coalesce(mg.target, d.contact_id) AND c.deleted_at IS NULL"
        if canSeePayments {
            rows += " LEFT JOIN (SELECT * FROM (\(unsafeRaw: InvoicePayments.balances)) o WHERE o.tenant_id = \(bind: tenant)) b ON b.id = d.id AND d.status = 'final' AND d.kind = 'invoice'"
        }
        rows += " WHERE d.tenant_id = \(bind: tenant)"
        if let pattern = TableQuery.pattern(filter.q) {
            rows += """
                 AND (d.number ILIKE \(bind: pattern) OR coalesce(d.recipient->>'display_name', c.display_name) ILIKE \(bind: pattern)
                   OR d.header_text ILIKE \(bind: pattern) OR d.footer_text ILIKE \(bind: pattern)
                   OR EXISTS (SELECT 1 FROM invoice_lines l WHERE l.tenant_id = d.tenant_id AND l.document_id = d.id AND l.description ILIKE \(bind: pattern)))
                """
        }
        rows += ") x"

        var filters: [TableQuery.Filter] = []
        if let value = filter.number { filters.append(.init(nil, "r.number = \(bind: value)")) }
        if let value = filter.status { filters.append(.init(nil, "r.status = \(bind: value)")) }
        if !filter.kinds.isEmpty { filters.append(.init("kind", condition("r.kind", in: filter.kinds))) }
        if !filter.states.isEmpty { filters.append(.init("state", condition("r.state", in: filter.states))) }
        if !filter.contacts.isEmpty {
            var q: SQLQueryString = "r.contact_id IN ("
            for (index, id) in filter.contacts.enumerated() { q += index > 0 ? ", \(bind: id)" : "\(bind: id)" }
            q += ")"
            filters.append(.init("contact", q))
        }
        if !filter.currencies.isEmpty { filters.append(.init("currency", condition("r.currency", in: filter.currencies))) }
        if let value = filter.from { filters.append(.init("year", "r.issue_date >= \(bind: value)::text::date")) }
        if let value = filter.to { filters.append(.init("year", "r.issue_date <= \(bind: value)::text::date")) }
        if let value = filter.min { filters.append(.init(nil, "r.gross_total >= \(bind: value)::text::numeric")) }
        if let value = filter.max { filters.append(.init(nil, "r.gross_total <= \(bind: value)::text::numeric")) }
        if let unpaid = filter.unpaid, let due = InvoicePayments.openItemFilters[unpaid] {
            filters.append(.init(nil, "\(unsafeRaw: InvoicePayments.openItemBase) AND \(unsafeRaw: due)"))
        }

        let table = TableQuery(rows: rows, filters: filters,
            sorts: ["created": "created_at", "date": "issue_date", "number": collated("number"), "kind": "kind_rank", "customer": collated("customer"),
                    "total": "gross_total", "state": "state_rank", "due": "due_date"],
            defaultSort: ("created", true), tiebreak: "created_at DESC, id",
            facets: [.init("kind", value: "kind"), .init("state", value: "state"), .init("contact", value: "contact_id", label: "contact_label"),
                     .init("year", value: "year"), .init("currency", value: "currency")])
        let payment = canSeePayments ? """
            CASE WHEN r.status = 'final' AND r.kind = 'invoice' THEN (
                SELECT \(InvoicePayments.paymentStatus(alias: "b", includesListStates: true))
                FROM (\(InvoicePayments.balances)) b WHERE b.tenant_id = r.tenant_id AND b.id = r.id
            ) END
            """ : "NULL"
        return try await table.json(page: page, item: item ?? "\(unsafeRaw: InvoiceDocuments.listJSON(paymentState: payment))", table: "invoice_documents", on: s)
    }

    /// Customers with the city and e-mail of their first entry and, for who may see payments, the number of unpaid invoices.
    static func customers(_ filter: CustomerFilter, page: TableQuery.Page, tenant: UUID, canSeePayments: Bool, on s: any SQLDatabase) async throws -> String {
        if filter.open, !canSeePayments { throw HubError(.forbidden, "forbidden") }
        var rows: SQLQueryString = """
            SELECT c.id, c.display_name AS name, c.vat_id,
              (SELECT a.city FROM contact_addresses a WHERE a.tenant_id = c.tenant_id AND a.contact_id = c.id ORDER BY a.position, a.id LIMIT 1) AS city,
              (SELECT e.email FROM contact_emails e WHERE e.tenant_id = c.tenant_id AND e.contact_id = c.id ORDER BY e.position, e.id LIMIT 1) AS email,
            """
        rows += canSeePayments ? " coalesce(o.n, 0)::int AS open_invoices" : " NULL::int AS open_invoices"
        rows += " FROM contacts c"
        if canSeePayments {
            rows += " LEFT JOIN (SELECT coalesce(mg.target, x.contact_id) AS contact_id, count(*) AS n FROM (\(unsafeRaw: InvoicePayments.balances)) x LEFT JOIN "
            rows += mergedContacts(tenant: tenant)
            rows += " mg ON mg.source = x.contact_id WHERE x.tenant_id = \(bind: tenant) AND x.status = 'final' AND x.kind = 'invoice' AND x.remaining > 0 GROUP BY 1) o ON o.contact_id = c.id"
        }
        rows += " WHERE c.tenant_id = \(bind: tenant) AND c.deleted_at IS NULL AND c.merged_into IS NULL AND c.is_customer"
        if let pattern = TableQuery.pattern(filter.q) {
            rows += """
                 AND (c.display_name ILIKE \(bind: pattern) OR c.vat_id ILIKE \(bind: pattern)
                   OR EXISTS (SELECT 1 FROM contact_aliases a WHERE a.contact_id = c.id AND a.alias ILIKE \(bind: pattern))
                   OR EXISTS (SELECT 1 FROM contact_emails e WHERE e.contact_id = c.id AND e.email ILIKE \(bind: pattern))
                   OR EXISTS (SELECT 1 FROM contact_addresses a WHERE a.contact_id = c.id AND a.city ILIKE \(bind: pattern)))
                """
        }
        var filters: [TableQuery.Filter] = []
        if !filter.cities.isEmpty { filters.append(.init("city", condition("r.city", in: filter.cities))) }
        if filter.open { filters.append(.init("open", "r.open_invoices > 0")) }
        var facets: [TableQuery.Facet] = [.init("city", value: "city")]
        if canSeePayments { facets.append(.init("open", value: "(CASE WHEN open_invoices > 0 THEN 'true' END)")) }
        let table = TableQuery(rows: rows, filters: filters,
            sorts: ["name": collated("name"), "city": collated("city"), "email": collated("email"), "open": "open_invoices"],
            defaultSort: ("name", false), tiebreak: "\(collated("name")), id", facets: facets)
        // The rows of the query already hold everything one entry shows, so the items come from them.
        return try await table.json(page: page, item: """
            jsonb_build_object('id', upper(r.id::text), 'name', r.name, 'city', r.city, 'email', r.email, 'vat_id', r.vat_id, 'open_invoices', r.open_invoices)::text
            """, table: "hit", on: s)
    }

    static func items(_ filter: ItemFilter, page: TableQuery.Page, tenant: UUID, on s: any SQLDatabase) async throws -> String {
        for rate in filter.taxRates where rate.range(of: #"^\d{1,3}(\.\d{1,4})?$"#, options: .regularExpression) == nil { throw InvoiceError.invalid("tax_rate") }
        var rows: SQLQueryString = """
            SELECT i.id, i.name, i.sku, i.unit, i.unit_price, i.tax_rate, i.active,
              trim_scale(i.tax_rate)::text AS tax_value, i.active::text AS active_value
            FROM invoice_items i WHERE i.tenant_id = \(bind: tenant)
            """
        if let pattern = TableQuery.pattern(filter.q) { rows += " AND (i.name ILIKE \(bind: pattern) OR i.sku ILIKE \(bind: pattern) OR i.description ILIKE \(bind: pattern))" }
        var filters: [TableQuery.Filter] = []
        if !filter.units.isEmpty { filters.append(.init("unit", condition("r.unit", in: filter.units))) }
        if !filter.taxRates.isEmpty {
            var q: SQLQueryString = "r.tax_rate IN ("
            for (index, rate) in filter.taxRates.enumerated() { q += index > 0 ? ", \(bind: rate)::text::numeric" : "\(bind: rate)::text::numeric" }
            q += ")"
            filters.append(.init("tax_rate", q))
        }
        if let active = filter.active { filters.append(.init("active", "r.active = \(bind: active)")) }
        let table = TableQuery(rows: rows, filters: filters,
            sorts: ["name": collated("name"), "sku": collated("sku"), "unit": collated("unit"), "price": "unit_price", "tax": "tax_rate"],
            defaultSort: ("name", false), tiebreak: "\(collated("name")), id",
            facets: [.init("unit", value: "unit"), .init("tax_rate", value: "tax_value"), .init("active", value: "active_value")])
        return try await table.json(page: page, item: "\(unsafeRaw: itemSpec.json)", table: "invoice_items", on: s)
    }
}

/// HTTP adapters: filter values from the query string.
enum InvoiceTableRoutes {
    private static func canSeePayments(_ permissions: Set<String>) -> Bool { permissions.contains("invoice.payment.read") }

    static func documents(_ req: Request) async throws -> Response {
        let context = try req.requireTenant()
        var filter = DocumentFilter()
        filter.q = req.query["q"]
        filter.status = req.query["status"]
        filter.kinds = req.queryValues("kind")
        filter.states = req.queryValues("state")
        filter.currencies = req.queryValues("currency")
        filter.contacts = try req.queryValues("contact_id").map { guard let id = UUID(uuidString: $0) else { throw InvoiceError.invalid("contact_id") }; return id }
        filter.from = req.query["from"]; filter.to = req.query["to"]
        filter.min = req.query["min"]; filter.max = req.query["max"]
        filter.unpaid = req.query["unpaid"]
        return invoiceJSONResponse(try await InvoiceTables.documents(filter, page: try TableQuery.Page(req), tenant: context.tenantID,
                                                                     canSeePayments: canSeePayments(context.permissions), on: sql(req.db)), status: .ok)
    }

    static func customers(_ req: Request) async throws -> Response {
        let context = try req.requireTenant()
        // The page shows contacts of the core: the module permission of the route alone does not open them.
        guard context.permissions.contains("contact.contact.read") else { throw HubError(.forbidden, "forbidden") }
        var filter = CustomerFilter()
        filter.q = req.query["q"]
        filter.cities = req.queryValues("city")
        filter.open = req.query[String.self, at: "open"] == "true"
        return invoiceJSONResponse(try await InvoiceTables.customers(filter, page: try TableQuery.Page(req), tenant: context.tenantID,
                                                                     canSeePayments: canSeePayments(context.permissions), on: sql(req.db)), status: .ok)
    }

    static func items(_ req: Request) async throws -> Response {
        var filter = ItemFilter()
        filter.q = req.query["q"]
        filter.units = req.queryValues("unit")
        filter.taxRates = req.queryValues("tax_rate")
        if let raw: String = req.query["active"] {
            guard raw == "true" || raw == "false" else { throw InvoiceError.invalid("active") }
            filter.active = raw == "true"
        }
        return invoiceJSONResponse(try await InvoiceTables.items(filter, page: try TableQuery.Page(req), tenant: try req.requireTenant().tenantID, on: sql(req.db)), status: .ok)
    }
}
