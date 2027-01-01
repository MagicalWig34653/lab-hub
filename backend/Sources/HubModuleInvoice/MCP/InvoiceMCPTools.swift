import Vapor
import Fluent
import SQLKit
import HubCore

// Card 0CED3CEF: customers and sender data for agents, with the rights of the pages "Kunden" and "Absenderdaten".
// Pure adapters: `ContactService` and `InvoiceSettings` hold the rules. A customer is a contact marked `is_customer`; the tools show the fields of the customer form
// (first address, first e-mail) and leave everything else of the contact (further addresses, bank accounts, aliases, other roles) untouched.

private struct CustomerView: Encodable {
    let id: UUID, kind: String, name: String, first_name: String?, last_name: String?, street: String?, postal_code: String?, city: String?, country: String?
    let email: String?, vat_id: String?, note: String?, is_customer: Bool, merged_into: UUID?
    /// Other contacts with the same VAT id or bank account; a hint, nothing is merged.
    let possible_duplicates: [DuplicateHint]?

    init(_ c: ContactOut) {
        let address = c.addresses?.first
        id = c.id; kind = c.kind; name = c.display_name; first_name = c.first_name; last_name = c.last_name
        street = address?.street; postal_code = address?.postal_code; city = address?.city; country = address?.country
        email = c.emails?.first?.email; vat_id = c.vat_id; note = c.note; is_customer = c.is_customer; merged_into = c.merged_into
        possible_duplicates = c.duplicates.flatMap { $0.isEmpty ? nil : $0 }
    }
}
private struct CustomerRow: Encodable { let id: UUID, name: String, city: String?, email: String?, vat_id: String? }
private struct CustomerPage: Encodable { let items: [CustomerRow]; let next_cursor: String? }
private struct CustomerRemoval: Encodable { let result: String }

enum InvoiceMCP {
    static let readCustomers = "invoice.customers.read", writeCustomers = "invoice.customers.write", readSender = "invoice.sender.read", writeSender = "invoice.sender.write"
    static let scopes = [readCustomers, writeCustomers, readSender, writeSender] + itemScopes + documentScopes

    /// `sort`, `order`, `limit` and `offset` of a list tool.
    static func tablePage(_ a: MCPArguments, defaultLimit: Int, maxLimit: Int) throws -> TableQuery.Page {
        var descending: Bool?
        if let order = try a.string("order") {
            guard order == "asc" || order == "desc" else { throw InvoiceError.invalid("order") }
            descending = order == "desc"
        }
        return try TableQuery.Page(sort: try a.string("sort"), descending: descending, limit: try a.int("limit", in: 1...maxLimit) ?? defaultLimit,
                                   offset: try a.int("offset", in: 0...1_000_000))
    }

    private static let addressFields: Set<String> = ["street", "postal_code", "city", "country"]
    private static let customerFields: Set<String> = addressFields.union(["kind", "name", "first_name", "last_name", "email", "vat_id", "note"])
    private static let customerProperties = """
        "kind":{"type":"string","enum":["organization","person"]},
        "name":{"type":"string","maxLength":200,"description":"Company name (kind organization)."},
        "first_name":{"type":"string","maxLength":200,"description":"kind person"},"last_name":{"type":"string","maxLength":200,"description":"kind person"},
        "street":{"type":"string","maxLength":200,"description":"Street and number."},"postal_code":{"type":"string","maxLength":20},"city":{"type":"string","maxLength":200},
        "country":{"type":"string","description":"ISO 3166-1 alpha-2, e.g. DE."},"email":{"type":"string"},"vat_id":{"type":"string","description":"e.g. DE123456789"},
        "note":{"type":"string","maxLength":4000,"description":"Internal note, never printed."}
        """
    private static let senderFields = ["sender_name", "sender_addition", "street", "postal_code", "city", "country", "tax_number", "vat_id", "email", "phone", "mobile", "fax", "website", "bank_name", "iban", "bic", "currency", "abbreviation"]

