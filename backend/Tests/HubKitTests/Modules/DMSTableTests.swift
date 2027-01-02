import XCTVapor
import Fluent
import SQLKit
@testable import HubCore
@testable import HubKit
@testable import HubModuleDMS

/// Card 62A39513: the list of "all documents", bulk changes that can be taken back and the ZIP of a selection. Invented data only.
final class DMSTableTests: DMSRulesTestBase, @unchecked Sendable {

    private func document(_ w: World, _ title: String, amount: String? = nil, date: String? = nil, due: String? = nil, folder: String? = nil, tags: [String] = []) async throws -> String {
        var query = "title=\(title)"
        if let folder { query += "&folder_id=\(folder)" }
        let id = try await newDoc(w.alice, w.tenantA, seed: title, query: query)["id"] as? String ?? ""
        if amount != nil || date != nil || due != nil {
            func lit(_ v: String?) -> String { v.map { "'\($0)'" } ?? "NULL" }
            try await sqlRun("""
                INSERT INTO dms_extractions (document_id, tenant_id, extractor_version, text_sha256, kind, kind_score, kind_certain, kind_reasons, scores, facts, amount, currency, extracted_date, due_date)
                VALUES ('\(id)', '\(w.tenantA)', 1, repeat('a', 64), 'invoice', 0.9, true, '[]', '{}', '{}', \(lit(amount)), \(amount == nil ? "NULL" : "'EUR'"), \(lit(date)), \(lit(due)))
                """)
        }
        if !tags.isEmpty {
            let r = try await call(app1, .PATCH, api(w) + "/documents/\(id)", json: ["tag_ids": tags], token: w.alice.token)
            XCTAssertEqual(r.status, .ok, "\(r.json)")
        }
        return id
    }

    private func sqlRun(_ statement: String) async throws {
        try await sql(app1.db).raw("\(unsafeRaw: statement)").run()
    }

    private func folder(_ w: World, _ name: String, in parent: String? = nil) async throws -> String {
        var body: [String: Any] = ["name": name]
        if let parent { body["parent_id"] = parent }
        let r = try await call(app1, .POST, api(w) + "/folders", json: body, token: w.alice.token)
        XCTAssertEqual(r.status, .created, "\(r.json)")
        return r.json["id"] as? String ?? ""
    }

    private func table(_ w: World, _ query: String) async throws -> Resp {
        let r = try await call(app2, .GET, api(w) + "/table?today=2026-12-15" + (query.isEmpty ? "" : "&" + query), token: w.alice.token)
        XCTAssertEqual(r.status, .ok, "\(query): \(r.json)")
        return r
    }
    private func titles(_ r: Resp) -> [String] { items(r).compactMap { $0["title"] as? String } }
    private func sums(_ value: Any?) -> [String] { (value as? [[String: Any]] ?? []).map { "\($0["currency"] ?? "") \($0["sum"] ?? "") \($0["count"] ?? "")" } }
    private func values(_ r: Resp, _ facet: String) -> [String] {
        let list = ((r.json["facets"] as? [String: Any])?[facet] ?? r.json[facet]) as? [[String: Any]] ?? []
        return list.map { "\($0["label"] ?? $0["value"] ?? "")=\($0["count"] ?? 0)" }
    }

