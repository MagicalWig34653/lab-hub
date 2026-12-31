import XCTVapor
import Fluent
import SQLKit
@testable import HubCore
@testable import HubKit
@testable import HubModuleDMS

/// Card E48E431C: working with several thousand documents after an import. Synthetic data only.
final class DMSDocumentListTests: DMSImportTestBase {

    /// Rows without files: enough for list, selection and bulk edit.
    private func seed(_ n: Int, tenant: String, title: String) async throws {
        try await db.raw("""
            INSERT INTO dms_documents (tenant_id, title, created_at) SELECT '\(unsafeRaw: tenant)', '\(unsafeRaw: title) ' || g, now() - make_interval(secs => g) FROM generate_series(1, \(unsafeRaw: "\(n)")) g
            """).run()
    }

    // MARK: 1 Select everything, work in blocks

    /// The selection route returns every match with its rev, however many there are, for the same filters as the search.
    func testE48_1_selectionReturnsEveryMatch() async throws {
        let w = try await world()
        let a = base(w.tenantA), t = w.alice.token
        try await seed(450, tenant: w.tenantA, title: "Stromrechnung")
        try await seed(30, tenant: w.tenantA, title: "Mietvertrag")
        let all = try await call(app2, .GET, a + "/search/selection", token: t)
        XCTAssertEqual(all.status, .ok, "\(all.json)")
        XCTAssertEqual(items(all).count, 480)
        XCTAssertEqual(Set(items(all).compactMap { $0["id"] as? String }).count, 480)
        XCTAssertEqual(items(all).first?["rev"] as? Int, 1)
        let some = try await call(app1, .GET, a + "/search/selection?q=Mietvertrag&fuzzy=false", token: t)
        XCTAssertEqual(items(some).count, 30)
        XCTAssertTrue((items(some).first?["title"] as? String ?? "").hasPrefix("Mietvertrag"))

        let other = (try await call(app1, .POST, "api/v1/tenants", json: ["name": "Fremd"], token: t)).json["id"] as! String
        _ = try await call(app1, .PUT, "api/v1/tenants/\(other)/modules/dms", json: ["enabled": true], token: t)
        let foreign = try await call(app1, .GET, base(other) + "/search/selection", token: t)
        XCTAssertTrue(items(foreign).isEmpty, "never documents of another tenant")
        let anonymous = try await call(app1, .GET, a + "/search/selection")
        XCTAssertEqual(anonymous.status, .unauthorized)
    }

    /// One request carries at most 200 documents (a block); the refusal names that number instead of a bare "invalid".
    func testE48_1_blockLimitIsNamed() async throws {
        let w = try await world()
        let targets = (0..<201).map { _ in ["id": UUID().uuidString, "rev": 1] as [String: Any] }
        for (path, extra) in [("bulk", ["remove_tag_ids": [UUID().uuidString]] as [String: Any]), ("bulk-trash", ["reason": "Test"])] {
            let r = try await call(app1, .POST, base(w.tenantA) + "/documents/\(path)", json: extra.merging(["documents": targets]) { a, _ in a }, token: w.alice.token)
            XCTAssertEqual(r.status, .unprocessableEntity)
            let e = (r.json["errors"] as? [[String: Any]])?.first
            XCTAssertEqual(e?["field"] as? String, "documents"); XCTAssertEqual(e?["code"] as? String, "too_many")
            XCTAssertEqual(e?["max"] as? Int, 200, "\(r.json)")
        }
    }

    // MARK: 4 Thumbnail, extraction and status of imported documents

    private func document(_ w: World, paperless pk: Int) async throws -> [String: Any] {
        let id = try await scalar("SELECT document_id::text AS v FROM dms_ingest_items WHERE origin_ref = 'paperless:\(pk)'", as: String.self)
        return try await call(app1, .GET, base(w.tenantA) + "/documents/\(id)", token: w.alice.token).json
    }

    private let wrongStatus = """
        source = 'import' AND asn IS NULL AND status <> CASE WHEN EXISTS (SELECT 1 FROM dms_suggestions g WHERE g.document_id = dms_documents.id AND g.state = 'open') THEN 'needs_review' ELSE 'archived' END
        """