    /// The contact fields for the given arguments. `current` is the stored contact when changing one; its further addresses and e-mails are kept.
    private static func body(_ a: MCPArguments, current: ContactOut?) throws -> ContactBody {
        func text(_ key: String) throws -> String? { try a.string(key, max: 4000, min: 0) }
        let kind = try text("kind") ?? current?.kind
        var body = ContactBody(kind: try text("kind"), vat_id: try text("vat_id"), is_customer: true, note: try text("note"))
        if kind == "person" {
            let first = try text("first_name"), last = try text("last_name")
            if first != nil || last != nil || current?.kind != "person" {
                let names = [("first_name", first ?? current?.first_name), ("last_name", last ?? current?.last_name)].map { ($0.0, ($0.1 ?? "").trimmingCharacters(in: .whitespacesAndNewlines)) }
                if let missing = names.first(where: { $0.1.isEmpty }) { throw InvoiceError.invalid(missing.0, "required") }
                body.first_name = names[0].1; body.last_name = names[1].1; body.company_name = ""
                body.display_name = names.map(\.1).joined(separator: " ")
            }
            if try text("name") != nil { throw InvoiceError.invalid("name", "not_for_person") }
        } else {
            for key in ["first_name", "last_name"] where try text(key) != nil { throw InvoiceError.invalid(key, "not_for_organization") }
            let name = try text("name")
            if name != nil || current?.kind != "organization" {
                guard let name else { throw InvoiceError.invalid("name", "required") }
                body.display_name = name; body.company_name = name; body.first_name = ""; body.last_name = ""
            }
        }
        if try addressFields.contains(where: { try text($0) != nil }) {
            var addresses = current?.addresses ?? []
            var first = addresses.first ?? AddressDTO()
            if let v = try text("street") { first.street = v }
            if let v = try text("postal_code") { first.postal_code = v }
            if let v = try text("city") { first.city = v }
            if let v = try text("country") { first.country = v }
            if addresses.isEmpty { addresses = [first] } else { addresses[0] = first }
            body.addresses = addresses
        }
        if let email = try text("email") {
            var emails = current?.emails ?? []
            let new = email.trimmingCharacters(in: .whitespaces)
            if new.isEmpty { emails = Array(emails.dropFirst()) } else if emails.isEmpty { emails = [EmailDTO(email: new)] } else { emails[0].email = new }
            body.emails = emails
        }
        return body
    }

    private static func contact(_ a: MCPArguments, _ ctx: MCPContext, on s: any SQLDatabase) async throws -> ContactOut {
        guard let found = try await ContactService.load(try a.requiredUUID("customer_id"), tenant: ctx.tenant, on: s) else { throw InvoiceError.notFound }
        return found
    }

    private static let idSchema = #"{"type":"object","additionalProperties":false,"required":["customer_id"],"properties":{"customer_id":{"type":"string","format":"uuid"}}}"#

