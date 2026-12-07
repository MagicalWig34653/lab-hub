import XCTVapor
import Fluent
import SQLKit
@testable import HubCore
@testable import HubKit
@testable import HubModuleDMS

// WP-PA4: Miniaturen (Job `dms.thumbnail`, Rolle `thumbnail`). Nur synthetische Dateien.
//  - AK-PA4-1: Worker erzeugt die Rolle `thumbnail` mit Quota und Zeitlimit (Testengine, Zeitlimit mit echtem Prozess, Quota, Fehlerfälle).
//  - AK-PA4-2: Nachlauf für den Bestand (`App dms-thumbnails`), fortsetzbar nach Abbruch, zwei Läufe gleichzeitig ohne Doppel-Job.
//  - AK-PA4-3: Auslieferung nur mit Leserecht im eigenen Mandanten; Liste und Suche melden `has_thumbnail`.
//  - E2E mit echtem `pdftoppm` (Worker-Image; fehlt das Werkzeug, wird der Test sichtbar übersprungen).

/// Testengine: zählt Aufrufe und schreibt ein kleines JPEG-artiges Bild (nur die Bytes zählen für Quota und Auslieferung).
final class FakeThumbnailEngine: ThumbnailRendering, @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    var bytes = 64
    var calls: Int { lock.lock(); defer { lock.unlock() }; return n }

    func render(input: URL, mime: String, workDir: URL) async throws -> URL {
        let call = lock.withLock { n += 1; return n }
        let out = workDir.appendingPathComponent("thumb.jpg")
        try Data([0xFF, 0xD8, 0xFF, 0xE0] + Array(repeating: UInt8(call % 251), count: bytes) + Array(UUID().uuidString.utf8) + [0xFF, 0xD9]).write(to: out)
        return out
    }
}

class DMSThumbnailTestBase: DMSOCRTestBase {
    func thumbHandler(_ engine: any ThumbnailRendering, quotaBytes: Int64 = 1 << 40) -> JobHandler {
        DMSThumbnail.handler(engine: engine, tempRoot: NSTemporaryDirectory(), quotaBytes: quotaBytes) { s in try ObjectStoreConfig(kind: .db).makeStore(db: s) }
    }

    func thumbWorker(_ engine: any ThumbnailRendering, on app: Application? = nil, quotaBytes: Int64 = 1 << 40) -> JobWorker {
        JobWorker(db: (app ?? app1).db(.psql) as! any SQLDatabase, kinds: [DMSThumbnail.kind], handlers: [DMSThumbnail.kind: thumbHandler(engine, quotaBytes: quotaBytes)],
                  leaseSeconds: 30, pollInterval: .milliseconds(100), retryBackoffSeconds: 0, logger: Logger(label: "test.thumbnail"))
    }

    /// Lässt OCR (Testengine) laufen, bis alle Dokumente `done` sind; danach liegen die Miniatur-Jobs bereit.
    func runOCR(until docs: [String]) async throws {
        let worker = makeWorker(FakeOCREngine())
        let run = Task { await worker.run() }
        for d in docs { try await waitFor("ocr \(d)") { try await itemState(d) == "done" } }
        worker.requestShutdown(); await run.value
    }

    func thumbState(_ doc: String) async throws -> String {
        try await scalar("SELECT state AS v FROM dms_thumbnails WHERE document_id = '\(doc)'", as: String.self)
    }

    func thumbError(_ doc: String) async throws -> String {
        try await scalar("SELECT coalesce(error_code, '') AS v FROM dms_thumbnails WHERE document_id = '\(doc)'", as: String.self)
    }

    func thumbFiles(_ doc: String) async throws -> Int64 {
        try await count("dms_document_files", where: "document_id = '\(doc)' AND role = 'thumbnail'")
    }

    func runThumbs(_ engine: any ThumbnailRendering, quotaBytes: Int64 = 1 << 40, until cond: () async throws -> Bool) async throws {
        let w1 = thumbWorker(engine, quotaBytes: quotaBytes), w2 = thumbWorker(engine, on: app2, quotaBytes: quotaBytes)
        let r1 = Task { await w1.run() }, r2 = Task { await w2.run() }
        try await waitFor("thumbnail", cond)
        w1.requestShutdown(); w2.requestShutdown(); await r1.value; await r2.value
    }

