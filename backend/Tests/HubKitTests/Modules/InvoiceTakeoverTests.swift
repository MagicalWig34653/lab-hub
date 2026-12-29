import XCTVapor
import SQLKit
@testable import HubCore
@testable import HubKit
@testable import HubModuleInvoice

/// Card 2197CF55: customers and articles come over from another program, again and again without duplicates. All data is synthetic.
final class InvoiceTakeoverTests: InvoiceTestBase, @unchecked Sendable {
    static var customers: [[String: Any]] { [
        ["origin_ref": "old:c1", "name": "Birkenhof GmbH", "note": "Kundennummer 1001",
         "addresses": [["label": "Rechnung", "street": "Am Hang 3", "postal_code": "12345", "city": "Musterstadt", "country": "DE"]],
         "emails": [["email": "buero@birkenhof.example", "label": "Erika Beispiel"]], "bank_accounts": [["iban": "DE89370400440532013000"]]],
        ["origin_ref": "old:c2", "kind": "person", "name": "Max Beispiel", "first_name": "Max", "last_name": "Beispiel"],
        ["origin_ref": "old:c3", "name": "Holz & Co", "is_customer": false, "is_supplier": true]] }
    static var articles: [[String: Any]] { [
        ["origin_ref": "old:i1", "sku": "B-1", "name": "Brett", "unit": "m", "unit_price": "12.5", "tax_rate": "7"],
        ["origin_ref": "old:i2", "name": "Beratung", "unit": "Std.", "unit_price": "80"]] }

    func takeOver(_ w: World, _ body: [String: Any], real: Bool = true, via app: Application? = nil) async throws -> Resp {
        var body = body
        body["format"] = body["format"] ?? "lab-hub-master-data"; body["version"] = 1
        if real { body["dry_run"] = false }
        return try await call(app ?? app1, .POST, "api/v1/tenants/\(w.tenantA)/invoice/takeover", json: body, token: w.alice.token)
    }
    /// created, linked, present, rejected
    func counts(_ r: Resp, _ kind: String) -> [Int] {
        let c = r.json[kind] as? [String: Any] ?? [:]
        return ["created", "linked", "present", "rejected"].map { c[$0] as? Int ?? -1 }
    }
    func notes(_ r: Resp) -> [String] {
        (r.json["notes"] as? [[String: Any]] ?? []).map { "\($0["kind"] as? String ?? "") \($0["name"] as? String ?? "") \($0["code"] as? String ?? "") \($0["field"] as? String ?? "-")" }
    }

    func testPreviewThenTakeoverThenAgainWithoutDuplicates() async throws {
        let w = try await world()
        let all: [String: Any] = ["customers": Self.customers, "items": Self.articles, "default_tax_rate": "19"]
        // The preview is the default and writes nothing at all.
        let preview = try await takeOver(w, all, real: false)
        XCTAssertEqual(preview.status, .ok, "\(preview.json)")
        XCTAssertEqual(preview.json["dry_run"] as? Bool, true)
        XCTAssertEqual(counts(preview, "customers"), [3, 0, 0, 0]); XCTAssertEqual(counts(preview, "items"), [2, 0, 0, 0])
        for table in ["contacts", "invoice_items", "invoice_takeover_origins"] { try await aEq(try await count(table), 0, table) }

        let first = try await takeOver(w, all)
        XCTAssertEqual(counts(first, "customers"), [3, 0, 0, 0]); XCTAssertEqual(counts(first, "items"), [2, 0, 0, 0])
        let page = try await call(app2, .GET, "api/v1/tenants/\(w.tenantA)/contacts?role=customer&sort=name", token: w.alice.token)
        let listed = page.json["items"] as? [[String: Any]] ?? []
        XCTAssertEqual(listed.compactMap { $0["display_name"] as? String }, ["Birkenhof GmbH", "Max Beispiel"], "the supplier is no customer")
        let detail = try await call(app1, .GET, "api/v1/tenants/\(w.tenantA)/contacts/\(listed.first?["id"] as? String ?? "")", token: w.alice.token)
        XCTAssertEqual((detail.json["addresses"] as? [[String: Any]])?.first?["street"] as? String, "Am Hang 3")
        XCTAssertEqual((detail.json["emails"] as? [[String: Any]])?.first?["email"] as? String, "buero@birkenhof.example")
        XCTAssertEqual((detail.json["bank_accounts"] as? [[String: Any]])?.count, 1)
        let stock = try await call(app1, .GET, "api/v1/tenants/\(w.tenantA)/invoice/items", token: w.alice.token)
        let rates = (stock.json["items"] as? [[String: Any]] ?? []).map { "\($0["name"] as? String ?? "") \($0["unit_price"] as? String ?? "") \($0["tax_rate"] as? String ?? "")" }
        XCTAssertEqual(rates, ["Beratung 80.0000 19.0000", "Brett 12.5000 7.0000"])

        // Changed here, changed there, one more customer: only the new one arrives, the work done here stays.
        let id = listed.first?["id"] as? String ?? ""
        try await aEq(try await call(app1, .PATCH, "api/v1/tenants/\(w.tenantA)/contacts/\(id)", json: ["display_name": "Birkenhof AG"], token: w.alice.token).status, .ok)
        try await aEq(try await call(app1, .DELETE, "api/v1/tenants/\(w.tenantA)/contacts/\(listed.last?["id"] as? String ?? "")", token: w.alice.token).status, .noContent)
        var later = Self.customers
        later[2]["name"] = "Holz & Co KG"
        later.append(["origin_ref": "old:c4", "name": "Neu GmbH"])
        let second = try await takeOver(w, ["customers": later, "items": Self.articles, "default_tax_rate": "19"], via: app2)
        XCTAssertEqual(counts(second, "customers"), [1, 0, 3, 0], "\(second.json)"); XCTAssertEqual(counts(second, "items"), [0, 0, 2, 0])
        try await aEq(try await count("contacts"), 4)
        try await aEq(try await count("contacts", where: "deleted_at IS NOT NULL"), 1)
        try await aEq(try await count("contacts", where: "display_name = 'Birkenhof AG'"), 1)
        try await aEq(try await count("invoice_items"), 2)
    }

