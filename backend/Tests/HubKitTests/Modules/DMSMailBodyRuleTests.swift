import XCTVapor
import SQLKit
@testable import HubCore
@testable import HubKit
@testable import HubModuleDMS

// Card 2769FC47: rules that decide when the text of a mail becomes a PDF, against a local IMAP server (GreenMail). Synthetic mails only.

final class DMSMailBodyRuleTests: DMSMailTestBase {
    // MARK: Helpers

    func rule(_ match: String, _ conditions: [(String, String)]) -> [String: Any] {
        ["match": match, "conditions": conditions.map { ["type": $0.0, "value": $0.1] }]
    }

    func config(_ user: String, rule: [String: Any]?, extra: [String: Any] = [:]) -> [String: Any] {
        var c: [String: Any] = ["host": "localhost", "port": mail.port, "username": user, "interval_seconds": 30, "keep_mail": "never"]
        if let rule { c["body_rule"] = rule }
        for (k, v) in extra { c[k] = v }
        return c
    }

    func create(_ w: World, _ user: String, rule: [String: Any]?, existing: Bool? = nil, extra: [String: Any] = [:]) async throws -> String {
        var body: [String: Any] = ["kind": "mail", "name": "Rule \(UUID().uuidString.prefix(8))", "password": d4Canary, "config": config(user, rule: rule, extra: extra)]
        if let existing { body["include_existing_mails"] = existing }
        let r = try await call(app1, .POST, src(w.tenantA), json: body, token: w.alice.token)
        XCTAssertEqual(r.status, .created, "\(r.json)")
        return try XCTUnwrap(r.json["id"] as? String)
    }

    /// One more run of the source; returns the counters of this run.
    @discardableResult
    func poll(_ w: World, _ id: String, on database: (any SQLDatabase)? = nil, error: String? = nil) async throws -> [String: Int] {
        let before = try await runs(id)
        try await db.raw("UPDATE jobs SET run_at = now() WHERE state = 'queued' AND payload LIKE '%\(unsafeRaw: id.uppercased())%'").run()
        try await runWorker(worker(database ?? db, log: LogCapture()), until: "run \(before + 1)") { try await self.runs(id) > before }
        let source = try await call(app1, .GET, src(w.tenantA) + "/\(id)", token: w.alice.token)
        XCTAssertEqual(source.json["last_error"] as? String, error)
        return source.json["last_stats"] as? [String: Int] ?? [:]
    }

    func patch(_ w: World, _ id: String, _ body: [String: Any]) async throws {
        let r = try await call(app1, .PATCH, src(w.tenantA) + "/\(id)", json: body, token: w.alice.token)
        XCTAssertEqual(r.status, .ok, "\(r.json)")
    }

    /// Titles of the documents this source took in, sorted.
    func titles(_ id: String) async throws -> [String] {
        try await db.raw("SELECT d.title FROM dms_source_items i JOIN dms_documents d ON d.id = i.document_id WHERE i.source_id = \(bind: UUID(uuidString: id)!)").all()
            .map { try $0.decode(column: "title", as: String.self) }.sorted()   // the order of the database depends on its locale
    }

    @discardableResult
    func imap<T: Sendable>(_ user: String, _ work: @escaping @Sendable (IMAPSession) async throws -> T) async throws -> T {
        try await IMAPClient.withSession(host: "127.0.0.1", port: mail.port, user: user, password: d4Canary, options: insecure, work)
    }

    /// Any command that must succeed, in the selected folder.
    func on(_ user: String, _ folder: String, _ commands: [String]) async throws {
        try await imap(user) { s in
            try await s.select(folder)
            for c in commands { let r = try await s.command(c); XCTAssertEqual(r.status, "OK", "\(c): \(r.statusText)") }
        }
    }

    func flags(_ user: String, _ folder: String) async throws -> [String] {
        try await imap(user) { s in
            try await s.select(folder)
            return try await s.command("UID FETCH 1:* (FLAGS)").untagged.filter { $0.text.contains("FETCH") }.map { line in
                let list = line.text.components(separatedBy: "FLAGS (").last?.components(separatedBy: ")").first ?? ""
                return list.split(separator: " ").map(String.init).filter { $0 != "\\Recent" }.sorted().joined(separator: " ")
            }
        }
    }

    func deliver(_ user: String, _ folder: String, _ messages: [Data]) async throws {
        try await imap(user) { s in for m in messages { try await s.append(m, to: folder) } }
    }

