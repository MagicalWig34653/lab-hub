import XCTest
import XCTVapor
import SQLKit
import HubCore
@testable import HubModuleDMS

// Card E48E431C, point 6: quantities in the document module that used to be cut or refused at a round number.

final class DMSRuleLimitsTests: DMSRulesTestBase {
    /// Rule no. 201 used to be skipped without a word.
    func testE48_6_everyActiveRuleIsApplied() async throws {
        let w = try await world(), engine = ScriptedOCREngine()
        try await makeRule(w, name: "First", conditions: [["type": "text_contains", "value": "kommtnievor"]], actions: ["title_template": "x"], priority: 10)
        try await db.raw("""
            INSERT INTO dms_rules (tenant_id, name, priority, conditions, actions)
            SELECT r.tenant_id, 'Rule ' || n, r.priority, r.conditions, r.actions FROM dms_rules r, generate_series(1, 199) n WHERE r.name = 'First'
            """).run()
        let tag = try await makeTag(w, "Strom")
        try await makeRule(w, name: "Last", conditions: [["type": "text_contains", "value": "stadtwerke"]], actions: ["tag_ids": [tag]], priority: 0)
        let doc = try await uploadText(w, engine, seed: "limit", text: "Rechnung der Stadtwerke")
        try await drain(engine)
        let found = try await suggestions(w, doc: doc)
        XCTAssertTrue(found.contains { $0["kind"] as? String == "tag" }, "\(found)")
    }

    /// More than 20 tags per rule and more than 10 tags in the filter.
    func testE48_6_tagsPerRuleAndInTheFilter() async throws {
        let w = try await world()
        var tags: [String] = []
        for i in 0..<25 { tags.append(try await makeTag(w, "Tag \(i)")) }
        try await makeRule(w, name: "Many tags", conditions: [["type": "text_contains", "value": "x"]], actions: ["tag_ids": tags])
        let all = try await newDoc(w.alice, w.tenantA, seed: "all")["id"] as! String
        _ = try await newDoc(w.alice, w.tenantA, seed: "none")
        try await db.raw("INSERT INTO dms_document_tags (tenant_id, document_id, tag_id) SELECT tenant_id, \(bind: UUID(uuidString: all)!), id FROM dms_tags WHERE tenant_id = \(bind: UUID(uuidString: w.tenantA)!)").run()
        let list = tags.joined(separator: ",")
        let r = try await call(app1, .GET, api(w) + "/search?tag_id=\(list)", token: w.alice.token)
        XCTAssertEqual(r.status, .ok, "\(r.json)")
        XCTAssertEqual(items(r).map { $0["id"] as? String }, [all])
        let view = try await call(app1, .POST, api(w) + "/views", json: ["name": "Many", "filter": ["tags": list]], token: w.alice.token)
        XCTAssertEqual(view.status, .created, "\(view.json)")
    }
}

final class DMSRevisionLimitsTests: DMSRevisionTestBase {
    /// The report used to end after 500 findings.
    func testE48_6_integrityReportNamesEveryFinding() async throws {
        let w = try await world()
        let id = try await newDoc(w.alice, w.tenantA, seed: "bad")["id"] as! String
        try await db.raw("""
            WITH d AS (INSERT INTO dms_documents (tenant_id, title, created_by) SELECT tenant_id, 'Copy ' || n, created_by FROM dms_documents, generate_series(1, 600) n WHERE id = \(bind: UUID(uuidString: id)!) RETURNING id, tenant_id)
            INSERT INTO dms_document_files (tenant_id, document_id, role, file_id, mime, size_bytes, sha256)
            SELECT d.tenant_id, d.id, f.role, f.file_id, f.mime, f.size_bytes, f.sha256 FROM d, dms_document_files f WHERE f.document_id = \(bind: UUID(uuidString: id)!)
            """).run()
        let sha = try await fileSHA(id)
        try await db.raw("UPDATE object_chunks SET data = set_byte(data, 5, 255) WHERE sha256 = \(bind: sha)").run()
        let run = (try await raw(app1, .POST, base(w.tenantA) + "/integrity-runs", token: w.alice.token)).json["id"] as! String
        try await withWorker(kinds: [DMSIntegrity.kind]) {
            try await count("dms_integrity_runs", where: "id = '\(run)' AND state IN ('queued', 'running')") == 0
        }
        let report = (try await raw(app2, .GET, base(w.tenantA) + "/integrity-runs/\(run)", token: w.alice.token)).json["report"] as? [String: Any]
        XCTAssertEqual((report?["findings"] as? [Any])?.count, 601)
        XCTAssertEqual(report?["truncated"] as? Bool, false)
    }