    /// Gültiges einseitiges PDF ohne Schriften (ein gefülltes Rechteck), Querverweistabelle mit echten Offsets.
    func renderablePDF() -> Data {
        let content = "0.2 0.4 0.8 rg 60 600 400 160 re f 0 0 0 RG 4 w 60 200 m 480 200 l S"
        let objects = ["<< /Type /Catalog /Pages 2 0 R >>", "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
                       "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 595 842] /Contents 4 0 R /Resources << >> >>",
                       "<< /Length \(content.utf8.count) >>\nstream\n\(content)\nendstream"]
        var out = "%PDF-1.4\n", offsets: [Int] = []
        for (i, o) in objects.enumerated() { offsets.append(out.utf8.count); out += "\(i + 1) 0 obj\n\(o)\nendobj\n" }
        let xref = out.utf8.count
        out += "xref\n0 \(objects.count + 1)\n0000000000 65535 f \n" + offsets.map { String(format: "%010d 00000 n \n", $0) }.joined()
        out += "trailer\n<< /Size \(objects.count + 1) /Root 1 0 R >>\nstartxref\n\(xref)\n%%EOF\n"
        return Data(out.utf8)
    }
}

/// Testengine, die das Dokument mitten im Lauf entfernt (wie ein Purge zwischen Quelle lesen und Ergebnis eintragen).
final class DocumentGoneThumbnailEngine: ThumbnailRendering, @unchecked Sendable {
    let inner = FakeThumbnailEngine()
    let gone: @Sendable () async throws -> Void
    init(_ gone: @escaping @Sendable () async throws -> Void) { self.gone = gone }
    func render(input: URL, mime: String, workDir: URL) async throws -> URL {
        let out = try await inner.render(input: input, mime: mime, workDir: workDir)
        do { try await gone() } catch { XCTFail("Dokument entfernen: \(String(reflecting: error))") }
        return out
    }
}

extension DMSTestBase {
    /// Entfernt das Dokument samt Kindzeilen wie `DMSPurge.purge` (Löschprotokoll in derselben Transaktion, sonst sperrt der Trigger das Original),
    /// lässt aber die `files`-Zeilen stehen (der Test zählt sie).
    func removeDocumentRows(_ doc: String) async throws {
        try await app1.db(.psql).transaction { tx in
            let s = tx as! any SQLDatabase
            try await s.raw("""
                INSERT INTO dms_deletion_log (tenant_id, document_id, retention_until, original_sha256, original_size, file_count, purged_by)
                SELECT d.tenant_id, d.id, current_date, f.sha256, f.size_bytes, 1, (SELECT id FROM users LIMIT 1)
                FROM dms_documents d JOIN dms_document_files f ON f.document_id = d.id AND f.role = 'original' WHERE d.id = '\(unsafeRaw: doc)'
                """).run()
            try await s.raw("DELETE FROM dms_ingest_transitions WHERE ingest_item_id IN (SELECT id FROM dms_ingest_items WHERE document_id = '\(unsafeRaw: doc)')").run()
            for table in DMSPurge.childTables.dropFirst() { try await s.raw("DELETE FROM \(unsafeRaw: table) WHERE document_id = '\(unsafeRaw: doc)'").run() }
            try await s.raw("DELETE FROM dms_documents WHERE id = '\(unsafeRaw: doc)'").run()
        }
    }
}

final class DMSThumbnailWorkerTests: DMSThumbnailTestBase {

    /// Pflege 2A19ECDA: Ist das Dokument beim Abschluss weg, bleibt keine verwaiste `files`-Zeile der Miniatur zurück.
    func testPflege2A19ECDA_documentGoneAtThumbnailFinishLeavesNoOrphanFilesRow() async throws {
        let w = try await world()
        let docID = (try await newDoc(w.alice, w.tenantA, seed: "pflege-thumb-gone"))["id"] as! String
        try await runOCR(until: [docID])
        let files = try await count("files")
        let engine = DocumentGoneThumbnailEngine { [self] in try await removeDocumentRows(docID) }
        let worker = thumbWorker(engine)
        let run = Task { await worker.run() }
        try await waitFor("thumbnail job done") { try await count("jobs", where: "kind = '\(DMSThumbnail.kind)' AND state IN ('done', 'failed_permanent')") == 1 }
        worker.requestShutdown(); await run.value
        XCTAssertEqual(engine.inner.calls, 1)
        try await aEq(try await count("files"), files)
    }

