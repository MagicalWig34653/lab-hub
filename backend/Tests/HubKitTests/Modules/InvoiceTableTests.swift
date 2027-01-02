import XCTVapor
import SQLKit
@testable import HubKit

/// Card 841EB776: sorting and filtering of documents, customers and articles over all entries on the server. Synthetic data only.
final class InvoiceTableTests: InvoicePaymentTestBase, @unchecked Sendable {

    private func ids(_ r: Resp) -> [String] { items(r).compactMap { $0["id"] as? String } }

    private func listed(_ value: Any?) -> [String] { (value as? [[String: Any]] ?? []).compactMap { $0["id"] as? String } }

    private func get(_ s: Setup, _ path: String, token: String? = nil) async throws -> Resp {
        let r = try await call(app2, .GET, path, token: token ?? s.token)
        XCTAssertEqual(r.status, .ok, "\(path): \(r.json)")
        return r
    }

    private func facet(_ r: Resp, _ name: String) -> [String: Int] {
        let all = (r.json["facets"] as? [String: Any])?[name] as? [[String: Any]] ?? []
        return Dictionary(uniqueKeysWithValues: all.map { ($0["value"] as? String ?? "", $0["count"] as? Int ?? 0) })
    }

    /// A second company with its own owner.
    private func otherCompany(_ s: Setup) async throws -> (id: String, token: String) {
        let created = try await call(app1, .POST, "api/v1/tenants", json: ["name": "Zweiter Mandant"], token: s.w.alice.token)
        let id = try XCTUnwrap(created.json["id"] as? String)
        let carol = try await addUser("owner", handle: "table-carol", tenant: id, by: s.w.alice)
        try await setModule(id, true, by: carol)
        return (id, carol.token)
    }

    /// Contacts and drafts written straight into the database: more than one load without thousands of requests.
    private func bulk(_ s: Setup, documents: Int, tenant: String? = nil, prefix: String = "Beispielkunde") async throws {
        let database = try sql(app1.db)
        let tenant = UUID(uuidString: tenant ?? s.w.tenantA)!
        try await database.raw("""
            INSERT INTO contacts (id, tenant_id, kind, display_name, is_customer)
            SELECT gen_random_uuid(), \(bind: tenant), 'organization', \(bind: prefix)::text || ' ' || lpad(g::text, 3, '0') || ' GmbH', true FROM generate_series(1, 40) g
            """).run()
        try await database.raw("""
            INSERT INTO invoice_documents (tenant_id, document_type_id, kind, contact_id, issue_date, currency, gross_total, net_total, created_at)
            SELECT \(bind: tenant), t.id, t.kind, c.id, date '2025-01-01' + (g % 700)::int, 'EUR', g, g, now() - make_interval(secs => g::double precision)
            FROM generate_series(1, \(bind: documents)) g
            JOIN (SELECT id, kind, row_number() OVER (ORDER BY kind, id) - 1 AS n, count(*) OVER () AS total FROM invoice_document_types WHERE tenant_id = \(bind: tenant)) t ON t.n = g % t.total
            JOIN (SELECT id, row_number() OVER (ORDER BY display_name) - 1 AS n FROM contacts WHERE tenant_id = \(bind: tenant) AND display_name LIKE \(bind: prefix + "%")) c ON c.n = g % 40
            """).run()
    }