    func text(_ subject: String, _ id: String, from: String = "Muster Handel <billing@example.org>") -> Data {
        let encoded = subject.utf8.count == subject.count ? subject : "=?utf-8?B?\(Data(subject.utf8).base64EncodedString())?="
        return message(from: from, subject: encoded, id: id, text: "Dies ist der Text von \(id).")
    }

    // MARK: The main case

    /// A mail that was read and worked through already (its attachment is in) is marked later: the next run takes its text in, once, and changes nothing in the mail box.
    func testReadMailMarkedLaterIsTakenInOnceAndStaysAsItIs() async throws {
        let w = try await world()
        try await seed("mail9", [message(subject: "Beleg im Text", id: "r1", attachments: [("anlage.pdf", "application/pdf", pdf("r1"))]), text("Ohne Markierung", "r2")])
        let id = try await create(w, "mail9", rule: rule("any", [("flag", "any")]))
        try await poll(w, id)
        try await aEq(try await titles(id), ["anlage"], "only the attachment, no rule applies yet")
        try await aEq(try await flags("mail9", "INBOX"), ["\\Seen", "\\Seen"])

        try await on("mail9", "INBOX", ["UID STORE 1 +FLAGS (\\Flagged)"])
        let second = try await poll(w, id, on: (app2.db(.psql) as! any SQLDatabase))
        XCTAssertEqual(second["ingested"], 1)
        try await aEq(try await titles(id), ["Beleg im Text", "anlage"])
        let mime = try await scalar("SELECT mime AS v FROM dms_document_files f JOIN dms_documents d ON d.id = f.document_id WHERE d.title = 'Beleg im Text'", as: String.self)
        XCTAssertEqual(mime, "application/pdf")
        try await aEq(try await flags("mail9", "INBOX"), ["\\Flagged \\Seen", "\\Seen"], "flags and folder are untouched")

        let third = try await poll(w, id)
        XCTAssertEqual(third["messages"], 0, "the mail is not fetched again")
        try await aEq(try await titles(id).count, 2)
    }

    // MARK: Each condition, both ways to combine them

    func testEachConditionAndBothCombinations() async throws {
        let w = try await world()
        try await seed("mail10", [text("Apple orange", "c1"), text("Thunderbird orange", "c2"), text("Nur Stern", "c3"), text("Kündigung Vertrag", "c4", from: "Anna <anna@example.net>"),
                                  text("Bits ohne Flagge", "c5"), text("Nichts", "c6")], create: ["B&APw-ro", "Archiv"])
        try await on("mail10", "INBOX", ["UID STORE 1 +FLAGS (\\Flagged $MailFlagBit0)", "UID STORE 2 +FLAGS ($label2)", "UID STORE 3 +FLAGS (\\Flagged)", "UID STORE 5 +FLAGS ($MailFlagBit0)"])
        try await deliver("mail10", "B&APw-ro", [text("Im Büro", "c7"), text("Im Büro von Anna", "c8", from: "Anna <anna@example.net>")])
        try await deliver("mail10", "Archiv", [text("Im Archiv", "c9")])

        let cases: [(String, [(String, String)], [String])] = [
            ("any", [("folder", "Büro")], ["Im Büro", "Im Büro von Anna"]),
            ("any", [("flag", "any")], ["Apple orange", "Nur Stern", "Thunderbird orange"]),
            ("any", [("flag", "orange")], ["Apple orange", "Thunderbird orange"]),
            ("any", [("flag", "red")], ["Nur Stern"]),
            ("any", [("flag", "green")], []),
            ("any", [("sender", "anna@example.net")], ["Kündigung Vertrag"]),
            ("any", [("subject", "kündigung")], ["Kündigung Vertrag"]),
            ("any", [("folder", "Büro"), ("flag", "red")], ["Im Büro", "Im Büro von Anna", "Nur Stern"]),
            ("all", [("folder", "Büro"), ("sender", "anna@example.net")], ["Im Büro von Anna"]),
            ("all", [("folder", "Büro"), ("flag", "any")], []),
            ("all", [("flag", "orange"), ("subject", "Apple")], ["Apple orange"]),
            ("any", [], []), ("all", [], [])
        ]
        var ids: [(String, [String], String)] = []
        for (match, conditions, expected) in cases { ids.append((try await create(w, "mail10", rule: rule(match, conditions), existing: true), expected, "\(match) \(conditions)")) }
        try await runWorker(worker(db, log: LogCapture()), until: "all sources", timeout: 90) { try await self.count("dms_sources", where: "runs >= 1") == Int64(cases.count) }
        for (id, expected, name) in ids {
            try await aEq(try await titles(id), expected, name)
            let error = try await db.raw("SELECT last_error FROM dms_sources WHERE id = \(bind: UUID(uuidString: id)!)").first()?.decode(column: "last_error", as: String?.self)
            XCTAssertNil(error ?? nil, name)
        }
        try await aEq(try await flags("mail10", "B&APw-ro"), ["", ""], "mails in the folder stay unread")
    }