    /// Two people (or a double click) at the same time, on two instances.
    func testParallelRunsCreateEverythingOnce() async throws {
        let w = try await world()
        let body = Self.customers
        async let a = takeOver(w, ["customers": body])
        async let b = takeOver(w, ["customers": body], via: app2)
        let results = [counts(try await a, "customers"), counts(try await b, "customers")].sorted { $0[0] > $1[0] }
        XCTAssertEqual(results, [[3, 0, 0, 0], [0, 0, 3, 0]])
        try await aEq(try await count("contacts"), 3)
    }

    /// A contact that is there already (from documents, or typed in) is used further instead of a second one.
    func testExistingEntriesAreUsedFurther() async throws {
        let w = try await world()
        let path = "api/v1/tenants/\(w.tenantA)/"
        let known = try await call(app1, .POST, path + "contacts", json: ["kind": "organization", "display_name": "birkenhof gmbh", "is_correspondent": true, "note": "von Hand"], token: w.alice.token)
        // The same name in another town is another customer.
        let other = try await call(app1, .POST, path + "contacts", json: ["kind": "organization", "display_name": "Holz & Co", "addresses": [["postal_code": "99999", "city": "Anderswo"]]], token: w.alice.token)
        XCTAssertEqual([known.status, other.status], [.created, .created])
        for (sku, name) in [("b-1", "Brett"), ("T-9", "Tisch")] {
            try await aEq(try await call(app1, .POST, path + "invoice/items", json: ["sku": sku, "name": name, "unit_price": "1", "tax_rate": "19"], token: w.alice.token).status, .created)
        }
        var customers = Self.customers
        customers[0]["vat_id"] = "DE123456789"
        customers[2]["addresses"] = [["postal_code": "12345", "city": "Musterstadt"]]
        let r = try await takeOver(w, ["customers": customers, "items": [Self.articles[0], ["origin_ref": "old:i3", "sku": "T-9", "name": "Stuhl", "unit_price": "5", "tax_rate": "19"]]])
        XCTAssertEqual(counts(r, "customers"), [2, 1, 0, 0], "\(r.json)"); XCTAssertEqual(counts(r, "items"), [1, 1, 0, 0])
        XCTAssertEqual(notes(r), ["customer Birkenhof GmbH linked -", "item Brett linked -", "item Stuhl number_taken -"])
        let merged = try await call(app1, .GET, path + "contacts/\(known.json["id"] as? String ?? "")", token: w.alice.token)
        XCTAssertEqual(merged.json["is_customer"] as? Bool, true); XCTAssertEqual(merged.json["is_correspondent"] as? Bool, true)
        XCTAssertEqual(merged.json["note"] as? String, "von Hand", "what is there stays")
        XCTAssertEqual(merged.json["vat_id"] as? String, "DE123456789", "what was missing is added")
        XCTAssertEqual((merged.json["addresses"] as? [[String: Any]])?.first?["city"] as? String, "Musterstadt", "what was missing is added")
        try await aEq(try await count("contacts", where: "display_name = 'Holz & Co'"), 2)
        try await aEq(try await count("invoice_items", where: "name = 'Stuhl' AND sku IS NULL"), 1)
        let again = try await takeOver(w, ["customers": customers])
        XCTAssertEqual(counts(again, "customers"), [0, 0, 3, 0])
    }

