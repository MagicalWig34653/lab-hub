import XCTVapor
import Fluent
import SQLKit
@testable import HubCore
@testable import HubKit
@testable import HubModuleDMS

// Card 19349F2B: a person corrects amount, due date, number and sender; the own value wins over every later reading. Invented documents only.
final class DMSCorrectionTests: DMSTestBase, @unchecked Sendable {
    static let invoice = """
        Rechnung
        Musterbetrieb Beispiel GmbH
        Rechnungsnummer: RE-100
        Rechnungsdatum: 07.11.2026
        Fällig am: 21.11.2026
        Gesamtbetrag: 119,00 €
        """
    static let reread = """
        Rechnung
        Musterbetrieb Beispiel GmbH
        Rechnungsnummer: RE-200
        Rechnungsdatum: 07.11.2026
        Fällig am: 28.11.2026
        Gesamtbetrag: 238,00 €
        """

    // MARK: helpers

    /// A document with the given text, read once.
    private func document(_ w: World, _ seed: String, text: String? = invoice) async throws -> String {
        let id = try await newDoc(w.alice, w.tenantA, seed: seed)["id"] as! String
        if let text { try await read(w, id, text) }
        return id
    }

    /// Stores a new text version and reads the document again, as a new text recognition does.
    private func read(_ w: World, _ id: String, _ text: String) async throws {
        let database: any Database = app1.db(.psql)
        _ = try await DMSTexts.add(document: UUID(uuidString: id)!, tenant: UUID(uuidString: w.tenantA)!, engine: "test", lang: "de", text: text, on: database)
        let r = try await call(app2, .POST, base(w.tenantA) + "/documents/\(id)/extraction/run", token: w.alice.token)
        XCTAssertEqual(r.status, .ok, "\(r.json)")
    }

    private func patch(_ w: World, _ id: String, _ json: [String: Any]) async throws -> Resp {
        try await call(app1, .PATCH, base(w.tenantA) + "/documents/\(id)", json: json, token: w.alice.token)
    }

    private func get(_ w: World, _ path: String) async throws -> Resp { try await call(app2, .GET, base(w.tenantA) + path, token: w.alice.token) }

    private func extraction(_ r: Resp) -> [String: Any] { r.json["extraction"] as? [String: Any] ?? [:] }

    private func ids(_ r: Resp) -> [String] { items(r).compactMap { ($0["id"] as? String)?.lowercased() } }

    private func sums(_ r: Resp) -> [String] {
        (r.json["totals"] as? [[String: Any]] ?? []).map { "\($0["currency"] as? String ?? "-") \($0["sum"] as? String ?? "") \($0["count"] as? Int ?? 0)" }
    }

    private func assertValues(_ x: [String: Any], _ amount: String?, _ due: String?, _ reference: String?, line: UInt = #line) {
        XCTAssertEqual(x["amount"] as? String, amount, line: line)
        XCTAssertEqual(x["due_date"] as? String, due, line: line)
        XCTAssertEqual(x["reference"] as? String, reference, line: line)
    }

    private func contact(_ w: World, _ name: String) async throws -> String {
        let r = try await call(app1, .POST, "api/v1/tenants/\(w.tenantA)/contacts", json: ["kind": "organization", "display_name": name, "is_correspondent": true], token: w.alice.token)
        XCTAssertEqual(r.status, .created, "\(r.json)")
        return r.json["id"] as! String
    }

    // MARK: own value survives reading again

    func testOwnValuesAndSenderSurviveReadingAgain() async throws {
        let w = try await world()
        let id = try await document(w, "own")
        assertValues(extraction(try await get(w, "/documents/\(id)")), "119.00", "2026-11-21", "RE-100")
        let sender = try await contact(w, "Eigener Absender GmbH")

        let changed = try await patch(w, id, ["amount": "42.5", "due_date": "2026-12-24", "reference": " OWN-1 ", "correspondent_id": sender])
        XCTAssertEqual(changed.status, .ok, "\(changed.json)")
        assertValues(extraction(changed), "42.50", "2026-12-24", "OWN-1")

        try await read(w, id, Self.reread)
        let after = try await get(w, "/documents/\(id)")
        assertValues(extraction(after), "42.50", "2026-12-24", "OWN-1")
        XCTAssertEqual((after.json["correspondent_id"] as? String)?.lowercased(), sender.lowercased())
        XCTAssertEqual(extraction(after)["corrected"] as? [String], ["amount", "due_date", "reference"])
        assertValues(extraction(after)["detected"] as? [String: Any] ?? [:], "238.00", "2026-11-28", "RE-200")
        let invoice = extraction(after)["invoice"] as? [String: Any] ?? [:]
        XCTAssertEqual(invoice["gross"] as? String, "42.50")
        XCTAssertEqual(invoice["due_date"] as? String, "2026-12-24")
        XCTAssertEqual(invoice["number"] as? String, "OWN-1")
        let list = try await get(w, "/documents")
        let listed = try XCTUnwrap(items(list).first)
        assertValues(listed["extraction"] as? [String: Any] ?? [:], "42.50", "2026-12-24", "OWN-1")
        XCTAssertEqual((listed["extraction"] as? [String: Any])?["corrected"] as? [String], ["amount", "due_date", "reference"])

        // back to the recognised value, one field at a time
        let back = try await patch(w, id, ["amount": NSNull()])
        assertValues(extraction(back), "238.00", "2026-12-24", "OWN-1")
        XCTAssertEqual(extraction(back)["corrected"] as? [String], ["due_date", "reference"])
        let all = try await patch(w, id, ["due_date": NSNull(), "reference": NSNull()])
        assertValues(extraction(all), "238.00", "2026-11-28", "RE-200")
        XCTAssertNil(extraction(all)["corrected"] as? [String])
    }