    // MARK: Mails that matched before

    /// Without the choice only mails count that start to match after saving. Marking an old mail again counts as new.
    func testMailsThatMatchedBeforeSavingStayOutUntilMarkedAgain() async throws {
        let w = try await world()
        try await seed("mail11", [text("Alt markiert", "e1"), text("Neu markiert", "e2")])
        try await on("mail11", "INBOX", ["UID STORE 1 +FLAGS (\\Flagged \\Seen)", "UID STORE 2 +FLAGS (\\Seen)"])
        let id = try await create(w, "mail11", rule: rule("any", [("flag", "any")]))
        let first = try await poll(w, id)
        XCTAssertEqual(first["existing"], 1); XCTAssertEqual(first["ingested"], 0)
        try await on("mail11", "INBOX", ["UID STORE 2 +FLAGS (\\Flagged)"])
        try await poll(w, id)
        try await aEq(try await titles(id), ["Neu markiert"])
        // an edit that leaves the rule alone does not start over
        try await patch(w, id, ["name": "Umbenannt", "config": config("mail11", rule: rule("any", [("flag", "any")]), extra: ["interval_seconds": 60])])
        try await on("mail11", "INBOX", ["UID STORE 1 -FLAGS (\\Flagged)"])
        try await poll(w, id)
        try await on("mail11", "INBOX", ["UID STORE 1 +FLAGS (\\Flagged)"])
        try await poll(w, id)
        try await aEq(try await titles(id), ["Alt markiert", "Neu markiert"])
    }

    /// The mail server tells no time of marking, so the first run draws the line: what matches by then stays out, also when it was marked after saving.
    /// `rule_waiting` tells the person until when this lasts.
    func testMailMarkedAfterSavingButBeforeTheFirstRunStaysOut() async throws {
        let w = try await world()
        try await seed("mail11b", [text("Zu früh markiert", "f1"), text("Später markiert", "f2")])
        let flag = rule("any", [("flag", "any")])
        func waiting(_ id: String) async throws -> Bool? { try await call(app1, .GET, src(w.tenantA) + "/\(id)", token: w.alice.token).json["rule_waiting"] as? Bool }
        let id = try await create(w, "mail11b", rule: flag)
        try await aEq(try await waiting(id), true)
        try await on("mail11b", "INBOX", ["UID STORE 1 +FLAGS (\\Flagged)"])
        let first = try await poll(w, id)
        XCTAssertEqual(first["existing"], 1)
        try await aEq(try await waiting(id), false)
        try await on("mail11b", "INBOX", ["UID STORE 2 +FLAGS (\\Flagged)"])
        try await poll(w, id)
        try await aEq(try await titles(id), ["Später markiert"])

        // a changed rule starts anew; with the choice for existing mails nothing is set aside, so there is nothing to wait for
        try await patch(w, id, ["config": config("mail11b", rule: rule("any", [("flag", "red")]))])
        try await aEq(try await waiting(id), true)
        try await patch(w, id, ["config": config("mail11b", rule: flag), "include_existing_mails": true])
        try await aEq(try await waiting(id), false)
        // no rule, or one without a condition: no run ever draws a line
        try await aEq(try await waiting(try await create(w, "mail11b", rule: nil)), false)
        try await aEq(try await waiting(try await create(w, "mail11b", rule: rule("any", []))), false)
    }

    /// The choice also works later on an unchanged rule, in portions of `max_per_run`, without a double.
    func testExistingMailsComeInWhenChosenLater() async throws {
        let w = try await world()
        try await seed("mail12", (1...5).map { text("Mail \($0)", "x\($0)") }, create: ["Belege"])
        try await on("mail12", "INBOX", ["UID COPY 1:5 Belege"])
        let r = rule("any", [("folder", "Belege")])
        let id = try await create(w, "mail12", rule: r, extra: ["max_per_run": 2])
        let first = try await poll(w, id)
        XCTAssertEqual(first["existing"], 5)
        try await aEq(try await titles(id), [])
        try await patch(w, id, ["config": config("mail12", rule: r, extra: ["max_per_run": 2]), "include_existing_mails": true])
        for _ in 0..<5 { try await poll(w, id) }
        try await aEq(try await titles(id), (1...5).map { "Mail \($0)" })
        let stored = try await call(app1, .GET, src(w.tenantA) + "/\(id)", token: w.alice.token)
        XCTAssertNil((stored.json["config"] as? [String: Any])?["include_existing_mails"], "a choice for this save, not a setting")
    }