    static let tools: [MCPTool] = [
        MCPTool(name: "invoice_list_customers", title: "List customers",
                description: "Customers for offers and invoices, sorted by name unless sort says otherwise, with city, e-mail and the number of unpaid invoices. Filtering and sorting run over all customers; "
                    + "total counts the matches, and next_offset continues. With other_contacts true it lists the contacts that are not customers yet: look there before creating a customer, and turn "
                    + "an existing contact into a customer with invoice_update_customer instead of creating a second entry. city, has_open_invoices, sort, order and offset are for customers only.",
                scope: readCustomers, permission: "contact.contact.read", readOnly: true, inputSchema: """
                {"type":"object","additionalProperties":false,"properties":{"query":{"type":"string","maxLength":200,"description":"Part of the name, e-mail, VAT id or city."},
                "other_contacts":{"type":"boolean","default":false},"city":{"type":"array","items":{"type":"string"}},"has_open_invoices":{"type":"boolean","default":false},
                "sort":{"type":"string","enum":["name","city","email","open"]},"order":{"type":"string","enum":["asc","desc"]},"offset":{"type":"integer","minimum":0},
                "limit":{"type":"integer","minimum":1,"maximum":200,"default":50},
                "cursor":{"type":"string","description":"next_cursor of the previous page (other_contacts only)."}}}
                """) { ctx, a in
            try a.only(["query", "other_contacts", "city", "has_open_invoices", "sort", "order", "offset", "limit", "cursor"])
            if try a.bool("other_contacts") == true {
                try a.only(["query", "other_contacts", "limit", "cursor"])
                let page = HubPageRequest(limit: try a.int("limit", in: 1...HubPageRequest.maxLimit) ?? HubPageRequest.defaultLimit, cursor: try a.string("cursor", max: 1200).map { try PageCursor.decode($0) })
                let found = try await ContactService.list(tenant: ctx.tenant, page: page, q: try a.string("query", max: 200, min: 0), role: "non_customer", kind: nil, sort: .name, on: ctx.db)
                return try mcpResult(CustomerPage(items: found.items.map { CustomerRow(id: $0.id, name: $0.display_name, city: $0.city, email: $0.email, vat_id: $0.vat_id) }, next_cursor: found.next_cursor))
            }
            try a.only(["query", "other_contacts", "city", "has_open_invoices", "sort", "order", "offset", "limit"])
            var filter = CustomerFilter()
            filter.q = try a.string("query", max: 200, min: 0)
            filter.cities = try a.stringList("city")
            filter.open = try a.bool("has_open_invoices") == true
            return Data(try await InvoiceTables.customers(filter, page: try tablePage(a, defaultLimit: 50, maxLimit: 200), tenant: ctx.tenant,
                                                          canSeePayments: ctx.permissions.contains("invoice.payment.read"), on: try sql(ctx.db)).utf8)
        },
        MCPTool(name: "invoice_get_customer", title: "Get a customer", description: "Name, address, e-mail, VAT id and note of one customer or contact.",
                scope: readCustomers, permission: "contact.contact.read", readOnly: true, inputSchema: idSchema) { ctx, a in
            try a.only(["customer_id"])
            return try mcpResult(CustomerView(try await contact(a, ctx, on: try sql(ctx.db))))
        },
        MCPTool(name: "invoice_create_customer", title: "Create a customer",
                description: "Creates a customer. kind organization needs name; kind person needs first_name and last_name. A complete invoice also needs street, postal_code and city.",
                scope: writeCustomers, permission: "contact.contact.create", readOnly: false, inputSchema: """
                {"type":"object","additionalProperties":false,"required":["kind"],"properties":{\(customerProperties)}}
                """) { ctx, a in
            try a.only(customerFields)
            _ = try a.requiredString("kind")
            let fields = try ContactFields(try body(a, current: nil), creating: true)
            return try mcpResult(CustomerView(try await ContactService.create(tenant: ctx.tenant, actor: ctx.user, fields: fields, requestID: ctx.requestID, on: ctx.db)))
        },
        MCPTool(name: "invoice_update_customer", title: "Change a customer",
                description: "Changes only the given fields; an empty text clears a field. A contact that is not a customer yet becomes one. Finished documents stay unchanged.",
                scope: writeCustomers, permission: "contact.contact.update", readOnly: false, inputSchema: """
                {"type":"object","additionalProperties":false,"required":["customer_id"],"properties":{"customer_id":{"type":"string","format":"uuid"},\(customerProperties)}}
                """) { ctx, a in
            try a.only(customerFields.union(["customer_id"]))
            let id = try a.requiredUUID("customer_id")
            let out = try await ctx.db.transaction { tx in
                let s = try sql(tx)
                // Locked before reading: the lists written back below must not undo a change made in the meantime.
                _ = try await s.raw("SELECT 1 AS x FROM contacts WHERE tenant_id = \(bind: ctx.tenant) AND id = \(bind: id) FOR UPDATE").first()
                let fields = try ContactFields(try body(a, current: try await contact(a, ctx, on: s)), creating: false)
                return try await ContactService.update(id, tenant: ctx.tenant, actor: ctx.user, fields: fields, requestID: ctx.requestID, on: tx)
            }
            return try mcpResult(CustomerView(out))
        },
        MCPTool(name: "invoice_delete_customer", title: "Delete a customer",
                description: "Deletes a customer and the customer's data for good, also of entries merged into this customer; ask the person first. Finished documents stay unchanged, open drafts need another customer afterwards. A contact that is also a supplier or a "
                    + "correspondent only stops being a customer (result kept_as_contact).",
                scope: writeCustomers, permission: "contact.contact.delete", readOnly: false, destructive: true, inputSchema: idSchema) { ctx, a in
            try a.only(["customer_id"])
            let result = try await ctx.db.transaction { tx in
                let s = try sql(tx), id = try a.requiredUUID("customer_id")
                _ = try await s.raw("SELECT 1 AS x FROM contacts WHERE tenant_id = \(bind: ctx.tenant) AND id = \(bind: id) FOR UPDATE").first()
                let current = try await contact(a, ctx, on: s)
                guard current.is_customer else { throw InvoiceError.invalid("customer_id", "not_a_customer") }
                if current.is_supplier || current.is_correspondent {
                    _ = try await ContactService.update(id, tenant: ctx.tenant, actor: ctx.user, fields: try ContactFields(ContactBody(is_customer: false), creating: false), requestID: ctx.requestID, on: tx)
                    return "kept_as_contact"
                }
                try await ContactService.delete(id, tenant: ctx.tenant, actor: ctx.user, requestID: ctx.requestID, on: tx)
                return "deleted"
            }
            return try mcpResult(CustomerRemoval(result: result))
        },
        MCPTool(name: "invoice_take_over_master_data", title: "Take over customers and articles",
                description: "Adds customers and articles from another program. Every entry needs a stable origin_ref: running the same data again creates nothing twice, and entries taken over before "
                    + "stay as they are now. dry_run (default true) only reports what would happen; show the person that report before calling it with false. At most 256 KB per call, so send large "
                    + "stocks in parts.",
                scope: writeCustomers, permission: "invoice.master.manage", readOnly: false, inputSchema: """
                {"type":"object","additionalProperties":false,"required":["format","version"],"properties":{"format":{"type":"string","enum":["lab-hub-master-data"]},"version":{"type":"integer","enum":[1]},
                "dry_run":{"type":"boolean","default":true},"default_tax_rate":{"type":"string","description":"Percent, e.g. 19. For articles without a tax_rate; without it they are not taken over."},
                "customers":{"type":"array","items":{"type":"object","additionalProperties":false,"required":["origin_ref","name"],"properties":{"origin_ref":{"type":"string","maxLength":200},
                "kind":{"type":"string","enum":["organization","person"]},"name":{"type":"string","maxLength":200},"first_name":{"type":"string"},"last_name":{"type":"string"},"vat_id":{"type":"string"},
                "note":{"type":"string","maxLength":4000},"is_customer":{"type":"boolean","default":true},"is_supplier":{"type":"boolean","default":false},
                "addresses":{"type":"array","items":{"type":"object","properties":{"label":{"type":"string"},"street":{"type":"string"},"postal_code":{"type":"string"},"city":{"type":"string"},
                "country":{"type":"string","description":"ISO 3166-1 alpha-2"}}}},"emails":{"type":"array","items":{"type":"object","required":["email"],"properties":{"email":{"type":"string"},"label":{"type":"string"}}}},
                "bank_accounts":{"type":"array","items":{"type":"object","required":["iban"],"properties":{"iban":{"type":"string"},"bic":{"type":"string"},"holder":{"type":"string"}}}}}}},
                "items":{"type":"array","items":{"type":"object","additionalProperties":false,"required":["origin_ref","name","unit_price"],"properties":{"origin_ref":{"type":"string","maxLength":200},
                "sku":{"type":"string","maxLength":60},"name":{"type":"string","maxLength":200},"description":{"type":"string","maxLength":2000},"unit":{"type":"string","maxLength":20},
                "unit_price":{"type":"string","description":"Decimal text, e.g. 19.9900"},"price_includes_tax":{"type":"boolean","default":false},"tax_rate":{"type":"string","description":"Percent, e.g. 19"}}}}}}
                """) { ctx, a in
            try a.only(["format", "version", "dry_run", "default_tax_rate", "customers", "items"])
            return try mcpResult(try await InvoiceTakeover.run(try a.decoded(TakeoverBody.self), tenant: ctx.tenant, actor: ctx.user, requestID: ctx.requestID, on: ctx.db))
        },
        MCPTool(name: "invoice_get_sender", title: "Get the sender data", description: "The own company as printed on offers and invoices: name, address, tax numbers, contact and bank details. configured is false while nothing is saved.",
                scope: readSender, permission: "invoice.master.read", readOnly: true, inputSchema: #"{"type":"object","additionalProperties":false,"properties":{}}"#) { ctx, a in
            try a.only([])
            return Data(try await InvoiceSettings.load(tenant: ctx.tenant, on: try sql(ctx.db)).utf8)
        },
        MCPTool(name: "invoice_update_sender", title: "Change the sender data",
                description: "Changes only the given fields; an empty text clears a field. The first save needs sender_name. Applies to documents finalized from now on. "
                    + "require_einvoice switches the e-invoice requirement on or off: while it is on, no invoice or credit note without a complete e-invoice can be finalized.",
                scope: writeSender, permission: "invoice.master.manage", readOnly: false, inputSchema: """
                {"type":"object","additionalProperties":false,"properties":{"sender_name":{"type":"string","maxLength":200,"description":"Company name."},"sender_addition":{"type":"string","maxLength":200,"description":"Second line under the name, e.g. the trade."},"street":{"type":"string","maxLength":200},
                "postal_code":{"type":"string","maxLength":20},"city":{"type":"string","maxLength":100},"country":{"type":"string","description":"ISO 3166-1 alpha-2, e.g. DE."},
                "tax_number":{"type":"string","maxLength":40},"vat_id":{"type":"string","maxLength":20},"email":{"type":"string"},"phone":{"type":"string","maxLength":50},"mobile":{"type":"string","maxLength":50},"fax":{"type":"string","maxLength":50},
                "website":{"type":"string","maxLength":200},"bank_name":{"type":"string","maxLength":100},"iban":{"type":"string"},"bic":{"type":"string"},
                "currency":{"type":"string","description":"ISO 4217, e.g. EUR."},"abbreviation":{"type":"string","description":"1 to 10 letters or digits for document numbers."},
                "payment_term_days":{"type":"integer","minimum":0,"maximum":365,"description":"Payment term for new invoices in days, 0: due at once."},
                "header_text":{"type":"string","maxLength":2000,"description":"Text above the lines a new invoice starts with."},"footer_text":{"type":"string","maxLength":2000,"description":"Text below the totals a new invoice starts with."},
                "require_einvoice":{"type":"boolean","description":"Only finalize invoices and credit notes that produce an e-invoice."}}}
                """) { ctx, a in
            try a.only(Set(senderFields).union(["require_einvoice", "payment_term_days", "header_text", "footer_text"]))
            var body: [String: InvoiceJSON] = [:]
            for key in senderFields { if let v = try a.string(key, max: 400, min: 0) { body[key] = v.isEmpty ? .null : .string(v) } }
            for key in ["header_text", "footer_text"] { if let v = try a.string(key, max: 2000, min: 0) { body[key] = v.isEmpty ? .null : .string(v) } }
            if let days = try a.int("payment_term_days", in: 0...365) { body["payment_term_days"] = .int(days) }
            if let duty = try a.bool("require_einvoice") { body["require_einvoice"] = .bool(duty) }
            return Data(try await InvoiceSettings.write(body, partial: true, tenant: ctx.tenant, actor: ctx.user, requestID: ctx.requestID, on: ctx.db).utf8)
        }
    ]
}

extension InvoiceModule {
    public var tokenScopes: [String] { InvoiceMCP.scopes + InvoiceLayoutMCP.scopes }
    public var mcpTools: [MCPTool] { InvoiceMCP.tools + InvoiceMCP.itemTools + InvoiceMCP.documentTools { s in try objectStore.get().makeStore(db: s) } + InvoiceLayoutMCP.tools(layoutService) }
}