    /// One bad entry is named and left out; the others arrive. A file that is not one is refused as a whole.
    func testBadEntriesAreNamedAndLeftOut() async throws {
        let w = try await world()
        let r = try await takeOver(w, ["customers": [["origin_ref": "old:c1", "name": "Gut GmbH"], ["origin_ref": "old:c2", "name": " "],
                                                     ["origin_ref": "old:c3", "name": "Bank GmbH", "bank_accounts": [["iban": "DE00"]]]],
                                       "items": [["origin_ref": "old:i1", "name": "Teuer", "unit_price": "1,50", "tax_rate": "19"], Self.articles[1]]])
        XCTAssertEqual(r.status, .ok, "\(r.json)")
        XCTAssertEqual(counts(r, "customers"), [1, 0, 0, 2]); XCTAssertEqual(counts(r, "items"), [0, 0, 0, 2])
        XCTAssertEqual(notes(r), ["customer   rejected display_name", "customer Bank GmbH rejected bank_accounts[0].iban", "item Teuer rejected unit_price", "item Beratung tax_rate_missing -"])
        for (body, name) in [(["format": "anders", "customers": Self.customers], "format"), ([:], "empty"),
                             (["customers": [["name": "Ohne Herkunft"]]], "no origin"), (["customers": [Self.customers[0], Self.customers[0]]], "origin twice"),
                             (["customers": Self.customers, "default_tax_rate": "viel"], "tax rate")] as [([String: Any], String)] {
            try await aEq(try await takeOver(w, body).status, .unprocessableEntity, name)
        }
        try await aEq(try await count("contacts"), 1)
    }

    /// The same file in two companies: each gets its own entries, and only people who may manage master data can do it.
    func testCompaniesAndRolesAreKeptApart() async throws {
        let w = try await world()
        let created = try await call(app1, .POST, "api/v1/tenants", json: ["name": "Zweite Firma"], token: w.alice.token)
        let b = World(alice: w.alice, tenantA: created.json["id"] as? String ?? "")
        try await setModule(b.tenantA, true, by: w.alice)
        for company in [w, b] {
            let r = try await takeOver(company, ["customers": Self.customers, "items": Self.articles, "default_tax_rate": "19"])
            XCTAssertEqual(counts(r, "customers"), [3, 0, 0, 0]); XCTAssertEqual(counts(r, "items"), [2, 0, 0, 0])
            try await aEq(try await count("contacts", where: "tenant_id = '\(company.tenantA)'"), 3)
        }
        for role in ["member", "tax_advisor"] {
            let person = try await addUser(role, handle: "t_" + role, tenant: w.tenantA, by: w.alice)
            try await aEq(try await takeOver(World(alice: person, tenantA: w.tenantA), ["customers": Self.customers]).status, .forbidden, role)
        }
        let stranger = try await addUser("owner", handle: "stranger", tenant: b.tenantA, by: w.alice)
        try await aEq(try await takeOver(World(alice: stranger, tenantA: w.tenantA), ["customers": Self.customers]).status, .notFound)
    }

    func testTakeoverOverMCPStartsWithAPreview() async throws {
        let w = try await world()
        let made = try await call(app1, .POST, "api/v1/auth/api-tokens", json: ["name": "MCP Test", "scopes": ["invoice.customers.write"], "tenant_id": w.tenantA], token: w.alice.token)
        let token = made.json["token"] as? String ?? ""
        func tool(_ extra: [String: Any]) async throws -> [String: Any] {
            let arguments = ["format": "lab-hub-master-data", "version": 1, "customers": Self.customers].merging(extra) { $1 }
            let r = try await call(app1, .POST, "mcp", json: ["jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": ["name": "invoice_take_over_master_data", "arguments": arguments]], token: token)
            return (r.json["result"] as? [String: Any])?["structuredContent"] as? [String: Any] ?? [:]
        }
        let preview = try await tool([:])
        XCTAssertEqual((preview["customers"] as? [String: Any])?["created"] as? Int, 3, "\(preview)")
        try await aEq(try await count("contacts"), 0)
        let real = try await tool(["dry_run": false])
        XCTAssertEqual((real["customers"] as? [String: Any])?["created"] as? Int, 3, "\(real)")
        try await aEq(try await count("contacts"), 3)
        let refused = try await tool(["tenant_id": w.tenantA])
        XCTAssertEqual((refused["error"] as? [String: Any])?["code"] as? String, "invalid_arguments")
    }
}