    /// The server numbers a folder anew (deleted and created again): what was there counts as known, not as new.
    func testFolderCreatedAnewDoesNotFloodTheArchive() async throws {
        let w = try await world()
        try await seed("mail13", [], create: ["Belege"])
        try await deliver("mail13", "Belege", [text("Erste", "v1")])
        let id = try await create(w, "mail13", rule: rule("any", [("folder", "Belege")]))
        try await poll(w, id)
        try await imap("mail13") { s in
            _ = try await s.command("DELETE Belege")
            try await Task.sleep(for: .seconds(1.1))   // UIDVALIDITY follows the clock
            _ = try await s.command("CREATE Belege")
        }
        try await deliver("mail13", "Belege", [text("Zweite", "v2"), text("Dritte", "v3")])
        try await poll(w, id)
        try await aEq(try await titles(id), [])
        try await deliver("mail13", "Belege", [text("Vierte", "v4")])
        try await poll(w, id)
        try await aEq(try await titles(id), ["Vierte"])
    }

    /// The rule changes while a run is under way: the old run leaves no trace in the new rule, and the next run starts at once.
    func testRuleChangedDuringARun() async throws {
        let w = try await world()
        try await seed("mail20", [text("Alt", "o1")])
        try await on("mail20", "INBOX", ["UID STORE 1 +FLAGS (\\Flagged)"])
        let id = try await create(w, "mail20", rule: rule("any", [("flag", "any")]), extra: ["interval_seconds": 600])
        let started = DispatchSemaphore(value: 0), go = DispatchSemaphore(value: 0)
        let handler = DMSMailPoll.handler(storeConfig: { started.signal(); _ = go.wait(timeout: .now() + 20); return ObjectStoreConfig(kind: .db) }, box: SecretBox(secretKey: d4Key), imap: insecure, limits: limits())
        final class Box: @unchecked Sendable { var worker: JobWorker? }
        let box = Box()   // stops the worker once this one run is over
        let once: JobHandler = { job, s in try await handler(job, s); box.worker?.requestShutdown() }
        let slow = JobWorker(db: db, kinds: [DMSMailPoll.kind], handlers: [DMSMailPoll.kind: once], leaseSeconds: 30, pollInterval: .milliseconds(100), logger: LogCapture().logger())
        box.worker = slow
        let running = Task { await slow.run() }
        await withCheckedContinuation { done in DispatchQueue.global().async { _ = started.wait(timeout: .now() + 20); done.resume() } }
        try await patch(w, id, ["config": config("mail20", rule: rule("any", [("subject", "Alt")]), extra: ["interval_seconds": 600]), "include_existing_mails": true])
        go.signal(); await running.value
        try await aEq(try await runs(id), 1)
        try await aEq(try await titles(id), [], "the old rule set the mail aside")
        try await aEq(try await count("dms_mail_rule_known k JOIN dms_sources s ON s.id = k.source_id AND s.mail_rule_epoch = k.epoch"), 0)
        let wait = try await scalar("SELECT extract(epoch FROM run_at - now())::bigint AS v FROM jobs WHERE state = 'queued' AND payload LIKE '%\(id.uppercased())%'", as: Int64.self)
        XCTAssertLessThan(wait, 5, "not after the whole interval")
        try await poll(w, id)
        try await aEq(try await titles(id), ["Alt"])
        try await aEq(try await count("dms_mail_rule_folders"), 1, "nothing of the old rule is left")
    }

    // MARK: Together with the normal intake

    /// The hub moves worked through mails away. A rule for the inbox still sees them first, and a mail that matched before saving stays out after the move.
    func testRuleForTheInboxWorksWithMovedMails() async throws {
        let w = try await world()
        try await seed("mail14", [text("Alt", "m1")], create: ["Verarbeitet"])
        let id = try await create(w, "mail14", rule: rule("any", [("folder", "INBOX"), ("sender", "billing@example.org")]), extra: ["processed_mailbox": "Verarbeitet"])
        try await poll(w, id)
        try await deliver("mail14", "INBOX", [text("Neu", "m2")])
        try await poll(w, id)
        try await poll(w, id)
        try await aEq(try await titles(id), ["Neu"])
        try await aEq(try await mailboxState("mail14", "Verarbeitet").all, 2)
    }

