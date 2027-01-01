import XCTVapor
import Fluent
import SQLKit
@testable import HubCore
@testable import HubKit
@testable import HubModuleInvoice

// Card 0CED3CEF: customers and sender data through MCP, with the same rights as the pages. All data is synthetic.
final class InvoiceMCPTests: InvoiceTestBase {
    static let read = ["invoice_get_balance", "invoice_get_customer", "invoice_get_document", "invoice_get_sender", "invoice_get_xrechnung", "invoice_list_customers", "invoice_list_documents",
                       "invoice_list_open_invoices"]
    static let write = ["invoice_create_document", "invoice_update_document", "invoice_convert_document", "invoice_delete_draft"]
    static let accounting = ["invoice_finalize_document", "invoice_record_payment", "invoice_take_back_payment"]
    static let items = ["invoice_get_item", "invoice_list_items"], itemWrites = ["invoice_create_item", "invoice_update_item", "invoice_delete_item"]
    static let allScopes = ["invoice.items.read", "invoice.items.write", "invoice.customers.read", "invoice.customers.write", "invoice.sender.read", "invoice.sender.write", "invoice.documents.read", "invoice.documents.write",
                            "invoice.documents.finalize", "invoice.payments.read", "invoice.payments.write"]

    func token(_ s: TestSession, _ tenant: String, _ scopes: [String] = allScopes) async throws -> String {
        let r = try await call(app1, .POST, "api/v1/auth/api-tokens", json: ["name": "MCP Test", "scopes": scopes, "tenant_id": tenant], token: s.token)
        XCTAssertEqual(r.status, .created, "\(r.json)")
        return r.json["token"] as? String ?? ""
    }

    func rpc(_ token: String, _ method: String, _ params: [String: Any] = [:]) async throws -> [String: Any] {
        let r = try await call(app1, .POST, "mcp", json: ["jsonrpc": "2.0", "id": 1, "method": method, "params": params], token: token)
        XCTAssertEqual(r.status, .ok, "\(r.json)")
        return r.json["result"] as? [String: Any] ?? [:]
    }

    func tool(_ token: String, _ name: String, _ arguments: [String: Any] = [:]) async throws -> (code: String?, value: [String: Any]) {
        let result = try await rpc(token, "tools/call", ["name": name, "arguments": arguments])
        let value = result["structuredContent"] as? [String: Any] ?? [:]
        return (result["isError"] as? Bool == false ? nil : (value["error"] as? [String: Any])?["code"] as? String ?? "?", value)
    }