    func testListGroupsSumsFiltersAndWindows() async throws {
        let w = try await world()
        let home = try await folder(w, "Wohnung"), power = try await folder(w, "Strom", in: home)
        let tag = try await makeTag(w, "Steuer"), other = try await makeTag(w, "Privat")
        _ = try await document(w, "Abschlag-November", amount: "80.00", date: "2026-11-02", due: "2026-11-20", folder: power, tags: [tag])
        _ = try await document(w, "Abschlag-Dezember", amount: "90.50", date: "2026-12-02", due: "2026-12-18", folder: power, tags: [tag, other])
        _ = try await document(w, "Mietvertrag", date: "2025-03-01", folder: home)
        _ = try await document(w, "Werkstatt", amount: "250.00", date: "2026-12-09")
        _ = try await document(w, "Ohne-Datum")

        var r = try await table(w, "facets=true&groups=true")
        XCTAssertEqual(titles(r), ["Werkstatt", "Abschlag-Dezember", "Abschlag-November", "Mietvertrag", "Ohne-Datum"], "newest document date first, none last")
        XCTAssertEqual(r.json["total"] as? Int, 5)
        XCTAssertEqual(r.json["all"] as? Int, 5)
        XCTAssertEqual(sums(r.json["sums"]), ["EUR 420.50 3"])
        let groups = r.json["groups"] as? [[String: Any]] ?? []
        XCTAssertEqual(groups.map { "\($0["key"] as? String ?? "-")/\($0["count"] ?? 0)" }, ["2026-12/2", "2026-11/1", "2025-03/1", "-/1"])
        XCTAssertEqual(sums(groups.first?["sums"]), ["EUR 340.50 2"])
        XCTAssertEqual(values(r, "tag_values"), ["Privat=1", "Steuer=2"])
        XCTAssertEqual(values(r, "year"), ["2025=1", "2026=3"])
        XCTAssertEqual(values(r, "state_values"), ["inbox=2", "overdue=1"])

        // a folder includes its subfolders unless asked otherwise, the inbox is what has none
        r = try await table(w, "folder=\(home)&sort=title&order=asc")
        XCTAssertEqual(titles(r), ["Abschlag-Dezember", "Abschlag-November", "Mietvertrag"])
        r = try await table(w, "folder=\(home)&subfolders=false")
        XCTAssertEqual(titles(r), ["Mietvertrag"])
        r = try await table(w, "folder=inbox&sort=amount&order=asc")
        XCTAssertEqual(titles(r), ["Werkstatt", "Ohne-Datum"])

        // several values per filter; the values of a filter leave that filter out, so a second one can still be chosen
        r = try await table(w, "tags=\(tag),\(other)&facets=true")
        XCTAssertEqual(titles(r), ["Abschlag-Dezember"], "all of the tags")
        r = try await table(w, "tags=\(tag),\(other)&tagmode=any&facets=true")
        XCTAssertEqual(r.json["total"] as? Int, 2)
        XCTAssertEqual(values(r, "tag_values"), ["Privat=1", "Steuer=2"])
        r = try await table(w, "kind=invoice&state=inbox")
        XCTAssertEqual(titles(r), ["Werkstatt"])
        r = try await table(w, "state=overdue,inbox&sort=title&order=asc")
        XCTAssertEqual(titles(r), ["Abschlag-November", "Ohne-Datum", "Werkstatt"])
        r = try await table(w, "from=2026-12-01&to=2026-12-31&min=100")
        XCTAssertEqual(titles(r), ["Werkstatt"])
        r = try await table(w, "due=week")
        XCTAssertEqual(titles(r), ["Abschlag-Dezember"])

        // every sort order is answered
        for sort in DMSTable.sortKeys.dropLast() {
            r = try await table(w, "sort=\(sort)&order=asc")
            XCTAssertEqual(items(r).count, 5, sort)
        }

        // any position can be read
        r = try await table(w, "limit=2&offset=2")
        XCTAssertEqual(titles(r), ["Abschlag-November", "Mietvertrag"])
        XCTAssertEqual(r.json["next_offset"] as? Int, 4)

        // search with the sum over the hits
        r = try await table(w, "q=Abschlag")
        XCTAssertEqual(r.json["total"] as? Int, 2)
        XCTAssertEqual(sums(r.json["sums"]), ["EUR 170.50 2"])

        let first = items(try await table(w, "q=Werkstatt")).first ?? [:]
        XCTAssertEqual(first["date"] as? String, "2026-12-09")
        XCTAssertEqual(first["amount"] as? String, "250.00")
        XCTAssertEqual(first["kind"] as? String, "invoice")
        XCTAssertEqual(first["kind_uncertain"] as? Bool, false)
        XCTAssertEqual(first["source"] as? String, "upload")
    }