    /// Whole mail and text PDF: one mail is one document, whichever comes first.
    func testWholeMailAndTextNeverMakeTwoDocuments() async throws {
        let w = try await world()
        try await seed("mail15", [text("Ganz gespeichert", "k1"), text("Schon gelesen", "k2")])
        try await on("mail15", "INBOX", ["UID STORE 2 +FLAGS (\\Seen \\Flagged)"])
        let id = try await create(w, "mail15", rule: rule("any", [("flag", "any")]), existing: true, extra: ["keep_mail": "always"])
        try await poll(w, id)
        try await aEq(try await titles(id), ["Ganz gespeichert", "Schon gelesen"])
        try await on("mail15", "INBOX", ["UID STORE 1 +FLAGS (\\Flagged)", "UID STORE 2 -FLAGS (\\Seen)"])
        try await poll(w, id)
        try await aEq(try await titles(id), ["Ganz gespeichert", "Schon gelesen"], "still one document per mail")
        // the whole mail stays the only document after a change of the settings, even when the mail arrives again
        try await patch(w, id, ["config": config("mail15", rule: nil, extra: ["include_body": true])])
        try await deliver("mail15", "INBOX", [text("Ganz gespeichert", "k1")])
        try await poll(w, id)
        try await aEq(try await titles(id), ["Ganz gespeichert", "Schon gelesen"], "still one document per mail")
        // "always" follows the same rule
        try await seed("mail16", [text("Immer", "k3")])
        let always = try await create(w, "mail16", rule: nil, extra: ["include_body": true, "keep_mail": "always"])
        try await poll(w, always)
        try await aEq(try await titles(always), ["Immer"])
    }

    /// A folder of the rule is gone: the attachments still come in, the source says what is wrong, the other conditions go on.
    func testMissingRuleFolderDoesNotStopTheIntake() async throws {
        let w = try await world()
        try await seed("mail17", [message(subject: "Mit Anlage", id: "g1", attachments: [("anlage.pdf", "application/pdf", pdf("g1"))])])
        let id = try await create(w, "mail17", rule: rule("any", [("folder", "Gibt es nicht"), ("subject", "Anlage")]), existing: true)
        try await poll(w, id, error: "rule_folder_not_found")
        try await aEq(try await titles(id), ["Mit Anlage", "anlage"])
    }

    /// The filters of the source hold for everything it reads, also for the rule.
    func testSourceFiltersAlsoLimitTheRule() async throws {
        let w = try await world()
        try await seed("mail18", [text("Passt", "h1"), text("Passt nicht", "h2", from: "Anna <anna@example.net>")])
        try await on("mail18", "INBOX", ["UID STORE 1:2 +FLAGS (\\Flagged)"])
        let id = try await create(w, "mail18", rule: rule("any", [("flag", "any")]), existing: true, extra: ["sender_contains": "billing@example.org"])
        try await poll(w, id)
        try await aEq(try await titles(id), ["Passt"])
        try await aEq(try await mailboxState("mail18", "INBOX").unseen, 1)
    }

    // MARK: Folder list