    /// AK-PA4-1: OCR fertig -> Miniatur-Job in derselben Transaktion; zwei Worker auf zwei Instanzen erzeugen genau eine Datei (Rolle `thumbnail`).
    func testAKPA4_1_ocrDoneQueuesThumbnailAndTwoWorkersStoreExactlyOne() async throws {
        let w = try await world()
        let docID = (try await newDoc(w.alice, w.tenantA, seed: "pa4-chain"))["id"] as! String
        try await runOCR(until: [docID])
        try await aEq(try await thumbState(docID), "queued")
        try await aEq(try await count("jobs", where: "kind = '\(DMSThumbnail.kind)' AND state = 'queued'"), 1)
        let engine = FakeThumbnailEngine()
        try await runThumbs(engine) { try await thumbState(docID) == "done" }
        try await aEq(try await thumbFiles(docID), 1)
        XCTAssertEqual(engine.calls, 1)
        try await aEq(try await count("jobs", where: "kind = '\(DMSThumbnail.kind)' AND state = 'done'"), 1)
        let file = try await raw(app2, .GET, base(w.tenantA) + "/documents/\(docID)/file?role=thumbnail&disposition=inline", token: w.alice.token)
        XCTAssertEqual(file.status, .ok)
        XCTAssertEqual(file.headers.contentType?.serialize(), "image/jpeg")
        XCTAssertEqual(Array(file.body.prefix(2)), [0xFF, 0xD8])
        // Wiederholter Job (z. B. abgelaufene Lease): nichts Neues
        try await JobService(app1.db(.psql) as! any SQLDatabase).enqueue(kind: DMSThumbnail.kind, payload: "{\"document_id\":\"\(docID)\",\"tenant_id\":\"\(w.tenantA)\"}")
        try await runThumbs(engine) { try await count("jobs", where: "kind = '\(DMSThumbnail.kind)' AND state = 'done'") == 2 }
        XCTAssertEqual(engine.calls, 1)
        try await aEq(try await thumbFiles(docID), 1)
    }