    func testE48_4_importQueuesThumbnailExtractsAndNeedsNoReview() async throws {
        let w = try await world()
        try install(tenant: w.tenantA)
        _ = try await runAndReport(w, mode: "import")
        try await aEq(try await count("dms_thumbnails", where: "state = 'queued'"), 10)
        try await aEq(try await count("jobs", where: "kind = 'dms.thumbnail'"), 10)
        try await aEq(try await count("dms_extractions"), 9, "every document with text")
        try await aEq(try await count("dms_documents", where: wrongStatus), 0)
        try await aEq(try await count("dms_documents", where: "asn IS NULL AND status = 'archived'") > 0, true)
        try await aEq(try await count("dms_import_items", where: "kind = 'document' AND follow_up_state <> 'done'"), 0)
    }

    /// An open suggestion makes an imported document "to be reviewed"; deciding the last one files it.
    func testE48_4_openSuggestionDecidesTheStatus() async throws {
        let w = try await world()
        try install(tenant: w.tenantA)
        _ = try await runAndReport(w, mode: "import")
        try await db.raw("UPDATE dms_suggestions SET state = 'rejected', decided_at = now() WHERE state = 'open'").run()
        let doc = try await scalar("SELECT id::text AS v FROM dms_documents WHERE asn IS NULL ORDER BY title LIMIT 1", as: String.self)
        let tag = try await scalar("SELECT id::text AS v FROM dms_tags ORDER BY name LIMIT 1", as: String.self)
        let user = try await scalar("SELECT created_by::text AS v FROM dms_documents WHERE id = '\(doc)'", as: String.self)
        func status() async throws -> String { try await scalar("SELECT status AS v FROM dms_documents WHERE id = '\(doc)'", as: String.self) }
        for decision in ["reject", "accept"] {
            let s = try await DMSSuggestions.createAI(document: UUID(uuidString: doc)!, kind: decision == "reject" ? "tag" : "title", value: decision == "reject" ? ["tag_id": tag] : ["title": "Neuer Titel"],
                                                      reason: "Test", confidence: 0.5, tenant: UUID(uuidString: w.tenantA)!, actor: UUID(uuidString: user)!, requestID: "t", on: app1.db(.psql))
            try await aEq(try await status(), "needs_review", decision)
            let r = try await call(app2, .POST, base(w.tenantA) + "/suggestions/\(s.id)/\(decision)", token: w.alice.token)
            XCTAssertEqual(r.status, .ok, "\(r.json)")
            try await aEq(try await status(), "archived", decision)
        }
    }

    /// Documents imported by an older version catch up from the worker's idle step, once, also with two workers; whoever changed a document keeps its status.
    func testE48_4_existingImportsCatchUpOnce() async throws {
        let w = try await world()
        try install(tenant: w.tenantA)
        _ = try await runAndReport(w, mode: "import")
        // the state an older version left behind
        for sql in ["DELETE FROM jobs WHERE kind = 'dms.thumbnail'", "DELETE FROM dms_thumbnails", "DELETE FROM dms_suggestions", "DELETE FROM dms_extractions",
                    "UPDATE dms_documents SET status = 'needs_review' WHERE asn IS NULL", "UPDATE dms_import_items SET follow_up_state = 'pending', follow_up_attempts = 0"] {
            try await db.raw("\(unsafeRaw: sql)").run()
        }
        let changed = try await scalar("SELECT id::text AS v FROM dms_documents WHERE asn IS NULL ORDER BY title DESC LIMIT 1", as: String.self)
        try await db.raw("UPDATE dms_documents SET rev = 2 WHERE id = '\(unsafeRaw: changed)'").run()

        let sweep = try XCTUnwrap(DMSModule(objectStore: ObjectStoreConfig(kind: .db), environment: [:]).jobSweeps(environment: [:])[DMSImport.kind])
        let one = app1.db(.psql) as! any SQLDatabase, two = app2.db(.psql) as! any SQLDatabase
        async let a: Void = sweep(one)
        async let b: Void = sweep(two)
        _ = try await (a, b)
        try await sweep(one)

        try await aEq(try await count("dms_thumbnails"), 10)
        try await aEq(try await count("jobs", where: "kind = 'dms.thumbnail'"), 10, "each document exactly once")
        try await aEq(try await count("dms_extractions", where: "runs = 1"), 9)
        try await aEq(try await count("dms_import_items", where: "kind = 'document' AND follow_up_state = 'done'"), 10)
        try await aEq(try await count("dms_documents", where: "\(wrongStatus) AND id <> '\(changed)'"), 0)
        try await aEq(try await scalar("SELECT status AS v FROM dms_documents WHERE id = '\(changed)'", as: String.self), "needs_review")
        try await aEq(try await count("dms_documents", where: "id <> '\(changed)' AND rev <> 1"), 0, "catching up is no change by a person")
    }