    func testFolderListOfTheServer() async throws {
        let w = try await world()
        try await seed("mail19", [], create: ["B&APw-ro", "Rechnungen"])
        let path = src(w.tenantA) + "/mail-folders"
        let connection: [String: Any] = ["host": "localhost", "port": mail.port, "username": "mail19"]
        let new = try await call(app1, .POST, path, json: connection.merging(["password": d4Canary]) { a, _ in a }, token: w.alice.token)
        XCTAssertEqual(new.status, .ok, "\(new.json)")
        XCTAssertEqual(new.json["ok"] as? Bool, true, "\(new.json)")
        XCTAssertEqual((new.json["folders"] as? [[String: Any]])?.compactMap { $0["name"] as? String }, ["INBOX", "Büro", "Rechnungen"])
        XCTAssertEqual(new.json["colors"] as? Bool, true)
        // a saved source uses its stored password, but only for its own connection
        let id = try await create(w, "mail19", rule: nil)
        let saved = try await call(app2, .POST, path, json: connection.merging(["source": id]) { a, _ in a }, token: w.alice.token)
        XCTAssertEqual(saved.json["ok"] as? Bool, true, "\(saved.json)")
        for change in [["username": "mail18"], ["host": "other.example.org"], ["port": 993]] as [[String: Any]] {
            let r = try await call(app1, .POST, path, json: connection.merging(["source": id]) { a, _ in a }.merging(change) { _, b in b }, token: w.alice.token)
            XCTAssertEqual(r.status, .unprocessableEntity, "\(change): \(r.json)")
        }
        let wrong = try await call(app1, .POST, path, json: connection.merging(["password": "falsch"]) { a, _ in a }, token: w.alice.token)
        XCTAssertEqual(wrong.json["ok"] as? Bool, false); XCTAssertEqual(wrong.json["error"] as? String, "imap_auth_failed")
        // rights and tenants
        let member = try await addUser("member", handle: "mitglied", tenant: w.tenantA, by: w.alice)
        let forbidden = try await call(app1, .POST, path, json: connection.merging(["source": id]) { a, _ in a }, token: member.token)
        XCTAssertEqual(forbidden.status, .forbidden)
        let bobTenant = UUID(), bob = UUID(), token = AuthSecrets.token()
        try await db.raw("INSERT INTO users (id, handle, display_name) VALUES (\(bind: bob), 'bob', 'Bob Synthetic')").run()
        try await db.raw("INSERT INTO tenants (id, name) VALUES (\(bind: bobTenant), 'Mandant B')").run()
        try await db.raw("INSERT INTO memberships (tenant_id, user_id, role) VALUES (\(bind: bobTenant), \(bind: bob), 'owner')").run()
        try await db.raw("INSERT INTO sessions (user_id, token_hash, kind, expires_at) VALUES (\(bind: bob), \(bind: AuthSecrets.hash(token)), 'normal', now() + interval '1 day')").run()
        try await setModule(bobTenant.uuidString, true, by: TestSession(token: token, userID: bob.uuidString, csrf: "", handle: "bob"))
        for tenant in [bobTenant.uuidString, w.tenantA] {
            let foreign = try await call(app1, .POST, src(tenant) + "/mail-folders", json: connection.merging(["source": id]) { a, _ in a }, token: token)
            XCTAssertEqual(foreign.status, .notFound, tenant)
        }
        let anonymous = try await call(app1, .POST, path, json: connection)
        XCTAssertEqual(anonymous.status, .unauthorized)
        for r in [new, saved, wrong] { XCTAssertFalse(String(decoding: try JSONSerialization.data(withJSONObject: r.json), as: UTF8.self).contains(d4Canary)) }
    }

    /// A server that keeps no colours says so; odd folder names never reach the form, a flood is cut off.
    func testServerWithoutColoursAndOddFolderNames() async throws {
        let w = try await world()
        guard let server = try await HostileIMAPServer.make() else { throw XCTSkip("openssl missing") }
        defer { Task { await server.stop() } }
        setenv("DMS_MAIL_PORT_ALLOWLIST", String(server.port), 1)
        let body: [String: Any] = ["host": "localhost", "port": server.port, "username": "u", "password": d4Canary]
        server.mode = "nokeywords"
        let r = try await call(app1, .POST, src(w.tenantA) + "/mail-folders", json: body, token: w.alice.token)
        XCTAssertEqual(r.json["ok"] as? Bool, true, "\(r.json)")
        XCTAssertEqual(r.json["colors"] as? Bool, false)
        XCTAssertEqual((r.json["folders"] as? [[String: Any]])?.compactMap { $0["name"] as? String }, ["INBOX", "A&B", "Entwürfe", "Mit \"Q\" \\x"])
        server.mode = "listflood"
        let flood = try await call(app1, .POST, src(w.tenantA) + "/mail-folders", json: body, token: w.alice.token)
        XCTAssertEqual(flood.json["error"] as? String, "imap_response_too_large", "\(flood.json)")
    }

    // MARK: Findings of the security review

    /// Local server under the control of the test, as the only permitted mail server.
    private func hostile(_ mode: String, mail data: Data = Data()) async throws -> HostileIMAPServer {
        guard let server = try await HostileIMAPServer.make() else { throw XCTSkip("openssl missing") }
        addTeardownBlock { await server.stop() }
        setenv("DMS_MAIL_PORT_ALLOWLIST", String(server.port), 1)
        server.mode = mode; server.inboxMail = data
        return server
    }

    private func options(_ server: HostileIMAPServer) -> IMAPOptions { var o = insecure; o.allowedPorts = [server.port]; return o }