    func testAK841_DocumentsSortAndFilterOverAllEntriesPerCompany() async throws {
        let s = try await setup()
        try await bulk(s, documents: 1_200)

        // The largest amount is found although it is far beyond the first load.
        let largest = try await get(s, s.docs + "?sort=total&order=desc&limit=2")
        XCTAssertEqual(items(largest).map { $0["gross_total"] as? String }, ["1200.00", "1199.00"])
        XCTAssertEqual(largest.json["total"] as? Int, 1_200)
        XCTAssertEqual(largest.json["has_more"] as? Bool, true)
        let smallest = try await get(s, s.docs + "?sort=total&order=asc&limit=2")
        XCTAssertEqual(items(smallest).map { $0["gross_total"] as? String }, ["1.00", "2.00"])

        // No dead end: the loads after the first one complete the list without a gap or a repeat.
        var seen: [String] = []
        var offset = 0
        while true {
            let page = try await get(s, s.docs + "?sort=customer&order=asc&limit=500&offset=\(offset)")
            seen += ids(page)
            guard page.json["has_more"] as? Bool == true else { break }
            offset = try XCTUnwrap(page.json["next_offset"] as? Int)
        }
        XCTAssertEqual(seen.count, 1_200)
        XCTAssertEqual(Set(seen).count, 1_200)

        // Filters narrow all entries, and the numbers behind the values leave the own filter out.
        let filtered = try await get(s, s.docs + "?facets=true&kind=invoice&min=1000&max=1100&sort=total&order=asc&limit=3")
        let total = try XCTUnwrap(filtered.json["total"] as? Int)
        XCTAssertGreaterThan(total, 0)
        XCTAssertLessThan(total, 101)
        XCTAssertTrue(items(filtered).allSatisfy { $0["kind"] as? String == "invoice" })
        XCTAssertEqual(facet(filtered, "kind")["invoice"], total)
        XCTAssertEqual(facet(filtered, "kind").values.reduce(0, +), 101)
        XCTAssertEqual(facet(filtered, "state")["draft"], total)

        let customer = try await get(s, s.docs + "?q=beispielkunde%20007&limit=1000")
        XCTAssertEqual(customer.json["total"] as? Int, 30)
        XCTAssertTrue(items(customer).allSatisfy { ($0["contact_name"] as? String)?.contains("007") == true })
        let contact = try XCTUnwrap(items(customer).first?["contact_id"] as? String)
        let byContact = try await get(s, s.docs + "?contact_id=\(contact)&from=2025-01-01&to=2025-12-31&limit=1000")
        XCTAssertTrue(items(byContact).allSatisfy { ($0["issue_date"] as? String)?.hasPrefix("2025-") == true })
        XCTAssertGreaterThan(items(byContact).count, 0)

        // The other company is a world of its own.
        let company = try await otherCompany(s)
        let other = try await get(s, base(company.id) + "/documents?facets=true&q=beispielkunde", token: company.token)
        XCTAssertEqual(other.json["total"] as? Int, 0)
        XCTAssertEqual(facet(other, "contact"), [:])

        for bad in ["sort=password", "order=up", "limit=0", "limit=1001", "offset=-1", "kind=spam", "state=spam", "from=1.1.2026", "min=zehn", "unpaid=maybe", "contact_id=x"] {
            let r = try await call(app1, .GET, s.docs + "?" + bad, token: s.token)
            XCTAssertEqual(r.status, .unprocessableEntity, "\(bad): \(r.json)")
        }
    }

    func testAK841_DocumentStatesCoverDraftOpenOverduePaidCancelled() async throws {
        let s = try await setup()
        let overdue = try await invoice(s, extra: ["due_date": "2020-01-01"])
        let open = try await invoice(s, extra: ["due_date": "2999-01-01"])
        let partial = try await invoice(s, extra: ["due_date": "2999-01-01"])
        let paid = try await invoice(s, extra: ["due_date": "2999-01-01"])
        let credited = try await invoice(s, extra: ["due_date": "2999-01-01"])
        let draftID = try await draft(s)
        let quote = try await draft(s, kind: "quote")
        _ = try await finalize(s, quote)
        let part = try await payment(s, "19")
        _ = try await allocate(s, part, partial, "19")
        let full = try await payment(s, "119")
        _ = try await allocate(s, full, paid, "119")
        let note = try await creditNote(s, credited)
        let noteID = try XCTUnwrap(note.json["id"] as? String)
        _ = try await finalize(s, noteID)

        for (state, expected) in [("draft", [draftID]), ("open", [open, partial]), ("overdue", [overdue]), ("paid", [paid]), ("cancelled", [credited]), ("final", [quote, noteID])] {
            let list = try await get(s, s.docs + "?state=\(state)")
            XCTAssertEqual(Set(ids(list)), Set(expected), state)
        }
        let two = try await get(s, s.docs + "?state=overdue&state=paid&facets=true")
        XCTAssertEqual(Set(ids(two)), Set([overdue, paid]))
        XCTAssertEqual(facet(two, "state")["open"], 2)
        let unpaid = try await get(s, s.docs + "?unpaid=open")
        XCTAssertEqual(Set(ids(unpaid)), Set([overdue, open, partial]))
        let late = try await get(s, s.docs + "?unpaid=overdue")
        XCTAssertEqual(ids(late), [overdue])
    }

