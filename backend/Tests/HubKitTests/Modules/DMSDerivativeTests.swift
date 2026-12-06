import XCTVapor
import SQLKit
@testable import HubCore
@testable import HubKit
@testable import HubModuleDMS

// WP-AB3: Abgeleitete Fassungen (Anmerkungen) hochladen. Nur synthetische Dateien.
//  - AK-AB3-1: Upload einer abgeleiteten Datei, das Original bleibt unverändert.
//  - AK-AB3-2: Quota, Audit und Löschkonzept erfassen die Fassungen.
// Läuft gegen zwei echte App-Instanzen und Postgres (HTTP bis zur Datenbank).

private extension DMSTestBase {
    func addDerivative(_ s: TestSession, _ tenant: String, _ doc: String, _ data: Data, key: String = UUID().uuidString,
                       query: String = "", via: Application? = nil) async throws -> Raw {
        try await raw(via ?? app1, .POST, base(tenant) + "/documents/\(doc)/derivatives" + (query.isEmpty ? "" : "?" + query), body: data, token: s.token,
                      headers: ["Content-Type": "application/octet-stream", "Idempotency-Key": key])
    }
    func download(_ s: TestSession, _ tenant: String, _ doc: String, _ query: String, via: Application? = nil) async throws -> Raw {
        try await raw(via ?? app1, .GET, base(tenant) + "/documents/\(doc)/file?" + query, token: s.token)
    }
    func derivatives(_ r: Raw) -> [[String: Any]] {
        (r.json["files"] as? [[String: Any]] ?? []).filter { $0["role"] as? String == "derivative" }
    }
    func originalRow(_ doc: String) async throws -> String {
        try await scalar("""
            SELECT (f.id::text || ' ' || f.file_id::text || ' ' || f.sha256 || ' ' || f.size_bytes::text || ' ' || d.rev::text || ' ' || d.title) AS v
            FROM dms_document_files f JOIN dms_documents d ON d.id = f.document_id WHERE f.document_id = '\(doc)' AND f.role = 'original'
            """, as: String.self)
    }
}

final class DMSDerivativeTests: DMSRevisionTestBase {
    func testAKAB3_1_uploadAddsDerivativeAndLeavesOriginalUnchanged() async throws {
        let w = try await world()
        let id = try await newDoc(w.alice, w.tenantA, seed: "ab3")["id"] as! String
        let before = try await originalRow(id)
        let first = pdf("ab3 annotiert 1"), second = png("ab3 annotiert 2")

        let r1 = try await addDerivative(w.alice, w.tenantA, id, first, query: "filename=markiert.pdf")
        XCTAssertEqual(r1.status, .created, "\(r1.json)")
        let r2 = try await addDerivative(w.alice, w.tenantA, id, second, via: app2)
        XCTAssertEqual(r2.status, .created, "\(r2.json)")

        let list = derivatives(r2)
        XCTAssertEqual(list.count, 2)
        XCTAssertEqual(list.map { $0["sha256"] as? String }, [hex(first), hex(second)])
        XCTAssertEqual(list.first?["original_name"] as? String, "markiert.pdf")
        XCTAssertNotNil(list.first?["created_at"] as? String)

        // Jede Fassung ist gezielt abrufbar; das Original liefert dieselben Bytes wie vorher.
        for (entry, data) in zip(list, [first, second]) {
            let got = try await download(w.alice, w.tenantA, id, "role=derivative&file_id=\(entry["id"] as? String ?? "")", via: app2)
            XCTAssertEqual(got.status, .ok); XCTAssertEqual(got.body, data)
        }
        let original = try await download(w.alice, w.tenantA, id, "role=original")
        XCTAssertEqual(original.body, pdf("ab3"))
        try await aEq(try await originalRow(id), before)

        // WP-AB2: der Änderungs-Feed meldet das Dokument mit den neuen Dateien
        let feed = try await raw(app1, .GET, base(w.tenantA) + "/sync/changes", token: w.alice.token)
        XCTAssertTrue(String(decoding: feed.body, as: UTF8.self).contains(hex(second)))

        // Eine Datei-ID eines anderen Dokuments oder einer anderen Rolle liefert 404
        let other = try await newDoc(w.alice, w.tenantA, seed: "ab3-other")["id"] as! String
        let fid = list.first?["id"] as? String ?? ""
        try await aEq(try await download(w.alice, w.tenantA, other, "role=derivative&file_id=\(fid)").status, .notFound)
        try await aEq(try await download(w.alice, w.tenantA, id, "role=original&file_id=\(fid)").status, .notFound)
        try await aEq(try await download(w.alice, w.tenantA, id, "role=derivative&file_id=nope").status, .unprocessableEntity)
    }