    private func pollHostile(_ w: World, _ id: String, _ server: HostileIMAPServer, limits l: DMSSourceLimits? = nil, error: String?) async throws {
        let before = try await runs(id)
        try await db.raw("UPDATE jobs SET run_at = now() WHERE state = 'queued' AND payload LIKE '%\(unsafeRaw: id.uppercased())%'").run()
        let handler = DMSMailPoll.handler(storeConfig: { ObjectStoreConfig(kind: .db) }, box: SecretBox(secretKey: d4Key), imap: options(server), limits: l ?? limits())
        let one = JobWorker(db: db, kinds: [DMSMailPoll.kind], handlers: [DMSMailPoll.kind: handler], leaseSeconds: 30, pollInterval: .milliseconds(100), logger: LogCapture().logger())
        try await runWorker(one, until: "run \(before + 1)") { try await self.runs(id) > before }
        let source = try await call(app1, .GET, src(w.tenantA) + "/\(id)", token: w.alice.token)
        XCTAssertEqual(source.json["last_error"] as? String, error)
    }

    /// Characters that grow in upper case must not shift the position the client reads from: that ended the whole process.
    func testAnswerWithGrowingCharactersDoesNotEndTheProcess() async throws {
        let server = try await hostile("expanding")
        let (validity, size) = try await IMAPClient.withSession(host: "127.0.0.1", port: server.port, user: "u", password: "p", options: options(server)) { s in
            try await s.select("INBOX")
            return (s.uidValidity, try await s.size(of: 1))
        }
        XCTAssertEqual(validity, "1"); XCTAssertEqual(size, 5)
    }

    /// The folder list runs in the web process: one answer must stay small.
    func testFolderListAnswersStaySmall() async throws {
        let w = try await world()
        let server = try await hostile("hugename")
        let body: [String: Any] = ["host": "localhost", "port": server.port, "username": "u", "password": d4Canary]
        let huge = try await call(app1, .POST, src(w.tenantA) + "/mail-folders", json: body, token: w.alice.token)
        XCTAssertEqual(huge.json["error"] as? String, "imap_message_too_large", "\(huge.json)")
        server.mode = "hugedelimiter"
        let odd = try await call(app1, .POST, src(w.tenantA) + "/mail-folders", json: body, token: w.alice.token)
        XCTAssertEqual(odd.json["ok"] as? Bool, true)
        let folders = try XCTUnwrap(odd.json["folders"] as? [[String: Any]])
        XCTAssertEqual(folders.compactMap { $0["name"] as? String }, ["Belege"])
        XCTAssertNil(folders.first?["delimiter"] as? String)
    }

    /// A rule the server cannot search for must not stop the attachments.
    func testFailingRuleSearchDoesNotStopTheIntake() async throws {
        let w = try await world()
        for (mode, error) in [("searchrefused", "imap_search_not_supported"), ("searchlong", "imap_protocol_error")] {
            let server = try await hostile(mode, mail: message(subject: "Mit Anlage", id: mode, attachments: [("\(mode).pdf", "application/pdf", pdf(mode))]))
            let id = try await create(w, "u", rule: rule("any", [("subject", "Anlage")]), existing: true, extra: ["port": server.port])
            try await pollHostile(w, id, server, error: error)
            try await aEq(try await titles(id), [mode], mode)
        }
    }

    /// A mail the server cannot hand out must not hold up the others, not even with one mail per run.
    func testUnreadableMailDoesNotBlockTheOthers() async throws {
        let w = try await world()
        let server = try await hostile("fetchrefused", mail: text("Zweite Mail", "z2"))
        let id = try await create(w, "u", rule: rule("any", [("flag", "any")]), existing: true, extra: ["port": server.port])
        try await pollHostile(w, id, server, error: "imap_protocol_error")
        try await aEq(try await titles(id), ["Zweite Mail"])
        let single = try await create(w, "u", rule: rule("any", [("flag", "any")]), existing: true, extra: ["port": server.port, "max_per_run": 1])
        for _ in 0..<30 where try await titles(single).isEmpty {
            try await db.raw("UPDATE jobs SET run_at = now() WHERE state = 'queued' AND payload LIKE '%\(unsafeRaw: single.uppercased())%'").run()
            let before = try await runs(single)
            let handler = DMSMailPoll.handler(storeConfig: { ObjectStoreConfig(kind: .db) }, box: SecretBox(secretKey: d4Key), imap: options(server), limits: limits())
            try await runWorker(JobWorker(db: db, kinds: [DMSMailPoll.kind], handlers: [DMSMailPoll.kind: handler], leaseSeconds: 30, pollInterval: .milliseconds(100), logger: LogCapture().logger()),
                                until: "next run") { try await self.runs(single) > before }
        }
        try await aEq(try await titles(single), ["Zweite Mail"])
    }