    func testAK841_5000DocumentsAreSortedAndFilteredQuickly() async throws {
        let s = try await setup()
        try await bulk(s, documents: 5_000)
        let started = Date()
        let r = try await get(s, s.docs + "?facets=true&sort=customer&order=asc&kind=invoice&q=beispiel&limit=50&offset=50")
        let seconds = Date().timeIntervalSince(started)
        XCTAssertEqual(items(r).count, 50)
        XCTAssertGreaterThan(r.json["total"] as? Int ?? 0, 500)
        // A generous limit for a loaded CI runner; the run prints the real number.
        print("AK841 5000 documents: \(Int(seconds * 1000)) ms")
        XCTAssertLessThan(seconds, 3)
    }

    func testAK841_CustomersByCityAndOpenInvoices() async throws {
        let s = try await setup()
        let database = try sql(app1.db)
        let tenant = UUID(uuidString: s.w.tenantA)!
        try await database.raw("""
            WITH c AS (INSERT INTO contacts (tenant_id, kind, display_name, is_customer)
                       SELECT \(bind: tenant), 'organization', 'Kunde ' || lpad(g::text, 3, '0'), true FROM generate_series(1, 120) g RETURNING id, display_name)
            INSERT INTO contact_addresses (tenant_id, contact_id, city)
            SELECT \(bind: tenant), c.id, CASE WHEN right(c.display_name, 1) = '0' THEN 'Ulm' ELSE 'Bonn' END FROM c
            """).run()
        let owing = try await invoice(s, extra: ["due_date": "2999-01-01"])
        // The contact of the setup invoice counts as a customer like the others.
        try await database.raw("UPDATE contacts SET is_customer = true WHERE tenant_id = \(bind: tenant)").run()
        XCTAssertFalse(owing.isEmpty)
        let path = base(s.w.tenantA) + "/customers"

        let last = try await get(s, path + "?sort=name&order=desc&limit=2")
        XCTAssertEqual(last.json["total"] as? Int, 121)
        XCTAssertEqual(items(last).compactMap { $0["name"] as? String }, ["Kunde AG", "Kunde 120"])
        let second = try await get(s, path + "?sort=name&order=asc&limit=50&offset=100")
        XCTAssertEqual(items(second).count, 21)
        XCTAssertEqual(second.json["has_more"] as? Bool, false)

        let ulm = try await get(s, path + "?city=Ulm&facets=true&sort=city")
        XCTAssertEqual(ulm.json["total"] as? Int, 12)
        XCTAssertEqual(facet(ulm, "city")["Bonn"], 108)

        let debtors = try await get(s, path + "?open=true&facets=true")
        XCTAssertEqual(debtors.json["total"] as? Int, 1)
        XCTAssertEqual(items(debtors).first?["open_invoices"] as? Int, 1)
        XCTAssertEqual(facet(debtors, "open")["true"], 1)
        let most = try await get(s, path + "?sort=open&order=desc&limit=1")
        XCTAssertEqual(items(most).first?["open_invoices"] as? Int, 1)

        let company = try await otherCompany(s)
        let other = try await get(s, base(company.id) + "/customers?facets=true", token: company.token)
        XCTAssertEqual(other.json["total"] as? Int, 0)
        let foreign = try await call(app2, .GET, path, token: company.token)
        XCTAssertNotEqual(foreign.status, .ok)
    }