    /// The deletion log used to show the newest 100 entries only.
    func testE48_6_deletionLogIsPaged() async throws {
        let w = try await world()
        try await db.raw("""
            INSERT INTO dms_deletion_log (tenant_id, document_id, asn, original_sha256, original_size, file_count, purged_at)
            SELECT \(bind: UUID(uuidString: w.tenantA)!), gen_random_uuid(), n, repeat('a', 64), 1, 1, now() - make_interval(mins => (n / 2)::int) FROM generate_series(1, 130) n
            """).run()
        var seen: [Int] = [], cursor: String?, pages = 0
        repeat {
            let r = try await raw(app1, .GET, base(w.tenantA) + "/deletion-log?limit=50" + (cursor.map { "&cursor=\($0)" } ?? ""), token: w.alice.token)
            XCTAssertEqual(r.status, .ok, "\(r.json)")
            seen += (r.json["items"] as? [[String: Any]] ?? []).compactMap { $0["asn"] as? Int }
            cursor = r.json["next_cursor"] as? String; pages += 1
        } while cursor != nil && pages < 9
        XCTAssertEqual(pages, 3)
        XCTAssertEqual(seen.count, 130); XCTAssertEqual(Set(seen), Set(1...130))
    }

    /// 65,535 entries used to be the end of an export archive.
    func testE48_6_archiveWithMoreThan65535Entries() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("labhub-zip64-\(UUID().uuidString).zip")
        FileManager.default.createFile(atPath: url.path, contents: nil)
        defer { try? FileManager.default.removeItem(at: url) }
        let h = try FileHandle(forWritingTo: url)
        let z = ZIPWriter(handle: h, timestamp: Date(timeIntervalSince1970: 1_700_000_000))
        for i in 0..<65_600 { try await z.add(name: "\(i)", data: Data([UInt8(i % 251)])) }
        try z.finish(); try h.close()
        let items = try ZIPReader.read(try Data(contentsOf: url))
        XCTAssertEqual(items.count, 65_600)
        XCTAssertEqual(items.last?.name, "65599"); XCTAssertEqual(items.last?.data, Data([UInt8(65_599 % 251)]))
    }

    /// Offsets beyond 4 GiB, shown with a lowered threshold.
    func testE48_6_archiveWithWideOffsets() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("labhub-zip64-\(UUID().uuidString).zip")
        FileManager.default.createFile(atPath: url.path, contents: nil)
        defer { try? FileManager.default.removeItem(at: url) }
        let h = try FileHandle(forWritingTo: url)
        let z = ZIPWriter(handle: h, timestamp: Date(timeIntervalSince1970: 1_700_000_000), wideFrom: 1000)
        for i in 0..<5 { try await z.add(name: "file \(i)", data: Data(repeating: UInt8(i), count: 400)) }
        try z.finish(); try h.close()
        let bytes = try Data(contentsOf: url)
        XCTAssertEqual(try ZIPReader.read(bytes).map(\.data), (0..<5).map { Data(repeating: UInt8($0), count: 400) })
        if let copy = ProcessInfo.processInfo.environment["E48_ZIP_COPY"] { try bytes.write(to: URL(fileURLWithPath: copy)) }
    }
}
