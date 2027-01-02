import XCTest
import SQLKit
import Vapor
import HubCore
@testable import HubModuleDMS

/// Card 96C2AA27: one mailbox, several folders, each with its own settings. Invented mails against a real local mail server (GreenMail).
final class DMSMailboxTests: DMSMailTestBase {
    // MARK: Helpers

    func folder(_ path: String, _ extra: [String: Any] = [:]) -> [String: Any] {
        var f: [String: Any] = ["path": path]
        for (k, v) in extra { f[k] = v }
        return f
    }

    func conditions(_ match: String, _ list: [(String, String)]) -> [String: Any] {
        ["match": match, "conditions": list.map { ["type": $0.0, "value": $0.1] }]
    }

    func config(_ user: String, _ folders: [[String: Any]]) -> [String: Any] {
        ["host": "localhost", "port": mail.port, "username": user, "interval_seconds": 60, "folders": folders]
    }

    func create(_ w: World, _ user: String, _ folders: [[String: Any]]) async throws -> String {
        let r = try await call(app1, .POST, src(w.tenantA), json: ["kind": "mail", "name": "Box \(UUID().uuidString.prefix(8))", "password": d4Canary, "config": config(user, folders)], token: w.alice.token)
        XCTAssertEqual(r.status, .created, "\(r.json)")
        return try XCTUnwrap(r.json["id"] as? String)
    }

    func save(_ w: World, _ id: String, _ user: String, _ folders: [[String: Any]]) async throws {
        let r = try await call(app1, .PATCH, src(w.tenantA) + "/\(id)", json: ["config": config(user, folders)], token: w.alice.token)
        XCTAssertEqual(r.status, .ok, "\(r.json)")
    }

    func runCount(_ id: String) async throws -> Int64 {
        try await db.raw("SELECT runs FROM dms_sources WHERE id = \(bind: UUID(uuidString: id)!)").first()!.decode(column: "runs", as: Int64.self)
    }

    /// One more run of the source; returns its counters.
    @discardableResult
    func poll(_ w: World, _ id: String, error: String? = nil) async throws -> [String: Int] {
        let before = try await runCount(id)
        try await db.raw("UPDATE jobs SET run_at = now() WHERE state = 'queued' AND payload LIKE '%\(unsafeRaw: id.uppercased())%'").run()
        try await runWorker(worker(db, log: LogCapture()), until: "run \(before + 1)") { try await self.runCount(id) > before }
        let source = try await call(app1, .GET, src(w.tenantA) + "/\(id)", token: w.alice.token)
        XCTAssertEqual(source.json["last_error"] as? String, error)
        return source.json["last_stats"] as? [String: Int] ?? [:]
    }

    /// Titles of the documents of this source, sorted.
    func titles(_ id: String) async throws -> [String] {
        try await db.raw("SELECT d.title FROM dms_source_items i JOIN dms_documents d ON d.id = i.document_id WHERE i.source_id = \(bind: UUID(uuidString: id)!)").all()
            .map { try $0.decode(column: "title", as: String.self) }.sorted()
    }

    @discardableResult
    func imap<T: Sendable>(_ user: String, _ work: @escaping @Sendable (IMAPSession) async throws -> T) async throws -> T {
        try await IMAPClient.withSession(host: "127.0.0.1", port: mail.port, user: user, password: d4Canary, options: insecure, work)
    }

    func run(_ user: String, _ folder: String, _ commands: [String]) async throws {
        try await imap(user) { s in
            try await s.select(folder)
            for c in commands { let r = try await s.command(c); XCTAssertEqual(r.status, "OK", "\(c): \(r.statusText)") }
        }
    }

    func make(_ user: String, _ folders: [String]) async throws {
        try await imap(user) { s in for f in folders { _ = try await s.command("CREATE \"\(f)\"") } }
    }

    func deliver(_ user: String, _ folder: String, _ messages: [Data]) async throws {
        try await imap(user) { s in for m in messages { try await s.append(m, to: folder) } }
    }

    func flags(_ user: String, _ folder: String) async throws -> [String] {
        try await imap(user) { s in
            try await s.select(folder, readOnly: true)
            return try await s.command("UID FETCH 1:* (FLAGS)").untagged.filter { $0.text.contains("FETCH") }.map { line in
                let list = line.text.components(separatedBy: "FLAGS (").last?.components(separatedBy: ")").first ?? ""
                return list.split(separator: " ").map(String.init).filter { $0 != "\\Recent" }.sorted().joined(separator: " ")
            }
        }
    }