    func testAK841_ArticlesByUnitTaxAndActive() async throws {
        let s = try await setup()
        let tenant = UUID(uuidString: s.w.tenantA)!
        try await sql(app1.db).raw("""
            INSERT INTO invoice_items (tenant_id, sku, name, unit, unit_price, tax_rate, active)
            SELECT \(bind: tenant), 'A-' || lpad(g::text, 4, '0'), 'Artikel ' || lpad(g::text, 4, '0'), CASE WHEN g % 2 = 0 THEN 'Std.' ELSE 'Stk.' END,
              g, CASE WHEN g % 10 = 0 THEN 7 ELSE 19 END, g % 4 <> 0
            FROM generate_series(1, 1200) g
            """).run()
        let path = base(s.w.tenantA) + "/items"
        let dear = try await get(s, path + "?sort=price&order=desc&limit=1")
        XCTAssertEqual(items(dear).first?["sku"] as? String, "A-1200")
        XCTAssertEqual(dear.json["total"] as? Int, 1_200)
        let tail = try await get(s, path + "?sort=sku&limit=100&offset=1150")
        XCTAssertEqual(items(tail).count, 50)
        XCTAssertEqual(tail.json["has_more"] as? Bool, false)
        let narrow = try await get(s, path + "?unit=Std.&tax_rate=7&active=true&facets=true")
        XCTAssertEqual(narrow.json["total"] as? Int, 60)
        XCTAssertEqual(facet(narrow, "unit")["Std."], 60)
        XCTAssertEqual(facet(narrow, "active")["false"], 60)
        XCTAssertEqual(facet(narrow, "tax_rate")["19"], 240)
        let default_ = try await get(s, path)
        XCTAssertEqual(items(default_).count, 1_000)
        XCTAssertEqual(default_.json["has_more"] as? Bool, true)
    }

    private func tool(_ token: String, _ name: String, _ arguments: [String: Any]) async throws -> [String: Any] {
        let r = try await call(app2, .POST, "mcp", json: ["jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": ["name": name, "arguments": arguments]], token: token)
        XCTAssertEqual(r.status, .ok, "\(r.json)")
        let result = r.json["result"] as? [String: Any] ?? [:]
        XCTAssertEqual(result["isError"] as? Bool, false, "\(result)")
        return result["structuredContent"] as? [String: Any] ?? [:]
    }

    func testAK841_MCPToolsSortAndFilterLikeThePages() async throws {
        let s = try await setup()
        let tenant = UUID(uuidString: s.w.tenantA)!
        try await bulk(s, documents: 60, tenant: tenant, prefix: "Muster")
        try await sql(app1.db).raw("""
            INSERT INTO invoice_items (tenant_id, sku, name, unit, unit_price, tax_rate, active)
            SELECT \(bind: tenant), 'S-' || g, 'Artikel ' || lpad(g::text, 2, '0'), CASE WHEN g % 2 = 0 THEN 'Std.' ELSE 'Stk.' END, g, CASE WHEN g % 3 = 0 THEN 7 ELSE 19 END, g % 5 <> 0
            FROM generate_series(1, 30) g
            """).run()
        try await sql(app1.db).raw("UPDATE contacts SET is_customer = true WHERE tenant_id = \(bind: tenant)").run()
        let created = try await call(app1, .POST, "api/v1/auth/api-tokens",
                                     json: ["name": "MCP Tables", "scopes": ["invoice.documents.read", "invoice.payments.read", "invoice.customers.read", "invoice.items.read"], "tenant_id": s.w.tenantA], token: s.w.alice.token)
        let token = try XCTUnwrap(created.json["token"] as? String, "\(created.json)")

        let page = try await get(s, s.docs + "?sort=number&order=asc&state=draft&limit=5&offset=10")
        let documents = try await tool(token, "invoice_list_documents", ["sort": "number", "order": "asc", "state": ["draft"], "limit": 5, "offset": 10])
        XCTAssertEqual(listed(documents["items"]), listed(page.json["items"]))
        XCTAssertEqual(documents["total"] as? Int, page.json["total"] as? Int)
        XCTAssertEqual(documents["has_more"] as? Bool, true)

        let customers = try await tool(token, "invoice_list_customers", ["sort": "name", "order": "desc", "limit": 3])
        let customerPage = try await get(s, base(s.w.tenantA) + "/customers?sort=name&order=desc&limit=3")
        XCTAssertEqual(listed(customers["items"]), listed(customerPage.json["items"]))

        let articles = try await tool(token, "invoice_list_items", ["unit": ["Std."], "tax_rate": ["7"], "active": true, "sort": "price", "order": "desc"])
        let articlePage = try await get(s, base(s.w.tenantA) + "/items?unit=Std.&tax_rate=7&active=true&sort=price&order=desc")
        XCTAssertEqual(listed(articles["items"]), listed(articlePage.json["items"]))
        XCTAssertEqual(articles["total"] as? Int, 4)
    }
}