    /// AK-PA4-1 Zeitlimit: echter Prozess, der nie endet; nach dem Limit wird er beendet, die Miniatur gilt als dauerhaft gescheitert, keine Datei.
    func testAKPA4_1_timeoutKillsToolAndFailsPermanently() async throws {
        let w = try await world()
        let docID = (try await newDoc(w.alice, w.tenantA, seed: "pa4-timeout"))["id"] as! String
        try await runOCR(until: [docID])
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lh-pa4-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let tool = dir.appendingPathComponent("slow-render")
        try Data("#!/bin/sh\nsleep 120\n".utf8).write(to: tool)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tool.path)
        var config = ThumbnailConfig()
        config.tool = tool.path
        config.timeoutSeconds = 1
        let started = Date()
        try await runThumbs(ThumbnailToolEngine(config: config)) { try await thumbState(docID) == "failed" }
        XCTAssertLessThan(Date().timeIntervalSince(started), 30, "Zeitlimit greift nicht")
        try await aEq(try await thumbError(docID), "thumbnail_timeout")
        try await aEq(try await thumbFiles(docID), 0)
        try await aEq(try await count("jobs", where: "kind = '\(DMSThumbnail.kind)' AND state = 'failed_permanent'"), 1)
    }

    /// AK-PA4-1 Quota: die Miniatur zählt wie jede Datei; bei Überschreitung keine `files`-Zeile, Zustand `failed` mit `storage_quota_exceeded`.
    func testAKPA4_1_quotaExceededStoresNothing() async throws {
        let w = try await world()
        let docID = (try await newDoc(w.alice, w.tenantA, seed: "pa4-quota"))["id"] as! String
        try await runOCR(until: [docID])
        let files = try await count("files")
        let used = try await scalar("SELECT COALESCE(sum(size_bytes),0)::bigint AS v FROM files WHERE tenant_id = '\(w.tenantA)'", as: Int64.self)
        try await runThumbs(FakeThumbnailEngine(), quotaBytes: used) { try await thumbState(docID) == "failed" }
        try await aEq(try await thumbError(docID), "storage_quota_exceeded")
        try await aEq(try await count("files"), files)
        try await aEq(try await thumbFiles(docID), 0)
    }

    /// AK-PA4-1 Fehlerfall: Werkzeugfehler (dauerhaft) -> `failed`; vorübergehender Fehler wird wiederholt; Quelle ohne PDF -> `unsupported` ohne Fehler.
    func testAKPA4_1_toolErrorsAndUnsupportedSource() async throws {
        let w = try await world()
        let broken = (try await newDoc(w.alice, w.tenantA, seed: "pa4-broken"))["id"] as! String
        let flaky = (try await newDoc(w.alice, w.tenantA, seed: "pa4-flaky"))["id"] as! String
        try await runOCR(until: [broken, flaky])
        // Ohne Archivfassung rendert die Miniatur aus dem Original, dessen Inhalt den Seed trägt
        try await db.raw("DELETE FROM dms_document_files WHERE role = 'archive'").run()
        // Dokument-abhängiges Verhalten über den Eingang: das kaputte Dokument wirft immer dauerhaft, das wackelige einmal vorübergehend
        let flakyOnce = UnsafeSendableBox(true)
        let lookup = ThumbnailFailureByInput(permanentFor: "pa4-broken", transientOnceFor: "pa4-flaky", once: flakyOnce)
        try await runThumbs(lookup) {
            let b = try await thumbState(broken), f = try await thumbState(flaky)
            return b == "failed" && f == "done"
        }
        try await aEq(try await thumbError(broken), "thumbnail_failed")
        try await aEq(try await thumbFiles(broken), 0)
        try await aEq(try await thumbFiles(flaky), 1)

        // Bild ohne Archivfassung (OCR aus): keine Miniatur möglich, kein Fehler
        let img = try await upload(w.alice, w.tenantA, png("pa4-bild"))
        let imgID = img.json["id"] as! String
        try await db.raw("INSERT INTO dms_thumbnails (tenant_id, document_id, state) VALUES ('\(unsafeRaw: w.tenantA)', '\(unsafeRaw: imgID)', 'queued')").run()
        try await JobService(app1.db(.psql) as! any SQLDatabase).enqueue(kind: DMSThumbnail.kind, payload: "{\"document_id\":\"\(imgID)\",\"tenant_id\":\"\(w.tenantA)\"}")
        try await runThumbs(FakeThumbnailEngine()) { try await thumbState(imgID) == "unsupported" }
        try await aEq(try await thumbFiles(imgID), 0)
    }
}

/// Engine für den Fehlerfall: erkennt das Dokument am Inhalt (synthetischer Seed im PDF).
struct ThumbnailFailureByInput: ThumbnailRendering {
    let permanentFor: String, transientOnceFor: String
    let once: UnsafeSendableBox<Bool>
    func render(input: URL, mime: String, workDir: URL) async throws -> URL {
        let text = String(decoding: try Data(contentsOf: input), as: UTF8.self)
        if text.contains(permanentFor) { throw ThumbnailFailure(code: "thumbnail_failed", permanent: true) }
        if text.contains(transientOnceFor), once.value { once.value = false; throw ThumbnailFailure(code: "thumbnail_tool_unavailable", permanent: false) }
        return try await FakeThumbnailEngine().render(input: input, mime: mime, workDir: workDir)
    }
}

final class DMSThumbnailBackfillTests: DMSThumbnailTestBase {
    /// Bestand ohne OCR-Lauf (wie nach einem Import vor PA4): keine Zeilen in `dms_thumbnails`.
    private func stock(_ w: World, _ n: Int) async throws -> [String] {
        var ids: [String] = []
        for i in 0..<n { ids.append((try await newDoc(w.alice, w.tenantA, seed: "pa4-stock-\(i)"))["id"] as! String) }
        return ids
    }