    /// An invented mail with one PDF of its own, dated as given.
    func invoice(_ subject: String, date: String = "Sun, 8 Nov 2026 10:00:00 +0100", from: String = "Muster Handel <billing@example.org>", pdf: Bool = true) -> Data {
        let id = subject.filter { $0.isLetter || $0.isNumber }.lowercased()
        let raw = message(from: from, subject: subject, id: id, text: "Dies ist der Text von \(id).", attachments: pdf ? [("\(id).pdf", "application/pdf", syntheticPDF(id))] : [])
        var text = String(decoding: raw, as: UTF8.self)
        text = text.replacingOccurrences(of: #"Date: [^\r\n]*"#, with: date.isEmpty ? "X-No-Date: yes" : "Date: \(date)", options: .regularExpression)
        return Data(text.utf8)
    }

    func syntheticPDF(_ marker: String) -> Data { MailBodyPDF.render(subject: nil, from: nil, date: nil, body: marker) }

    // MARK: Cases

    func testReadMailComesInAndStaysAsItWas() async throws {
        let w = try await world()
        try await deliver("mail25", "INBOX", [invoice("Rechnung gelesen")])
        try await run("mail25", "INBOX", ["UID STORE 1:* +FLAGS (\\Seen \\Flagged)"])
        let before = try await flags("mail25", "INBOX")
        let id = try await create(w, "mail25", [folder("INBOX")])
        var stats = try await poll(w, id)
        XCTAssertEqual(stats["ingested"], 1)
        try await aEq(try await titles(id), ["rechnunggelesen"])
        try await aEq(try await flags("mail25", "INBOX"), before, "the mail is as it was")
        stats = try await poll(w, id)
        XCTAssertEqual(stats["messages"], 0, "a second run does not touch it again")
        try await aEq(try await count("dms_documents"), 1)
    }

    func testMovedMailAddsExactlyOnePDFAndLinksIt() async throws {
        let w = try await world()
        try await make("mail26", ["F&APw-r den Hub"])
        try await deliver("mail26", "INBOX", [invoice("Rechnung Strom")])
        let id = try await create(w, "mail26", [folder("INBOX"), folder("Für den Hub", ["mail_pdf": "always"])])
        try await poll(w, id)
        try await aEq(try await count("dms_documents"), 1)
        try await run("mail26", "INBOX", ["UID MOVE 1:* \"F&APw-r den Hub\""])
        try await poll(w, id)
        try await aEq(try await count("dms_documents"), 2, "only the PDF of the mail is new")
        try await aEq(try await count("links", where: "kind = 'mail_attachment'"), 1)
    }

    func testNothingBeforeTheBoundaryIsFetched() async throws {
        let w = try await world()
        try await make("mail27", ["Alt", "Ziel"])
        try await deliver("mail27", "INBOX", [
            invoice("Vorher", date: "Fri, 30 Oct 2026 10:00:00 +0100"),
            invoice("Nachher", date: "Sun, 8 Nov 2026 10:00:00 +0100"),
            invoice("Ohne Datum", date: "")])
        try await deliver("mail27", "Alt", [invoice("Verschoben", date: "Mon, 2 Mar 2020 10:00:00 +0100")])
        let id = try await create(w, "mail27", [folder("INBOX", ["since": "2026-11-01"]), folder("Ziel")])
        let commands = CommandLog()
        IMAPSession.onCommand = { commands.add($0) }
        defer { IMAPSession.onCommand = nil }
        try await poll(w, id)
        try await aEq(try await titles(id), ["nachher", "ohnedatum"])
        let fetched = commands.all.filter { $0.contains("FETCH") }
        XCTAssertFalse(fetched.isEmpty)
        XCTAssertEqual(fetched.filter { $0.hasPrefix("UID FETCH 1 ") }, [], "the mail before the boundary is never fetched")
        // a mail with an old date moved into a folder that takes older mails arrives
        try await run("mail27", "Alt", ["UID MOVE 1:* \"Ziel\""])
        try await poll(w, id)
        try await aEq(try await titles(id), ["nachher", "ohnedatum", "verschoben"])
        // loosening the boundary brings the older mail
        try await save(w, id, "mail27", [folder("INBOX"), folder("Ziel")])
        try await poll(w, id)
        try await aEq(try await titles(id), ["nachher", "ohnedatum", "verschoben", "vorher"])
    }

    func testOldMailMovedIntoAFolderWithoutOlderMailsStaysOut() async throws {
        let w = try await world()
        try await make("mail28", ["Alt"])
        try await deliver("mail28", "Alt", [invoice("Uralt", date: "Mon, 2 Mar 2020 10:00:00 +0100")])
        let id = try await create(w, "mail28", [folder("INBOX", ["since": "2026-11-01"])])
        try await poll(w, id)
        try await run("mail28", "Alt", ["UID MOVE 1:* \"INBOX\""])
        try await poll(w, id)
        try await aEq(try await count("dms_documents"), 0)
    }

    func testAfterImportOnlyTheChosenChangeHappens() async throws {
        let w = try await world()
        try await make("mail29", ["Gelesen", "Quelle", "Erledigt"])
        try await deliver("mail29", "INBOX", [invoice("Markieren")])
        try await deliver("mail29", "Gelesen", [invoice("Lesen")])
        try await deliver("mail29", "Quelle", [invoice("Schieben"), invoice("Nichts drin", pdf: false)])
        let id = try await create(w, "mail29", [
            folder("INBOX", ["after": "flag", "flag_color": "green", "mail_pdf": "rule", "rule": conditions("any", [("flag", "any")])]),
            folder("Gelesen", ["after": "read"]),
            folder("Quelle", ["after": "move", "move_to": "Erledigt"])])
        try await poll(w, id)
        let marked = try await flags("mail29", "INBOX")
        XCTAssertTrue(marked[0].contains("\\Flagged"), marked[0])
        XCTAssertTrue(marked[0].contains("$MailFlagBit0") && marked[0].contains("$MailFlagBit1"), "green in Apple Mail: \(marked[0])")
        XCTAssertFalse(marked[0].contains("\\Seen"), "the read state stays")
        try await aEq(try await flags("mail29", "Gelesen"), ["\\Seen"])
        try await aEq(try await flags("mail29", "Quelle"), [""], "a mail nothing came from stays where it is, untouched")
        try await aEq(try await flags("mail29", "Erledigt").count, 1)
        try await poll(w, id)
        try await aEq(try await count("dms_documents"), 3, "the mark the hub set does not count for its own rule")
    }

    func testHTMLOnlyMailBecomesAPDFOnceAndALaterMarkCounts() async throws {
        let w = try await world()
        let html = ["From: Shop Beispiel <shop@example.org>", "To: mail@example.org", "Subject: Nur HTML", "Message-ID: <html1@example.org>",
                    "Date: Sun, 8 Nov 2026 10:00:00 +0100", "MIME-Version: 1.0", "Content-Type: text/html; charset=utf-8", "",
                    "<html><body><p>Betrag: 12 Euro</p><img src=\"https://tracker.example.org/p.gif\"></body></html>", ""].joined(separator: "\r\n")
        try await deliver("mail30", "INBOX", [Data(html.utf8), invoice("Später markiert", pdf: false)])
        let id = try await create(w, "mail30", [folder("INBOX", ["mail_pdf": "rule", "rule": conditions("any", [("subject", "HTML"), ("flag", "any")])])])
        try await poll(w, id)
        try await aEq(try await titles(id), ["Nur HTML"])
        try await poll(w, id)
        try await aEq(try await count("dms_documents"), 1, "no second copy")
        try await run("mail30", "INBOX", ["UID STORE 2 +FLAGS (\\Flagged)"])
        try await poll(w, id)
        try await aEq(try await titles(id).count, 2)
    }

    func testBusinessDocumentCondition() async throws {
        let w = try await world()
        let bill = message(subject: "Ihre Rechnung Nr. 4711", id: "bill", text: "Rechnung Nr. 4711, Rechnungsbetrag 119,00 EUR, zahlbar bis 30.11.2026.")
        let chat = message(subject: "Mittagessen", id: "chat", text: "Kommst du morgen mit?")
        try await deliver("mail31", "INBOX", [bill, chat])
        let id = try await create(w, "mail31", [folder("INBOX", ["pdf": false, "mail_pdf": "rule", "original": true, "rule": conditions("any", [("business", "document")])])])
        try await poll(w, id)
        try await aEq(try await titles(id), ["Ihre Rechnung Nr. 4711", "Ihre Rechnung Nr. 4711"], "PDF and the mail as it is")
        let stats = try await poll(w, id)
        XCTAssertEqual(stats["messages"], 0, "a mail that was looked at is not loaded again")
    }

    func testMoreMailsThanOnePortion() async throws {
        let w = try await world()
        try await deliver("mail32", "INBOX", (1...(DMSMailboxPoll.portion + 5)).map { invoice("Serie \($0)") })
        let id = try await create(w, "mail32", [folder("INBOX")])
        var stats = try await poll(w, id)
        XCTAssertEqual(stats["ingested"], DMSMailboxPoll.portion)
        stats = try await poll(w, id)
        XCTAssertEqual(stats["ingested"], 5)
        try await aEq(try await count("dms_documents"), Int64(DMSMailboxPoll.portion + 5))
    }

    func testNewUIDValidityMakesNoDoublesAndARemovedFolderIsNotRead() async throws {
        let w = try await world()
        try await make("mail33", ["Rechnungen"])
        try await deliver("mail33", "Rechnungen", [invoice("Eins")])
        let id = try await create(w, "mail33", [folder("INBOX"), folder("Rechnungen")])
        try await poll(w, id)
        // two sessions: GreenMail drops the connection that deletes a folder and then goes on
        try await imap("mail33") { s in _ = try? await s.command("DELETE \"Rechnungen\"") }
        try await make("mail33", ["Rechnungen"])
        try await deliver("mail33", "Rechnungen", [invoice("Eins"), invoice("Zwei")])
        try await poll(w, id)
        try await aEq(try await titles(id), ["eins", "zwei"])
        try await save(w, id, "mail33", [folder("INBOX")])
        try await deliver("mail33", "Rechnungen", [invoice("Drei")])
        try await poll(w, id)
        try await aEq(try await titles(id), ["eins", "zwei"])
    }

    /// A source from before the folders, saved in the new form: nothing comes in twice.
    func testOldSourceSavedWithFoldersMakesNoDoubles() async throws {
        let w = try await world()
        try await deliver("mail34", "INBOX", [invoice("Bestand")])
        let old = try await create(w, "mail34", [folder("INBOX")])
        try await db.raw("DELETE FROM jobs").run()
        try await db.raw("UPDATE dms_sources SET config = \(bind: "{\"host\":\"localhost\",\"port\":\(mail.port),\"username\":\"mail34\",\"mailbox\":\"INBOX\",\"interval_seconds\":60,\"include_body\":false,\"max_per_run\":50,\"keep_mail\":\"never\"}")::text::jsonb, scheduled_job_id = NULL").run()
        try await call(app1, .POST, src(w.tenantA) + "/\(old)/run", token: w.alice.token).status == .accepted ? () : XCTFail("run")
        try await poll(w, old)
        try await aEq(try await count("dms_documents"), 1)
        try await aEq(try await flags("mail34", "INBOX"), ["\\Seen"], "the old form still marks as read")
        try await save(w, old, "mail34", [folder("INBOX")])
        let stats = try await poll(w, old)
        XCTAssertEqual(stats["duplicates"], 1)
        try await aEq(try await count("dms_documents"), 1)
    }

    func testPreviewShowsWhatWouldHappenWithoutTouchingTheBox() async throws {
        let w = try await world()
        try await deliver("mail35", "INBOX", [invoice("Alt", date: "Mon, 2 Mar 2020 10:00:00 +0100"), invoice("Neu"), invoice("Werbung", from: "News <news@example.org>", pdf: false)])
        let before = try await flags("mail35", "INBOX")
        let commands = CommandLog()
        IMAPSession.onCommand = { commands.add($0) }
        defer { IMAPSession.onCommand = nil }
        let r = try await call(app1, .POST, src(w.tenantA) + "/mail-preview",
                               json: ["host": "localhost", "port": mail.port, "username": "mail35", "password": d4Canary,
                                      "folder": folder("INBOX", ["since": "2026-11-01", "only": conditions("any", [("sender", "billing@example.org")])])], token: w.alice.token)
        XCTAssertEqual(r.json["ok"] as? Bool, true, "\(r.json)")
        let mails = r.json["mails"] as? [[String: Any]] ?? []
        XCTAssertEqual(mails.map { $0["subject"] as? String }, ["Werbung", "Neu"], "newest first, nothing before the boundary")
        XCTAssertEqual(mails.map { $0["filtered"] as? Bool }, [true, false])
        XCTAssertEqual(mails.map { $0["pdfs"] as? Int }, [0, 1])
        XCTAssertEqual(mails.first?["sender"] as? String, "News")
        XCTAssertTrue(commands.all.allSatisfy { !$0.contains("BODY.PEEK") && !$0.hasPrefix("SELECT") && !$0.contains("STORE") })
        XCTAssertEqual(commands.all.filter { $0.contains("FETCH") && ($0.hasPrefix("UID FETCH 1 ") || $0.hasPrefix("UID FETCH 1,")) }, [])
        try await aEq(try await flags("mail35", "INBOX"), before)
        try await aEq(try await count("dms_documents"), 0)
    }

    func testFailedMailShowsInTheLogAndIsTriedAgain() async throws {
        let w = try await world()
        try await deliver("mail36", "INBOX", [invoice("Zu viel")])
        let id = try await create(w, "mail36", [folder("INBOX", ["after": "read"])])
        try await db.raw("INSERT INTO dms_tenant_settings (tenant_id, quota_bytes) VALUES (\(bind: UUID(uuidString: w.tenantA)!), 1) ON CONFLICT (tenant_id) DO UPDATE SET quota_bytes = 1").run()
        try await poll(w, id, error: "storage_quota_exceeded")
        var log = try await call(app1, .GET, src(w.tenantA) + "/\(id)/mail-log", token: w.alice.token)
        XCTAssertTrue("\(log.json)".contains("storage_quota_exceeded") && "\(log.json)".contains("Zu viel"), "\(log.json)")
        try await aEq(try await flags("mail36", "INBOX"), [""], "a failed mail is not touched")
        try await db.raw("UPDATE dms_tenant_settings SET quota_bytes = NULL").run()
        try await poll(w, id)
        log = try await call(app1, .GET, src(w.tenantA) + "/\(id)/mail-log", token: w.alice.token)
        XCTAssertFalse("\(log.json)".contains("storage_quota_exceeded"), "\(log.json)")
        XCTAssertEqual((log.json["entries"] as? [[String: Any]])?.first?["pdfs"] as? Int, 1, "\(log.json)")
    }

    func testErasingAContactForgetsItsAddressInTheLog() async throws {
        let w = try await world()
        try await deliver("mail38", "INBOX", [invoice("Rechnung")])
        let id = try await create(w, "mail38", [folder("INBOX")])
        try await poll(w, id)
        try await aEq(try await count("dms_mail_log"), 1)
        let tenant = UUID(uuidString: w.tenantA)!, contact = UUID()
        try await db.raw("INSERT INTO contacts (id, tenant_id, kind, display_name) VALUES (\(bind: contact), \(bind: tenant), 'person', 'Synthetisch')").run()
        try await db.raw("INSERT INTO contact_emails (tenant_id, contact_id, email) SELECT tenant_id, \(bind: contact), upper(sender) FROM dms_mail_log").run()
        try await db.raw("UPDATE contacts SET deleted_at = now() WHERE id = \(bind: contact)").run()
        try await aEq(try await count("dms_mail_log"), 0)
    }

    func testFolderSettingsAreChecked() async throws {
        let w = try await world()
        for (folders, field) in [
            ([], "config.folders"),
            ([folder("INBOX"), folder("inbox")], "config.folders"),
            ([folder("INBOX", ["since": "2026-02-30"])], "config.folders.0.since"),
            ([folder("INBOX", ["after": "delete"])], "config.folders.0.after"),
            ([folder("INBOX", ["after": "move", "move_to": "INBOX"])], "config.folders.0.move_to"),
            ([folder("INBOX", ["mail_pdf": "rule"])], "config.folders.0.rule"),
            ([folder("INBOX", ["only": conditions("any", [("business", "document")])])], "config.folders.0.only"),
        ] as [([[String: Any]], String)] {
            let r = try await call(app1, .POST, src(w.tenantA), json: ["kind": "mail", "name": "x", "password": d4Canary, "config": config("mail37", folders)], token: w.alice.token)
            XCTAssertEqual(r.status, .unprocessableEntity, field)
            XCTAssertTrue("\(r.json)".contains(field), "\(field): \(r.json)")
        }
    }
}

final class CommandLog: @unchecked Sendable {
    private let lock = NSLock()
    private var commands: [String] = []
    func add(_ c: String) { lock.lock(); defer { lock.unlock() }; commands.append(c) }
    var all: [String] { lock.lock(); defer { lock.unlock() }; return commands }
}