    func testAKAB3_1_idempotentAcrossInstancesAndInputChecks() async throws {
        let w = try await world()
        let id = try await newDoc(w.alice, w.tenantA, seed: "ab3-idem")["id"] as! String
        let other = try await newDoc(w.alice, w.tenantA, seed: "ab3-idem2")["id"] as! String
        let data = pdf("ab3 idem annotiert"), key = UUID().uuidString

        let results = try await parallel(4) { i in try await self.addDerivative(w.alice, w.tenantA, id, data, key: key, via: i % 2 == 0 ? self.app1 : self.app2) }
        XCTAssertEqual(results.map(\.status), Array(repeating: .created, count: 4))
        try await aEq(try await count("dms_document_files", where: "document_id = '\(id)' AND role = 'derivative'"), 1)
        try await aEq(try await auditCount("dms.document.derivative_added", tenant: w.tenantA), 1)

        let reused = try await addDerivative(w.alice, w.tenantA, other, data, key: key)
        XCTAssertEqual(reused.problemCode, "idempotency_key_reused")
        let noKey = try await raw(app1, .POST, base(w.tenantA) + "/documents/\(id)/derivatives", body: data, token: w.alice.token)
        XCTAssertEqual(noKey.problemCode, "idempotency_key_required")
        try await aEq(try await addDerivative(w.alice, w.tenantA, id, Data("nur text, kein Bild".utf8)).status, .unsupportedMediaType)
        try await aEq(try await addDerivative(w.alice, w.tenantA, id, pdf("gross", padding: Int(Self.uploadLimit))).status, .payloadTooLarge)

        // Unbekanntes Dokument: 404, der schon gespeicherte Blob wird verworfen
        let orphan = pdf("ab3 verwaist")
        try await aEq(try await addDerivative(w.alice, w.tenantA, UUID().uuidString, orphan).status, .notFound)
        try await aEq(try await objectCount(hex(orphan)), 0)

        try await trash(w, id)
        let trashed = try await addDerivative(w.alice, w.tenantA, id, orphan)
        XCTAssertEqual(trashed.status, .conflict); XCTAssertEqual(trashed.problemCode, "document_trashed")
        try await aEq(try await objectCount(hex(orphan)), 0)
    }

    func testAKAB3_1_permissionAndTenantIsolation() async throws {
        let w = try await world()
        let id = try await newDoc(w.alice, w.tenantA, seed: "ab3-perm")["id"] as! String
        let advisor = try await addUser("tax_advisor", handle: "tina", tenant: w.tenantA, by: w.alice)
        try await aEq(try await addDerivative(advisor, w.tenantA, id, pdf("nein")).status, .forbidden)
        let member = try await addUser("member", handle: "mona", tenant: w.tenantA, by: w.alice)
        try await aEq(try await addDerivative(member, w.tenantA, id, pdf("ja")).status, .created)

        let created = try await call(app1, .POST, "api/v1/tenants", json: ["name": "Zweiter Mandant"], token: w.alice.token)
        XCTAssertEqual(created.status, .created, "\(created.json)")
        let tenantB = created.json["id"] as? String ?? ""
        try await setModule(tenantB, true, by: w.alice)
        try await aEq(try await addDerivative(w.alice, tenantB, id, pdf("fremd")).status, .notFound)
        try await aEq(try await count("dms_document_files", where: "document_id = '\(id)' AND role = 'derivative'"), 1)
    }

    func testAKAB3_2_auditAndPurgeCoverDerivatives() async throws {
        let w = try await world()
        let id = try await oldDoc(w, seed: "ab3-purge")
        let data = pdf("ab3 purge annotiert")
        try await aEq(try await addDerivative(w.alice, w.tenantA, id, data).status, .created)
        try await aEq(try await count("audit_log", where: "action = 'dms.document.derivative_added' AND subject_id = '\(id)' AND tenant_id = '\(w.tenantA)'"), 1)
        try await aEq(try await objectCount(hex(data)) > 0, true)

        try await trash(w, id)
        let purged = try await purge(w, id)
        XCTAssertEqual(purged.status, .ok, "\(purged.json)")
        XCTAssertEqual(purged.json["files_removed"] as? Int, 2)
        XCTAssertEqual(purged.json["blobs_removed"] as? Int, 2)
        try await aEq(try await count("dms_document_files", where: "document_id = '\(id)'"), 0)
        try await aEq(try await count("files", where: "sha256 = '\(hex(data))'"), 0)
        try await aEq(try await objectCount(hex(data)), 0)
        try await aEq(try await scalar("SELECT file_count::bigint AS v FROM dms_deletion_log WHERE document_id = '\(id)'", as: Int64.self), 2)
    }
}

/// AK-AB3-2: Fassungen zählen in die Speicherquota des Mandanten.
final class DMSDerivativeQuotaTests: DMSTestBase {
    static let quota: Int64 = 5000
    override var testModules: [any HubModule] {
        [DMSModule(objectStore: ObjectStoreConfig(kind: .db), maxUploadBytes: Self.uploadLimit, tenantQuotaBytes: Self.quota)]
    }

    func testAKAB3_2_derivativesCountTowardsTenantQuota() async throws {
        let w = try await world()
        let id = try await newDoc(w.alice, w.tenantA, seed: "ab3-quota")["id"] as! String
        // parallel auf zwei Instanzen: je 2000 Byte, nur zwei passen unter 5000
        let results = try await parallel(4) { i in
            try await self.addDerivative(w.alice, w.tenantA, id, self.pdf("q\(i)", padding: 1900), via: i % 2 == 0 ? self.app1 : self.app2)
        }
        XCTAssertEqual(results.filter { $0.status == .created }.count, 2, "\(results.map(\.status))")
        XCTAssertEqual(results.compactMap(\.problemCode), ["storage_quota_exceeded", "storage_quota_exceeded"])
        let used = try await scalar("SELECT coalesce(sum(size_bytes), 0)::bigint AS v FROM files WHERE tenant_id = '\(w.tenantA)'", as: Int64.self)
        XCTAssertLessThanOrEqual(used, Self.quota)
        try await aEq(try await count("dms_document_files", where: "role = 'derivative'"), 2)
        // und sie verbrauchen die Quota auch für neue Dokumente
        let more = try await upload(w.alice, w.tenantA, pdf("voll", padding: 1900))
        XCTAssertEqual(more.problemCode, "storage_quota_exceeded")
    }
}