    /// AK-PA4-2: Abbruch nach dem ersten Teil (Limit), Wiederaufnahme auf der anderen Instanz holt genau den Rest; ein dritter Lauf tut nichts.
    func testAKPA4_2_backfillResumesAfterAbortWithoutDuplicates() async throws {
        let w = try await world()
        let ids = try await stock(w, 5)
        let trashed = (try await newDoc(w.alice, w.tenantA, seed: "pa4-papierkorb"))["id"] as! String
        try await db.raw("UPDATE dms_documents SET trashed_at = now(), trash_reason = 'Test' WHERE id = '\(unsafeRaw: trashed)'").run()
        try await aEq(try await count("dms_thumbnails"), 0)

        let first = try await DMSThumbnail.backfill(batchSize: 2, limit: 2, on: app1.db(.psql))
        XCTAssertEqual(first, 2)
        let second = try await DMSThumbnail.backfill(batchSize: 2, on: app2.db(.psql))
        XCTAssertEqual(second, 3)
        let third = try await DMSThumbnail.backfill(batchSize: 2, on: app1.db(.psql))
        XCTAssertEqual(third, 0)
        try await aEq(try await count("dms_thumbnails", where: "state = 'queued'"), 5)
        try await aEq(try await count("jobs", where: "kind = '\(DMSThumbnail.kind)'"), 5)
        try await aEq(try await count("dms_thumbnails", where: "document_id = '\(trashed)'"), 0)

        // Jobs abarbeiten; ein gescheitertes Dokument kommt nur mit `retryFailed` erneut in die Warteschlange
        try await runThumbs(FakeThumbnailEngine()) { try await count("dms_thumbnails", where: "state = 'done'") == 5 }
        try await db.raw("UPDATE dms_thumbnails SET state = 'failed', error_code = 'storage_quota_exceeded' WHERE document_id = '\(unsafeRaw: ids[0])'").run()
        try await db.raw("DELETE FROM dms_document_files WHERE document_id = '\(unsafeRaw: ids[0])' AND role = 'thumbnail'").run()
        let none = try await DMSThumbnail.backfill(batchSize: 10, on: app1.db(.psql))
        XCTAssertEqual(none, 0)
        let retried = try await DMSThumbnail.backfill(batchSize: 10, retryFailed: true, on: app1.db(.psql))
        XCTAssertEqual(retried, 1)
        try await runThumbs(FakeThumbnailEngine()) { try await thumbState(ids[0]) == "done" }
        try await aEq(try await thumbFiles(ids[0]), 1)
    }

    /// AK-PA4-2 (zwei Instanzen): zwei gleichzeitige Nachläufe legen jeden Job genau einmal an.
    func testAKPA4_2_concurrentBackfillsQueueEachDocumentOnce() async throws {
        let w = try await world()
        _ = try await stock(w, 12)
        async let a = DMSThumbnail.backfill(batchSize: 3, on: app1.db(.psql))
        async let b = DMSThumbnail.backfill(batchSize: 3, on: app2.db(.psql))
        let (na, nb) = try await (a, b)
        XCTAssertEqual(na + nb, 12)
        try await aEq(try await count("jobs", where: "kind = '\(DMSThumbnail.kind)'"), 12)
        try await aEq(try await count("dms_thumbnails"), 12)
    }

    /// Der Befehl `App dms-thumbnails` ist registriert (Doku: docs/MODUL-DMS.md, README).
    func testBackfillCommandIsRegistered() {
        XCTAssertNotNil(app1.asyncCommands.commands["dms-thumbnails"])
    }
}