    func names(_ token: String) async throws -> [String] {
        (try await rpc(token, "tools/list")["tools"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }.sorted()
    }

    func contacts(_ tenant: String) -> String { "api/v1/tenants/\(tenant)/contacts" }

    func testAK32A6A6AE_DocumentToolsReportMoreAtRequestedLimit() async throws {
        let w = try await world()
        let type = try await call(app1, .POST, base(w.tenantA) + "/document-types",
                                  json: ["code": "invoice", "name": "Invoice", "kind": "invoice"], token: w.alice.token)
        XCTAssertEqual(type.status, .created)
        let documentType = try XCTUnwrap(type.json["id"] as? String)
        let tenant = try XCTUnwrap(UUID(uuidString: w.tenantA))
        try await db.raw("""
            INSERT INTO invoice_documents (tenant_id, document_type_id, kind, issue_date, currency)
            SELECT \(bind: tenant), \(bind: documentType)::uuid, 'invoice', CURRENT_DATE, 'EUR'
            FROM generate_series(1, 2)
            """).run()

        let access = try await token(w.alice, w.tenantA)
        let truncated = try await tool(access, "invoice_list_documents", ["limit": 1])
        XCTAssertNil(truncated.code)
        XCTAssertEqual((truncated.value["items"] as? [[String: Any]])?.count, 1)
        XCTAssertEqual(truncated.value["has_more"] as? Bool, true)
        let complete = try await tool(access, "invoice_list_documents", ["limit": 2])
        XCTAssertNil(complete.code)
        XCTAssertEqual((complete.value["items"] as? [[String: Any]])?.count, 2)
        XCTAssertEqual(complete.value["has_more"] as? Bool, false)

        let unpaid = try await tool(access, "invoice_list_open_invoices", ["limit": 1])
        XCTAssertNil(unpaid.code)
        XCTAssertEqual((unpaid.value["items"] as? [[String: Any]])?.count, 0)
        XCTAssertEqual(unpaid.value["has_more"] as? Bool, false)
    }

    /// Every role sees and may call exactly what it may do on the pages.
    func testToolsFollowRoleAndScope() async throws {
        let w = try await world()
        var expected: [Role: [String]] = [:]
        let ownerOnly = ["invoice_create_customer", "invoice_delete_customer", "invoice_take_over_master_data", "invoice_update_customer", "invoice_update_sender"]
        let everything: [[String]] = [Self.read, Self.write, Self.accounting, Self.items, Self.itemWrites, ownerOnly]
        expected[.owner] = everything.flatMap { $0 }
        expected[.accountant] = expected[.owner]
        let member: [[String]] = [Self.read, Self.write, Self.items, ["invoice_create_customer", "invoice_update_customer"]]
        expected[.member] = member.flatMap { $0 }
        let advisor: [[String]] = [Self.read, Self.items]
        expected[.taxAdvisor] = advisor.flatMap { $0 }
        expected[.customerViewer] = []
        for role in Role.allCases {
            let session = role == .owner ? w.alice : try await addUser(role.rawValue, handle: "m_" + role.rawValue, tenant: w.tenantA, by: w.alice)
            let t = try await token(session, w.tenantA)
            try await aEq(try await names(t), expected[role]!.sorted(), role.rawValue)
            for (name, arguments) in [("invoice_create_customer", ["kind": "organization", "name": "Muster \(role.rawValue)"]), ("invoice_update_sender", ["sender_name": "Absender \(role.rawValue)"]),
                                      ("invoice_delete_customer", ["customer_id": UUID().uuidString]), ("invoice_delete_draft", ["document_id": UUID().uuidString]), ("invoice_finalize_document", ["document_id": UUID().uuidString]),
                                      ("invoice_record_payment", ["document_id": UUID().uuidString, "amount": "1.00", "paid_on": "2026-12-01"])] where !expected[role]!.contains(name) {
                try await aEq(try await tool(t, name, arguments).code, "forbidden", "\(role.rawValue) \(name)")
            }
        }
        try await aEq(try await count("contacts"), 0)
        try await aEq(try await count("invoice_settings"), 0)
        // The scope limits further, also for the owner.
        let readOnly = try await token(w.alice, w.tenantA, ["invoice.customers.read"])
        try await aEq(try await names(readOnly), ["invoice_get_customer", "invoice_list_customers"])
        try await aEq(try await tool(readOnly, "invoice_create_customer", ["kind": "organization", "name": "X"]).code, "insufficient_scope")
        // Deleting is announced as destructive, reading is not.
        let tools = try await rpc(try await token(w.alice, w.tenantA), "tools/list")["tools"] as? [[String: Any]] ?? []
        let destructive = tools.filter { ($0["annotations"] as? [String: Any])?["destructiveHint"] as? Bool == true }.compactMap { $0["name"] as? String }
        XCTAssertEqual(destructive, ["invoice_delete_customer", "invoice_delete_item", "invoice_delete_draft", "invoice_finalize_document"])
    }

    func testCustomerFlow() async throws {
        let w = try await world()
        let t = try await token(w.alice, w.tenantA)
        let created = try await tool(t, "invoice_create_customer", ["kind": "person", "first_name": "Erika", "last_name": "Beispiel", "street": "Beispielweg 1", "postal_code": "12345", "city": "Musterstadt",
                                                                     "country": "DE", "email": "erika@example.org", "vat_id": "DE123456789", "note": "ruft morgens an"])
        XCTAssertNil(created.code, "\(created.value)")
        let id = created.value["id"] as? String ?? ""
        XCTAssertEqual(created.value["name"] as? String, "Erika Beispiel")
        XCTAssertEqual(created.value["is_customer"] as? Bool, true)
        // The same customer is there for the page.
        let page = try await call(app2, .GET, contacts(w.tenantA) + "/\(id)", token: w.alice.token)
        XCTAssertEqual(page.json["display_name"] as? String, "Erika Beispiel")
        XCTAssertEqual((page.json["addresses"] as? [[String: Any]])?.first?["street"] as? String, "Beispielweg 1")
        let listed = try await tool(t, "invoice_list_customers", ["query": "beispiel"])
        let row = (listed.value["items"] as? [[String: Any]])?.first
        XCTAssertEqual(row?["id"] as? String, id)
        XCTAssertEqual(row?["city"] as? String, "Musterstadt")
        XCTAssertEqual(row?["email"] as? String, "erika@example.org")

        // Another customer with the same VAT id: a hint, nothing is merged.
        let twin = try await tool(t, "invoice_create_customer", ["kind": "organization", "name": "Beispiel AG", "vat_id": "DE123456789"])
        XCTAssertEqual((twin.value["possible_duplicates"] as? [[String: Any]])?.first?["id"] as? String, id)

        for (arguments, name) in [(["kind": "organization"], "name missing"), (["kind": "person", "name": "Erika"], "person without names"), (["kind": "organization", "name": "X", "email": "kaputt"], "email"),
                                  (["kind": "organization", "name": "X", "tenant_id": w.tenantA], "unknown field")] {
            try await aEq(try await tool(t, "invoice_create_customer", arguments).code, "invalid_arguments", name)
        }
        try await aEq(try await tool(t, "invoice_get_customer", ["customer_id": UUID().uuidString]).code, "not_found")

        // Delete
        let gone = try await tool(t, "invoice_delete_customer", ["customer_id": id])
        XCTAssertNil(gone.code, "\(gone.value)")
        XCTAssertEqual(gone.value["result"] as? String, "deleted")
        try await aEq(try await call(app1, .GET, contacts(w.tenantA) + "/\(id)", token: w.alice.token).status, .notFound)
        // Card 4251CA76: nothing of the customer is found any more, neither by asking for it nor in a list.
        try await aEq(try await tool(t, "invoice_get_customer", ["customer_id": id]).code, "not_found")
        for others in [false, true] {
            try await aEq((try await tool(t, "invoice_list_customers", ["other_contacts": others]).value["items"] as? [[String: Any]])?.contains { $0["id"] as? String == id }, false)
        }
        try await aEq(try await scalar("SELECT display_name AS v FROM contacts WHERE id = '\(id)'", as: String.self), "Gelöschter Kontakt")
    }

    /// A contact from other sources becomes a customer without a second entry; further addresses, bank data and roles stay.
    func testUpdateAdoptsContactAndKeepsTheRest() async throws {
        let w = try await world()
        let t = try await token(w.alice, w.tenantA)
        let made = try await call(app1, .POST, contacts(w.tenantA), json: ["kind": "organization", "display_name": "Muster GmbH", "is_supplier": true,
            "addresses": [["label": "Sitz", "street": "Alt 1", "city": "Altstadt"], ["label": "Lager", "city": "Lagerort"]],
            "emails": [["email": "alt@example.org", "label": "Zentrale"], ["email": "zwei@example.org"]],
            "bank_accounts": [["iban": "DE89370400440532013000"]]], token: w.alice.token)
        let id = made.json["id"] as? String ?? ""
        try await aEq((try await tool(t, "invoice_list_customers").value["items"] as? [[String: Any]])?.count, 0)
        let others = try await tool(t, "invoice_list_customers", ["other_contacts": true])
        XCTAssertEqual((others.value["items"] as? [[String: Any]])?.first?["id"] as? String, id)

        let updated = try await tool(t, "invoice_update_customer", ["customer_id": id, "street": "Neu 2", "email": "neu@example.org"])
        XCTAssertNil(updated.code, "\(updated.value)")
        XCTAssertEqual(updated.value["is_customer"] as? Bool, true)
        XCTAssertEqual(updated.value["city"] as? String, "Altstadt")
        let page = try await call(app1, .GET, contacts(w.tenantA) + "/\(id)", token: w.alice.token)
        let addresses = page.json["addresses"] as? [[String: Any]] ?? []
        XCTAssertEqual(addresses.map { $0["label"] as? String }, ["Sitz", "Lager"])
        XCTAssertEqual(addresses.first?["street"] as? String, "Neu 2")
        XCTAssertEqual((page.json["emails"] as? [[String: Any]])?.map { $0["email"] as? String }, ["neu@example.org", "zwei@example.org"])
        XCTAssertEqual((page.json["bank_accounts"] as? [[String: Any]])?.count, 1)
        XCTAssertEqual(page.json["is_supplier"] as? Bool, true)
        // An empty text clears a field.
        let cleared = try await tool(t, "invoice_update_customer", ["customer_id": id, "email": "", "street": ""])
        XCTAssertNil(cleared.code, "\(cleared.value)")
        XCTAssertEqual(cleared.value["email"] as? String, "zwei@example.org", "the next address moves up")
        XCTAssertNil(cleared.value["street"] as? String)

        // Also a supplier: only the customer mark goes, the contact stays.
        let gone = try await tool(t, "invoice_delete_customer", ["customer_id": id])
        XCTAssertEqual(gone.value["result"] as? String, "kept_as_contact")
        let kept = try await call(app1, .GET, contacts(w.tenantA) + "/\(id)", token: w.alice.token)
        XCTAssertEqual(kept.status, .ok)
        XCTAssertEqual(kept.json["is_customer"] as? Bool, false)
    }

    func testSenderFlow() async throws {
        let w = try await world()
        let t = try await token(w.alice, w.tenantA)
        try await aEq(try await tool(t, "invoice_get_sender").value["configured"] as? Bool, false)
        try await aEq(try await tool(t, "invoice_update_sender", ["city": "Musterstadt"]).code, "invalid_arguments", "company name is required first")
        let set = try await tool(t, "invoice_update_sender", ["sender_name": "Muster GmbH", "phone": "0123", "iban": "DE89 3704 0044 0532 0130 00"])
        XCTAssertNil(set.code, "\(set.value)")
        _ = try await call(app1, .PATCH, base(w.tenantA) + "/settings", json: ["payment_term_days": 30, "require_einvoice": true], token: w.alice.token)
        let changed = try await tool(t, "invoice_update_sender", ["phone": "", "vat_id": "DE123456789", "require_einvoice": false])
        XCTAssertNil(changed.code, "\(changed.value)")
        let page = try await call(app2, .GET, base(w.tenantA) + "/settings", token: w.alice.token)
        XCTAssertEqual(page.json["sender_name"] as? String, "Muster GmbH")
        XCTAssertNil(page.json["phone"] as? String)
        XCTAssertEqual(page.json["vat_id"] as? String, "DE123456789")
        XCTAssertEqual(page.json["iban"] as? String, "DE89370400440532013000")
        XCTAssertEqual(page.json["payment_term_days"] as? Int, 30)
        XCTAssertEqual(page.json["require_einvoice"] as? Bool, false)
        for arguments in [["iban": "DE89370400440532013001"], ["payment_term_days": 366], ["require_einvoice": "yes"]] as [[String: Any]] {
            try await aEq(try await tool(t, "invoice_update_sender", arguments).code, "invalid_arguments", "\(arguments)")
        }
        // Agents switch the e-invoice requirement both ways, like the sender page does.
        for on in [true, false] {
            let switched = try await tool(t, "invoice_update_sender", ["require_einvoice": on])
            XCTAssertNil(switched.code, "\(switched.value)")
            let settings = try await call(app2, .GET, base(w.tenantA) + "/settings", token: w.alice.token)
            XCTAssertEqual(settings.json["require_einvoice"] as? Bool, on)
        }
    }

    /// The tenant comes from the token only: another tenant's customer is unknown.
    func testTenantIsolation() async throws {
        let w = try await world()
        let tenantB = (try await call(app1, .POST, "api/v1/tenants", json: ["name": "Zweiter Mandant"], token: w.alice.token)).json["id"] as! String
        let carol = try await addUser("owner", handle: "carol", tenant: tenantB, by: w.alice)
        try await setModule(tenantB, true, by: carol)
        let foreign = (try await call(app1, .POST, contacts(w.tenantA), json: ["kind": "organization", "display_name": "Nur A", "is_customer": true], token: w.alice.token)).json["id"] as! String
        let t = try await token(carol, tenantB)
        try await aEq((try await tool(t, "invoice_list_customers").value["items"] as? [[String: Any]])?.count, 0)
        for (name, extra) in [("invoice_get_customer", [:]), ("invoice_update_customer", ["name": "Hack"]), ("invoice_delete_customer", [:])] as [(String, [String: Any])] {
            try await aEq(try await tool(t, name, extra.merging(["customer_id": foreign]) { a, _ in a }).code, "not_found", name)
        }
        try await aEq(try await scalar("SELECT display_name AS v FROM contacts WHERE id = '\(foreign)' AND deleted_at IS NULL", as: String.self), "Nur A")
    }
}