    // MARK: list, filters, sorting and sums

    func testListSearchFiltersSortAndSumsUseOwnValues() async throws {
        let w = try await world()
        let first = try await document(w, "first")
        let second = try await document(w, "second")
        try await aEq(sums(try await get(w, "/documents?totals=true")), ["EUR 238.00 2"])
        let r = try await patch(w, first, ["amount": "1000", "due_date": "2027-03-01", "reference": "OWN-2"])
        XCTAssertEqual(r.status, .ok, "\(r.json)")

        try await aEq(sums(try await get(w, "/documents?totals=true")), ["EUR 1119.00 2"])
        try await aEq(ids(try await get(w, "/documents?amount_min=500")), [first.lowercased()])
        try await aEq(ids(try await get(w, "/documents?amount_max=500")), [second.lowercased()])
        try await aEq(ids(try await get(w, "/documents?due_from=2027-01-01")), [first.lowercased()])
        try await aEq(ids(try await get(w, "/documents?reference=OWN-2")), [first.lowercased()])
        try await aEq(ids(try await get(w, "/documents?sort=amount&order=desc")), [first.lowercased(), second.lowercased()])
        try await aEq(ids(try await get(w, "/documents?sort=due_date&order=asc")), [second.lowercased(), first.lowercased()])
        try await aEq(ids(try await get(w, "/search?amount_min=500")), [first.lowercased()])
        try await aEq(ids(try await get(w, "/search?sort=amount&order=asc")), [second.lowercased(), first.lowercased()])
        try await aEq((try await get(w, "/stats?today=2026-12-01")).json["overdue"] as? Int, 1)

        // another currency is its own sum
        _ = try await patch(w, first, ["amount": "10", "currency": "CHF"])
        try await aEq(sums(try await get(w, "/documents?totals=true")), ["CHF 10.00 1", "EUR 119.00 1"])
    }

    func testOwnValuesOnADocumentNothingWasReadFrom() async throws {
        let w = try await world()
        let id = try await document(w, "unread", text: nil)
        let r = try await patch(w, id, ["amount": "7.20", "due_date": "2026-01-05"])
        XCTAssertEqual(r.status, .ok, "\(r.json)")
        assertValues(extraction(r), "7.20", "2026-01-05", nil)
        XCTAssertEqual(extraction(r)["currency"] as? String, "EUR")
        try await aEq(sums(try await get(w, "/documents?totals=true")), ["EUR 7.20 1"])
        try await aEq((try await get(w, "/stats?today=2026-02-01")).json["overdue"] as? Int, 1)
        // reading it later keeps them
        try await read(w, id, Self.invoice)
        assertValues(extraction(try await get(w, "/documents/\(id)")), "7.20", "2026-01-05", "RE-100")
        let back = try await patch(w, id, ["amount": NSNull(), "due_date": NSNull()])
        assertValues(extraction(back), "119.00", "2026-11-21", "RE-100")
    }

    func testInvalidValuesAndForeignTenantChangeNothing() async throws {
        let w = try await world()
        let id = try await document(w, "invalid")
        for body: [String: Any] in [["amount": "12,50"], ["amount": "1.234"], ["amount": "1e3"], ["amount": 12], ["due_date": "2026-02-30"],
                                    ["reference": "  "], ["reference": String(repeating: "x", count: 101)], ["currency": "USD"], ["amount": "1", "currency": "eur"]] {
            let r = try await patch(w, id, body)
            XCTAssertTrue(r.status == .unprocessableEntity || r.status == .badRequest, "\(body): \(r.status) \(r.json)")
        }
        // the same user in a second tenant does not reach the document of the first one
        let created = try await call(app1, .POST, "api/v1/tenants", json: ["name": "Zweiter Mandant"], token: w.alice.token)
        let tenantB = try XCTUnwrap(created.json["id"] as? String)
        try await setModule(tenantB, true, by: w.alice)
        let foreign = try await call(app1, .PATCH, base(tenantB) + "/documents/\(id)", json: ["amount": "1"], token: w.alice.token)
        XCTAssertEqual(foreign.status, HTTPStatus.notFound)
        assertValues(extraction(try await get(w, "/documents/\(id)")), "119.00", "2026-11-21", "RE-100")
    }