    func testAutomaticFolderSubfolderSelectionAndBadValues() async throws {
        let w = try await world()
        _ = try await document(w, "Beleg-2026", amount: "10.00", date: "2026-05-01")
        _ = try await document(w, "Beleg-2025", amount: "20.00", date: "2025-05-01")
        _ = try await document(w, "Brief")
        let made = try await call(app1, .POST, api(w) + "/auto-folders", json: ["name": "Belege", "filter": ["q": "Beleg"], "group_by": "year"], token: w.alice.token)
        XCTAssertEqual(made.status, .created, "\(made.json)")
        let auto = try XCTUnwrap(made.json["id"] as? String)
        var r = try await table(w, "auto=\(auto)&sort=title&order=asc")
        XCTAssertEqual(titles(r), ["Beleg-2025", "Beleg-2026"])
        r = try await table(w, "auto=\(auto)&group=2026")
        XCTAssertEqual(titles(r), ["Beleg-2026"])
        r = try await table(w, "auto=\(auto)&min=15")
        XCTAssertEqual(titles(r), ["Beleg-2025"], "the filter of the page narrows further")

        let all = try await call(app1, .GET, api(w) + "/table/selection?auto=\(auto)", token: w.alice.token)
        XCTAssertEqual(all.status, .ok, "\(all.json)")
        XCTAssertEqual(titles(all), ["Beleg-2026", "Beleg-2025"])
        XCTAssertEqual(items(all).first?["rev"] as? Int, 1)

        for query in ["sort=colour", "state=lost", "from=yesterday", "folder=nowhere", "limit=0", "group=2026", "auto=\(UUID().uuidString)"] {
            let bad = try await call(app1, .GET, api(w) + "/table?\(query)", token: w.alice.token)
            XCTAssertTrue(bad.status == .unprocessableEntity || bad.status == .badRequest || bad.status == .notFound, "\(query): \(bad.status) \(bad.json)")
        }

        // tenants and permissions
        let tenantB = (try await call(app1, .POST, "api/v1/tenants", json: ["name": "Fremd"], token: w.alice.token)).json["id"] as! String
        try await setModule(tenantB, true, by: w.alice)
        let foreign = try await call(app1, .GET, base(tenantB) + "/table", token: w.alice.token)
        XCTAssertEqual(foreign.json["total"] as? Int, 0, "\(foreign.json)")
        let viewer = try await addUser("customer_viewer", handle: "vera", tenant: w.tenantA, by: w.alice)
        for path in ["/table", "/table/selection"] {
            let status = try await call(app1, .GET, api(w) + path, token: viewer.token).status
            XCTAssertEqual(status, .forbidden, path)
        }
    }

    func testBulkChangeAndTrashCanBeTakenBack() async throws {
        let w = try await world()
        let home = try await folder(w, "Wohnung")
        let tag = try await makeTag(w, "Steuer")
        let a = try await document(w, "Eins"), b = try await document(w, "Zwei", folder: home, tags: [tag])
        let revs = try await call(app1, .GET, api(w) + "/table/selection", token: w.alice.token)
        let targets = items(revs).map { ["id": $0["id"]!, "rev": $0["rev"]!] }
        let changed = try await call(app1, .POST, api(w) + "/documents/bulk", json: ["documents": targets, "folder_id": home, "add_tag_ids": [tag]], token: w.alice.token)
        XCTAssertEqual(changed.json["updated"] as? Int, 2, "\(changed.json)")

        let back = (changed.json["results"] as? [[String: Any]] ?? []).map { ["id": $0["id"]!, "rev": $0["rev"]!, "previous": $0["previous"]!] }
        let reverted = try await call(app2, .POST, api(w) + "/documents/bulk-revert", json: ["documents": back], token: w.alice.token)
        XCTAssertEqual(reverted.json["updated"] as? Int, 2, "\(reverted.json)")
        let first = try await docJSON(w, a), second = try await docJSON(w, b)
        XCTAssertNil(first["folder_id"] as? String)
        XCTAssertEqual(first["tag_ids"] as? [String], [])
        XCTAssertEqual(second["folder_id"] as? String, home)
        XCTAssertEqual(second["tag_ids"] as? [String], [tag])

        // a document somebody changed in between is left alone
        let again = try await call(app1, .POST, api(w) + "/documents/bulk-revert", json: ["documents": back], token: w.alice.token)
        XCTAssertEqual(again.json["updated"] as? Int, 0, "\(again.json)")

        let now = items(try await call(app1, .GET, api(w) + "/table/selection", token: w.alice.token)).map { ["id": $0["id"]!, "rev": $0["rev"]!] }
        let trashed = try await call(app1, .POST, api(w) + "/documents/bulk-trash", json: ["documents": now, "reason": "Probe"], token: w.alice.token)
        XCTAssertEqual(trashed.json["updated"] as? Int, 2, "\(trashed.json)")
        let revived = (trashed.json["results"] as? [[String: Any]] ?? []).map { ["id": $0["id"]!, "rev": $0["rev"]!] }
        let restored = try await call(app2, .POST, api(w) + "/documents/bulk-restore", json: ["documents": revived], token: w.alice.token)
        XCTAssertEqual(restored.json["updated"] as? Int, 2, "\(restored.json)")
        let all = try await table(w, "")
        XCTAssertEqual(all.json["total"] as? Int, 2)
    }