    /// The whole mail is over the upload limit: its text still comes in.
    func testTextComesInWhenTheWholeMailIsTooLarge() async throws {
        let w = try await world()
        let server = try await hostile("normal", mail: message(subject: "Zu gross", id: "big", attachments: [("gross.bin", "application/pdf", Data(repeating: 0x41, count: 20_000))]))
        let id = try await create(w, "u", rule: nil, extra: ["port": server.port, "include_body": true, "keep_mail": "always"])
        var small = limits(); small.maxUploadBytes = 10_000
        try await pollHostile(w, id, server, limits: small, error: nil)
        try await aEq(try await titles(id), ["Zu gross"])
    }

    /// The marks of one source have an upper end; beyond it the source says so.
    func testRuleWithFarTooManyMailsSaysSo() {
        XCTAssertTrue(MailRuleProgress.fits(150_000, after: 50_000))
        XCTAssertFalse(MailRuleProgress.fits(150_001, after: 50_000))
    }
}

/// Checks of the rule when it is saved (no mail server needed).
final class DMSMailBodyRuleValidationTests: XCTestCase {
    private func problem(_ rule: Any, includeBody: Bool = false) -> String? {
        do { _ = try DMSSources.validate(kind: .mail, config: ["host": "imap.example.org", "username": "u", "include_body": includeBody, "body_rule": rule], env: [:]); return nil }
        catch let e as HubError { return "\(e.errors.first?.field ?? "?") \(e.errors.first?.code ?? "?")" } catch { return "\(error)" }
    }
    private func rule(_ match: Any, _ conditions: [[String: Any]]) -> [String: Any] { ["match": match, "conditions": conditions] }

    func testAcceptedRulesAreStoredAsTheyAre() throws {
        let value = rule("all", [["type": "folder", "value": "Büro/Übersicht & Co"], ["type": "flag", "value": "purple"], ["type": "subject", "value": "Kündigung"]])
        let data = try DMSSources.validate(kind: .mail, config: ["host": "imap.example.org", "username": "u", "body_rule": value], env: [:])
        let stored = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(stored["body_rule"] as? NSDictionary, value as NSDictionary)
        XCTAssertEqual(stored["include_body"] as? Bool, false)
        XCTAssertNil(problem(NSNull()))
    }

    /// Only what fits into the PDF is worked on: 20 million line breaks used to need gigabytes.
    func testTextOfAnySizeIsCutBeforeItIsWrapped() {
        let started = Date()
        let pdf = MailBodyPDF.render(subject: "S", from: nil, date: nil, body: "Anfang\n" + String(repeating: "\n", count: 20_000_000))
        XCTAssertLessThan(Date().timeIntervalSince(started), 5)
        XCTAssertNotNil(pdf.range(of: Data("(Anfang)".utf8)))
        let full = MailBodyPDF.render(subject: nil, from: nil, date: nil, body: (1...3000).map { "\($0) " + String(repeating: "x", count: 85) }.joined(separator: "\r\n"))
        XCTAssertNotNil(full.range(of: Data("(1999 x".utf8)), "a full PDF keeps all its lines")
    }

    func testRejectedRules() {
        XCTAssertEqual(problem(rule("any", []), includeBody: true), "config.body_rule include_body_conflict")
        XCTAssertEqual(problem("x"), "config.body_rule invalid")
        XCTAssertEqual(problem(rule("none", [])), "config.body_rule.match invalid")
        XCTAssertEqual(problem(["match": "any"]), "config.body_rule.conditions invalid")
        XCTAssertEqual(problem(["match": "any", "conditions": [[String: Any]](), "x": 1]), "config.body_rule.x unknown")
        for bad in [["type": "flag", "value": "pink"], ["type": "size", "value": "1"], ["type": "sender", "value": ""], ["type": "sender", "value": "  "], ["type": "sender", "value": "a\r\nA1 DELETE INBOX"],
                    ["type": "folder", "value": "a\u{0}b"], ["type": "subject", "value": String(repeating: "x", count: 101)], ["type": "sender", "value": 7], ["type": "sender"], ["type": "sender", "value": "a", "x": "b"]] as [[String: Any]] {
            XCTAssertEqual(problem(rule("any", [bad])), "config.body_rule.conditions invalid", "\(bad)")
        }
        XCTAssertEqual(problem(rule("any", Array(repeating: ["type": "sender", "value": "a"], count: 21))), "config.body_rule.conditions too_many")
        XCTAssertEqual(problem(rule("all", [["type": "folder", "value": "A"], ["type": "folder", "value": "B"]])), "config.body_rule.conditions two_folders")
    }
}