final class DMSThumbnailRouteTests: DMSThumbnailTestBase {
    /// AK-PA4-3: Auslieferung mit Leserecht (auch ohne `download_original`), ohne Recht 403, fremder Mandant 404; Liste und Suche melden `has_thumbnail`.
    func testAKPA4_3_thumbnailOnlyWithReadRightInOwnTenant() async throws {
        let w = try await world()
        let docID = (try await newDoc(w.alice, w.tenantA, seed: "pa4-rechte", query: "title=Miniaturprobe"))["id"] as! String
        let other = (try await newDoc(w.alice, w.tenantA, seed: "pa4-ohne"))["id"] as! String
        try await runOCR(until: [docID, other])
        try await db.raw("DELETE FROM jobs WHERE kind = '\(unsafeRaw: DMSThumbnail.kind)' AND payload::jsonb->>'document_id' ILIKE '\(unsafeRaw: other)'").run()
        try await db.raw("DELETE FROM dms_thumbnails WHERE document_id = '\(unsafeRaw: other)'").run()
        try await runThumbs(FakeThumbnailEngine()) { try await thumbState(docID) == "done" }
        let path = "/documents/\(docID)/file?role=thumbnail&disposition=inline"

        let advisor = try await addUser("tax_advisor", handle: "stefan", tenant: w.tenantA, by: w.alice)
        let allowed = try await raw(app1, .GET, base(w.tenantA) + path, token: advisor.token)
        XCTAssertEqual(allowed.status, .ok)
        let viewer = try await addUser("customer_viewer", handle: "vera", tenant: w.tenantA, by: w.alice)
        let denied = try await raw(app2, .GET, base(w.tenantA) + path, token: viewer.token)
        XCTAssertEqual(denied.status, .forbidden)
        XCTAssertEqual(denied.problemCode, "forbidden")

        let tenantB = (try await call(app1, .POST, "api/v1/tenants", json: ["name": "Fremd"], token: w.alice.token)).json["id"] as! String
        let carol = try await addUser("owner", handle: "carol", tenant: tenantB, by: w.alice)
        try await setModule(tenantB, true, by: carol)
        let foreign = try await raw(app1, .GET, base(tenantB) + path, token: carol.token)
        XCTAssertEqual(foreign.status, .notFound)
        XCTAssertFalse(foreign.body.starts(with: [0xFF, 0xD8]))

        let list = try await call(app1, .GET, base(w.tenantA) + "/documents", token: w.alice.token)
        let byID = Dictionary(uniqueKeysWithValues: items(list).map { (($0["id"] as! String).lowercased(), $0) })
        XCTAssertEqual(byID[docID.lowercased()]?["has_thumbnail"] as? Bool, true)
        XCTAssertEqual(byID[other.lowercased()]?["has_thumbnail"] as? Bool, false)
        let search = try await call(app2, .GET, base(w.tenantA) + "/search?q=4711", token: w.alice.token)
        let hit = try XCTUnwrap(items(search).first { ($0["id"] as? String)?.lowercased() == docID.lowercased() }, "\(search.json)")
        XCTAssertEqual(hit["has_thumbnail"] as? Bool, true)
        let single = try await call(app1, .GET, base(w.tenantA) + "/documents/\(docID)", token: w.alice.token)
        XCTAssertEqual(single.json["has_thumbnail"] as? Bool, true)
    }
}

/// E2E mit echtem `pdftoppm` (Worker-Image): Upload -> OCR (Testengine) -> Miniatur -> Auslieferung als JPEG.
final class DMSThumbnailToolTests: DMSThumbnailTestBase {
    func testAKPA4_1_realPdftoppmRendersFirstPage() async throws {
        let probe = try await ToolProcess.run("pdftoppm", ["-v"], workDir: URL(fileURLWithPath: NSTemporaryDirectory()), timeout: 10)
        guard probe.stderr.contains("pdftoppm") || probe.stdout.contains("pdftoppm") else {
            throw XCTSkip("Miniatur-E2E übersprungen: pdftoppm nicht installiert (läuft im Worker-Image, scripts/ci-backend.sh)")
        }
        let w = try await world()
        let up = try await upload(w.alice, w.tenantA, renderablePDF())
        XCTAssertEqual(up.status, .created, "\(up.json)")
        let docID = up.json["id"] as! String
        // OCR-Testengine liefert eine nicht darstellbare Archivfassung; ohne Archiv rendert die Miniatur aus dem Original
        try await runOCR(until: [docID])
        try await db.raw("DELETE FROM dms_document_files WHERE document_id = '\(unsafeRaw: docID)' AND role = 'archive'").run()
        try await runThumbs(ThumbnailToolEngine(config: ThumbnailConfig())) { ["done", "failed"].contains(try await thumbState(docID)) }
        let err = try await thumbError(docID)
        try await aEq(try await thumbState(docID), "done", "Fehler: \(err)")
        let file = try await raw(app1, .GET, base(w.tenantA) + "/documents/\(docID)/file?role=thumbnail&disposition=inline", token: w.alice.token)
        XCTAssertEqual(file.status, .ok)
        XCTAssertEqual(file.headers.contentType?.serialize(), "image/jpeg")
        XCTAssertEqual(Array(file.body.prefix(3)), [0xFF, 0xD8, 0xFF])
        XCTAssertGreaterThan(file.body.count, 500)
        XCTAssertLessThan(file.body.count, ThumbnailConfig().maxBytes)
    }
}
