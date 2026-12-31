import XCTVapor
import SQLKit
@testable import HubCore
@testable import HubKit
@testable import HubModuleInvoice

/// Card 3FC0EF22: the article page, its tools for agents and what a takeover does with deleted articles. All data is synthetic.
final class InvoiceItemTests: InvoiceTestBase, @unchecked Sendable {
    static let scopes = ["invoice.items.read", "invoice.items.write"]
    static let tools = ["invoice_create_item", "invoice_delete_item", "invoice_get_item", "invoice_list_items", "invoice_update_item"]

    func path(_ tenant: String, _ rest: String = "") -> String { base(tenant) + "/items" + rest }

    func token(_ s: TestSession, _ tenant: String, _ scopes: [String] = InvoiceItemTests.scopes) async throws -> String {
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

    func names(_ value: [String: Any]) -> [String] { (value["items"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String } }

    func testCreateChangeAndDeleteThroughTools() async throws {
        let w = try await world()
        let t = try await token(w.alice, w.tenantA)
        let created = try await tool(t, "invoice_create_item", ["sku": "B-1", "name": "Brett", "unit": "m", "unit_price": "12.5", "tax_rate": "19"])
        XCTAssertNil(created.code, "\(created.value)")
        let id = created.value["id"] as? String ?? ""
        XCTAssertEqual(created.value["unit_price"] as? String, "12.5000")
        _ = try await tool(t, "invoice_create_item", ["name": "Zange", "unit_price": "3", "tax_rate": "7"])
        try await aEq(names(try await tool(t, "invoice_list_items").value), ["Brett", "Zange"])
        try await aEq(names(try await tool(t, "invoice_list_items", ["query": "b-1"]).value), ["Brett"])
        // The same article is there for the page.
        let page = try await call(app2, .GET, path(w.tenantA, "/\(id)"), token: w.alice.token)
        XCTAssertEqual(page.json["name"] as? String, "Brett")

        let changed = try await tool(t, "invoice_update_item", ["item_id": id, "unit_price": "14", "unit": ""])
        XCTAssertNil(changed.code, "\(changed.value)")
        XCTAssertEqual(changed.value["unit_price"] as? String, "14.0000")
        XCTAssertNil(changed.value["unit"] as? String, "an empty text clears a field")
        XCTAssertEqual(changed.value["name"] as? String, "Brett", "what is not named stays")
        try await aEq(try await tool(t, "invoice_get_item", ["item_id": id]).value["sku"] as? String, "B-1")

        for (arguments, name) in [(["name": "Ohne Preis", "tax_rate": "19"], "price missing"), (["name": "X", "unit_price": "1,5", "tax_rate": "19"], "comma"),
                                  (["name": "X", "unit_price": "1", "tax_rate": "19", "tenant_id": w.tenantA], "unknown field")] {
            try await aEq(try await tool(t, "invoice_create_item", arguments).code, "invalid_arguments", name)
        }
        try await aEq(try await tool(t, "invoice_create_item", ["sku": "b-1", "name": "Doppelt", "unit_price": "1", "tax_rate": "19"]).code, "conflict")

        let gone = try await tool(t, "invoice_delete_item", ["item_id": id])
        XCTAssertNil(gone.code, "\(gone.value)")
        try await aEq(try await tool(t, "invoice_get_item", ["item_id": id]).code, "not_found")
        try await aEq(names(try await tool(t, "invoice_list_items").value), ["Zange"])
        try await aEq(try await count("audit_log", where: "action IN ('invoice.item.created', 'invoice.item.updated', 'invoice.item.deleted')"), 4)
    }

    /// Reading needs `invoice.master.read`, writing `invoice.master.manage`; the scope of the token limits further.
    func testToolsFollowRoleAndScope() async throws {
        let w = try await world()
        let read = ["invoice_get_item", "invoice_list_items"]
        let expected: [Role: [String]] = [.owner: Self.tools, .accountant: Self.tools, .member: read, .taxAdvisor: read, .customerViewer: []]
        for role in Role.allCases {
            let session = role == .owner ? w.alice : try await addUser(role.rawValue, handle: "i_" + role.rawValue, tenant: w.tenantA, by: w.alice)
            let t = try await token(session, w.tenantA)
            let listed = (try await rpc(t, "tools/list")["tools"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }.sorted()
            XCTAssertEqual(listed, expected[role]!, role.rawValue)
            if !expected[role]!.contains("invoice_create_item") {
                try await aEq(try await tool(t, "invoice_create_item", ["name": "X", "unit_price": "1", "tax_rate": "19"]).code, "forbidden", role.rawValue)
                try await aEq(try await call(app1, .POST, path(w.tenantA), json: ["name": "X", "unit_price": "1", "tax_rate": "19"], token: session.token).status, .forbidden, role.rawValue)
            }
        }
        try await aEq(try await count("invoice_items"), 0)
        let readOnly = try await token(w.alice, w.tenantA, ["invoice.items.read"])
        try await aEq(try await tool(readOnly, "invoice_create_item", ["name": "X", "unit_price": "1", "tax_rate": "19"]).code, "insufficient_scope")
    }

    func testAnotherCompanyDoesNotSeeTheArticles() async throws {
        let w = try await world()
        let tenantB = (try await call(app1, .POST, "api/v1/tenants", json: ["name": "Zweite Firma"], token: w.alice.token)).json["id"] as! String
        let carol = try await addUser("owner", handle: "carol", tenant: tenantB, by: w.alice)
        try await setModule(tenantB, true, by: carol)
        let made = try await call(app1, .POST, path(w.tenantA), json: ["name": "Nur A", "unit_price": "1", "tax_rate": "19"], token: w.alice.token)
        let id = made.json["id"] as? String ?? ""

        try await aEq(items(try await call(app2, .GET, path(tenantB), token: carol.token)).count, 0)
        for method in [HTTPMethod.GET, .PATCH, .DELETE] {
            try await aEq(try await call(app1, method, path(tenantB, "/\(id)"), json: method == .PATCH ? ["name": "Hack"] : nil, token: carol.token).status, .notFound, "\(method)")
        }
        try await aEq(try await call(app1, .GET, path(w.tenantA), token: carol.token).status, .notFound)
        let t = try await token(carol, tenantB)
        try await aEq(names(try await tool(t, "invoice_list_items").value), [])
        for name in ["invoice_get_item", "invoice_update_item", "invoice_delete_item"] {
            try await aEq(try await tool(t, name, ["item_id": id]).code, "not_found", name)
        }
        try await aEq(try await count("invoice_items", where: "name = 'Nur A'"), 1)
    }

    /// Taken-over articles are in the list; what was deleted here does not come back with the next run (as with customers).
    func testDeletedArticlesStayDeletedAfterAnotherTakeover() async throws {
        let w = try await world()
        let body: [String: Any] = ["format": "lab-hub-master-data", "version": 1, "dry_run": false, "items": [
            ["origin_ref": "old:i1", "name": "Brett", "unit_price": "12.5", "tax_rate": "7"],
            ["origin_ref": "old:i2", "name": "Zange", "unit_price": "3", "tax_rate": "19"]]]
        let takeover = base(w.tenantA) + "/takeover"
        try await aEq(try await call(app1, .POST, takeover, json: body, token: w.alice.token).status, .ok)
        let listed = items(try await call(app2, .GET, path(w.tenantA), token: w.alice.token))
        XCTAssertEqual(listed.compactMap { $0["name"] as? String }, ["Brett", "Zange"])
        try await aEq(try await call(app1, .DELETE, path(w.tenantA, "/\(listed[0]["id"] as? String ?? "")"), token: w.alice.token).status, .noContent)

        let again = try await call(app2, .POST, takeover, json: body, token: w.alice.token)
        let counts = again.json["items"] as? [String: Any]
        XCTAssertEqual([counts?["created"] as? Int, counts?["present"] as? Int], [0, 2], "\(again.json)")
        try await aEq(items(try await call(app1, .GET, path(w.tenantA), token: w.alice.token)).compactMap { $0["name"] as? String }, ["Zange"])
    }

    /// The page inserts an article into a document with the price the document counts in; the database does the arithmetic.
    func testNetAndGrossPriceOfAnArticle() async throws {
        let w = try await world()
        for (name, price, gross) in [("Brutto", "119", true), ("Netto", "100", false)] {
            try await aEq(try await call(app1, .POST, path(w.tenantA), json: ["name": name, "unit_price": price, "price_includes_tax": gross, "tax_rate": "19"], token: w.alice.token).status, .created)
        }
        let listed = items(try await call(app1, .GET, path(w.tenantA), token: w.alice.token))
        XCTAssertEqual(listed.map { [$0["net_unit_price"] as? String, $0["gross_unit_price"] as? String] }, [["100.0000", "119.0000"], ["100.0000", "119.0000"]])
    }
}