    func testZipOfASelection() async throws {
        let w = try await world()
        let a = try await document(w, "Vertrag"), b = try await document(w, "Vertrag-2")
        try await sqlRun("UPDATE dms_documents SET title = 'Vertrag' WHERE id = '\(b)'")
        let r = try await raw(app1, .POST, api(w) + "/documents/zip", body: try JSONSerialization.data(withJSONObject: ["ids": [a, b]]), token: w.alice.token, headers: ["Content-Type": "application/json"])
        XCTAssertEqual(r.status, .ok)
        XCTAssertEqual(r.headers.first(name: .contentType), "application/zip")
        let entries = try ZIPReader.read(r.body)
        XCTAssertEqual(entries.map(\.name).sorted(), ["Vertrag (2).pdf", "Vertrag.pdf"])
        XCTAssertEqual(Set(entries.map(\.data)), [pdf("Vertrag"), pdf("Vertrag-2")])

        let unknown = try await call(app1, .POST, api(w) + "/documents/zip", json: ["ids": [a, UUID().uuidString]], token: w.alice.token)
        XCTAssertEqual(unknown.status, .notFound)
    }

    /// AK of the card: fluent with 5,000 invented documents. The bound is generous, it only catches a query that reads per row or grows quadratically.
    func testFiveThousandDocuments() async throws {
        let w = try await world()
        try await sqlRun("""
            INSERT INTO dms_documents (tenant_id, title, doc_date, source)
            SELECT '\(w.tenantA)', 'Rechnung ' || n, DATE '2026-12-01' - (n % 900), 'upload' FROM generate_series(1, 5000) n
            """)
        try await sqlRun("""
            INSERT INTO dms_extractions (document_id, tenant_id, extractor_version, text_sha256, kind, kind_score, kind_certain, kind_reasons, scores, facts, amount, currency)
            SELECT id, tenant_id, 1, repeat('a', 64), 'invoice', 0.9, true, '[]', '{}', '{}', 10, 'EUR' FROM dms_documents WHERE tenant_id = '\(w.tenantA)'
            """)
        var started = Date()
        var r = try await table(w, "limit=60&facets=true&groups=true")
        XCTAssertEqual(r.json["total"] as? Int, 5000)
        XCTAssertEqual(sums(r.json["sums"]), ["EUR 50000.00 5000"])
        print("table with facets and groups, 5000 documents: \(Int(Date().timeIntervalSince(started) * 1000)) ms")
        XCTAssertLessThan(Date().timeIntervalSince(started), 5)
        started = Date()
        r = try await table(w, "limit=60&offset=4900")
        XCTAssertEqual(items(r).count, 60)
        print("window at 4900: \(Int(Date().timeIntervalSince(started) * 1000)) ms")
        XCTAssertLessThan(Date().timeIntervalSince(started), 3)
        started = Date()
        let all = try await call(app1, .GET, api(w) + "/table/selection", token: w.alice.token)
        XCTAssertEqual(items(all).count, 5000)
        print("selection of all 5000: \(Int(Date().timeIntervalSince(started) * 1000)) ms")
    }
}