    // MARK: 5 Origin

    func testE48_5_originOfImportAndUpload() async throws {
        let w = try await world()
        try install(tenant: w.tenantA)
        _ = try await runAndReport(w, mode: "import")
        let imported = try await document(w, paperless: 101)["origin"] as? [String: Any]
        XCTAssertEqual(imported?["kind"] as? String, "import")
        XCTAssertEqual(imported?["paperless_id"] as? Int, 101)
        XCTAssertNotNil(imported?["at"] as? String)

        let up = try await newDoc(w.alice, w.tenantA, seed: "origin", query: "?filename=Beleg.pdf")
        let id = up["id"] as! String
        let origin = try await call(app2, .GET, base(w.tenantA) + "/documents/\(id)", token: w.alice.token).json["origin"] as? [String: Any]
        XCTAssertEqual(origin?["kind"] as? String, "upload")
        XCTAssertEqual(origin?["file_name"] as? String, "Beleg.pdf")
        let uploader = try await scalar("SELECT display_name AS v FROM users WHERE id = (SELECT created_by FROM dms_documents WHERE id = '\(id)')", as: String.self)
        XCTAssertEqual(origin?["by"] as? String, uploader)
        XCTAssertNil(origin?["mail_from"]); XCTAssertNil(origin?["paperless_id"])
    }

    /// Mail: sender, subject and date for the mail and its attachment. Mails stored before the columns existed get both from the stored text.
    func testE48_5_originOfMailAlsoForExistingMails() async throws {
        let w = try await world()
        let r = try await call(app1, .POST, base(w.tenantA) + "/sources", json: ["kind": "folder", "name": "Mail", "config": ["path": "scan"]], token: w.alice.token)
        let row = try await DMSSources.row(UUID(uuidString: r.json["id"] as! String)!, tenant: UUID(uuidString: w.tenantA)!, on: sql(app1.db(.psql)))!
        let config = MailSourceConfig(host: "127.0.0.1", port: 993, username: "x", mailbox: "INBOX", processed_mailbox: nil, interval_seconds: 60, include_body: false,
                                      sender_contains: nil, subject_contains: nil, max_per_run: 50, keep_mail: "always")
        let raw = ["From: Billing <billing@example.org>", "Subject: Rechnung Nr. 7", "Message-ID: <o#1@example.org>", "Date: Sun, 8 Nov 2026 10:00:00 +0100", "MIME-Version: 1.0",
                   "Content-Type: multipart/mixed; boundary=\"h\"", "", "--h", "Content-Type: text/plain; charset=utf-8", "", "Guten Tag", "", "--h", "Content-Type: application/pdf",
                   "Content-Disposition: attachment; filename=\"anlage.pdf\"", "Content-Transfer-Encoding: base64", "", pdf("origin-mail").base64EncodedString(), "", "--h--", ""].joined(separator: "\r\n")
        let result = try await DMSMailPoll.process(raw: Data(raw.utf8), source: row, config: config, limits: limits(), objectStore: ObjectStoreConfig(kind: .db), db: app1.db(.psql), requestID: "e48")
        XCTAssertEqual(result.ingested, 2)

        func check(_ when: String) async throws {
            let ids = try await db.raw("SELECT id::text AS v FROM dms_documents WHERE source = 'mail'").all().map { try $0.decode(column: "v", as: String.self) }
            XCTAssertEqual(ids.count, 2)
            for id in ids {
                let o = try await call(app1, .GET, base(w.tenantA) + "/documents/\(id)", token: w.alice.token).json["origin"] as? [String: Any]
                XCTAssertEqual(o?["mail_from"] as? String, "billing@example.org", when)
                XCTAssertEqual(o?["mail_subject"] as? String, "Rechnung Nr. 7", when)
                XCTAssertEqual(o?["mail_date"] as? String, "Sun, 8 Nov 2026 10:00:00 +0100", when)
                XCTAssertNil(o?["by"], "the person who set up the mailbox did not send the mail")
            }
        }
        try await check("new mail")
        try await CreateDMSDocumentOrigin().revert(on: app1.db(.psql))
        try await CreateDMSDocumentOrigin().prepare(on: app1.db(.psql))
        try await check("mail stored by an older version")
    }
}