    // MARK: MCP

    private func token(_ w: World, _ scopes: [String]) async throws -> String {
        let r = try await call(app1, .POST, "api/v1/auth/api-tokens", json: ["name": "MCP Test", "scopes": scopes, "tenant_id": w.tenantA], token: w.alice.token)
        XCTAssertEqual(r.status, .created, "\(r.json)")
        return r.json["token"] as? String ?? ""
    }

    private func result(_ token: String, _ method: String, _ params: [String: Any]) async throws -> [String: Any] {
        let r = try await call(app1, .POST, "mcp", json: ["jsonrpc": "2.0", "id": 1, "method": method, "params": params], token: token)
        XCTAssertEqual(r.status, .ok, "\(r.json)")
        return r.json["result"] as? [String: Any] ?? [:]
    }

    private func toolNames(_ token: String) async throws -> [String] {
        (try await result(token, "tools/list", [:])["tools"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }.sorted()
    }

    private func tool(_ token: String, _ name: String, _ arguments: [String: Any]) async throws -> [String: Any] {
        try await result(token, "tools/call", ["name": name, "arguments": arguments])["structuredContent"] as? [String: Any] ?? [:]
    }

    private func code(_ r: [String: Any]) -> String? { (r["error"] as? [String: Any])?["code"] as? String }

    func testAnAgentCorrectsADocumentAndReturnsToTheRecognisedValue() async throws {
        let w = try await world()
        let id = try await document(w, "agent")
        let access = try await token(w, ["dms.write"])
        try await aEq(try await toolNames(access), ["dms_update_document"])

        let changed = try await tool(access, "dms_update_document", ["document_id": id, "amount": "55.00", "reference": "AG-1"])
        assertValues(changed["extraction"] as? [String: Any] ?? [:], "55.00", "2026-11-21", "AG-1")
        let back = try await tool(access, "dms_update_document", ["document_id": id, "amount": NSNull()])
        assertValues(back["extraction"] as? [String: Any] ?? [:], "119.00", "2026-11-21", "AG-1")

        let stale = try await tool(access, "dms_update_document", ["document_id": id, "amount": "1", "rev": 1])
        XCTAssertEqual(code(stale), "precondition_failed", "\(stale)")
        let other = try await tool(access, "dms_update_document", ["document_id": id, "title": "x"])
        XCTAssertNotNil(code(other), "\(other)")
        assertValues(extraction(try await get(w, "/documents/\(id)")), "119.00", "2026-11-21", "AG-1")
    }

    func testAnAgentCreatesRenamesAndMergesSenders() async throws {
        let w = try await world()
        let id = try await document(w, "senders")
        let read = try await token(w, ["contact.contact.read"])
        try await aEq(try await toolNames(read), ["contact_list"])
        let access = try await token(w, ["contact.contact.read", "contact.contact.update", "dms.write"])
        try await aEq(try await toolNames(access), ["contact_create", "contact_list", "contact_merge", "contact_rename", "dms_update_document"])

        let created = try await tool(access, "contact_create", ["name": "Neuer Absender AG"])
        let contact = try XCTUnwrap(created["id"] as? String, "\(created)")
        let set = try await tool(access, "dms_update_document", ["document_id": id, "correspondent_id": contact])
        XCTAssertEqual((set["correspondent_id"] as? String)?.lowercased(), contact.lowercased(), "\(set)")
        let renamed = try await tool(access, "contact_rename", ["contact_id": contact, "name": "Absender Neu AG"])
        XCTAssertEqual(renamed["name"] as? String, "Absender Neu AG", "\(renamed)")

        let second = try await tool(access, "contact_create", ["name": "Absender Neu"])
        let double = try XCTUnwrap(second["id"] as? String, "\(second)")
        let unconfirmed = try await tool(access, "contact_merge", ["source_id": contact, "target_id": double])
        XCTAssertNotNil(code(unconfirmed), "\(unconfirmed)")
        let merged = try await tool(access, "contact_merge", ["source_id": contact, "target_id": double, "confirmed": true])
        XCTAssertNil(code(merged), "\(merged)")
        let listed = try await tool(read, "contact_list", ["query": "Absender"])
        XCTAssertEqual((listed["items"] as? [[String: Any]])?.compactMap { $0["name"] as? String }, ["Absender Neu"])
        try await aEq(((try await get(w, "/documents/\(id)")).json["correspondent_id"] as? String)?.lowercased(), double.lowercased())
    }
}
