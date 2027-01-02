import XCTVapor
import Fluent
import SQLKit
@testable import HubCore
@testable import HubKit
@testable import HubModuleDMS

/// Card E6DED770 (part 1): the inbox as server and MCP. Invented data only.
/// AK-IN-1 list and proposals  AK-IN-2 filing is review  AK-IN-3 learning and rules  AK-IN-4 history and undo
/// AK-IN-5 duplicates, read errors, passwords  AK-IN-6 due dates and seen  AK-IN-7 assistants  AK-IN-8 tenants and roles
final class DMSInboxTests: DMSRulesTestBase, @unchecked Sendable {

    // MARK: Helpers

    private func folder(_ w: World, _ name: String) async throws -> String {
        let r = try await call(app1, .POST, api(w) + "/folders", json: ["name": name], token: w.alice.token)
        XCTAssertEqual(r.status, .created, "\(r.json)")
        return r.json["id"] as? String ?? ""
    }
    private func document(_ w: World, _ seed: String, sender: String? = nil) async throws -> String {
        let id = try await newDoc(w.alice, w.tenantA, seed: seed, query: "title=\(seed)")["id"] as? String ?? ""
        if let sender {
            let r = try await call(app1, .PATCH, api(w) + "/documents/\(id)", json: ["correspondent_id": sender], token: w.alice.token)
            XCTAssertEqual(r.status, .ok, "\(r.json)")
        }
        return id
    }
    private func sender(_ w: World, _ name: String) async throws -> String { try await makeContact(w, ["kind": "organization", "display_name": name]) }
    /// Uploads do not wait for a worker here: the ingest items are closed, as after reading.
    private func markRead() async throws { try await db.raw("UPDATE dms_ingest_items SET state = 'done' WHERE state <> 'done'").run() }

    private func inbox(_ w: World, token: String? = nil, query: String = "") async throws -> [String: Any] {
        let r = try await call(app2, .GET, api(w) + "/inbox" + query, token: token ?? w.alice.token)
        XCTAssertEqual(r.status, .ok, "\(r.json)")
        return r.json
    }
    private func entries(_ value: [String: Any]) -> [[String: Any]] { value["items"] as? [[String: Any]] ?? [] }
    private func entry(_ value: [String: Any], _ id: String) -> [String: Any] { entries(value).first { ($0["id"] as? String)?.lowercased() == id.lowercased() } ?? [:] }
    private func proposedFolder(_ value: [String: Any], _ id: String) -> [String: Any] { (entry(value, id)["proposal"] as? [String: Any])?["folder"] as? [String: Any] ?? [:] }
    private func same(_ a: Any?, _ b: String) -> Bool { (a as? String)?.lowercased() == b.lowercased() }

    private func file(_ w: World, _ body: [String: Any], token: String? = nil) async throws -> Resp {
        try await call(app1, .POST, api(w) + "/inbox/file", json: body, token: token ?? w.alice.token)
    }
    private func target(_ w: World, _ id: String, _ extra: [String: Any] = [:]) async throws -> [String: Any] {
        var out: [String: Any] = ["id": id, "rev": try await docJSON(w, id)["rev"] as? Int ?? 0]
        extra.forEach { out[$0.key] = $0.value }
        return out
    }
    private func mcp(_ token: String, _ name: String, _ arguments: [String: Any] = [:]) async throws -> (error: Bool, value: [String: Any]) {
        let r = try await call(app1, .POST, "mcp", json: ["jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": ["name": name, "arguments": arguments]], token: token)
        XCTAssertEqual(r.status, .ok, "\(r.json)")
        let result = r.json["result"] as? [String: Any] ?? [:]
        return (result["isError"] as? Bool ?? true, result["structuredContent"] as? [String: Any] ?? [:])
    }
    private func apiToken(_ w: World, _ scopes: [String]) async throws -> String {
        let r = try await call(app1, .POST, "api/v1/auth/api-tokens", json: ["name": "Assistant", "scopes": scopes, "tenant_id": w.tenantA], token: w.alice.token)
        XCTAssertEqual(r.status, .created, "\(r.json)")
        return r.json["token"] as? String ?? ""
    }

    // MARK: AK-IN-1 list and proposals

    func testAKIN1_inboxListsDocumentsWithoutFolderWithOneReasonedProposal() async throws {
        let w = try await world()
        let energy = try await folder(w, "Energie"), other = try await folder(w, "Wohnung"), works = try await sender(w, "Stadtwerke Beispiel")
        let old = try await document(w, "alt", sender: works)
        _ = try await call(app1, .PATCH, api(w) + "/documents/\(old)", json: ["folder_id": energy], token: w.alice.token)
        let a = try await document(w, "januar", sender: works), b = try await document(w, "februar", sender: works), lost = try await document(w, "zettel")
        try await markRead()
        _ = other

        let value = try await inbox(w)
        XCTAssertEqual(value["total"] as? Int, 3, "filed documents are not in the inbox")
        XCTAssertEqual(entries(value).count, 3)
        XCTAssertTrue(same(proposedFolder(value, a)["id"], energy), "\(value)")
        XCTAssertEqual(proposedFolder(value, a)["path"] as? String, "Energie")
        let reason = proposedFolder(value, a)["reason"] as? String ?? ""
        XCTAssertTrue(reason.contains("Stadtwerke Beispiel") && reason.contains("Energie"), reason)
        XCTAssertFalse(reason.contains("%"), "no percentages")
        XCTAssertEqual(entry(value, a)["group"] as? String, "ready")
        XCTAssertEqual(entry(value, lost)["group"] as? String, "no_folder")
        XCTAssertEqual(entries(value).last?["group"] as? String, "no_folder", "ready comes first")
        XCTAssertEqual((value["groups"] as? [String: Any])?["ready"] as? Int, 2)

        let stack = (value["stacks"] as? [[String: Any]])?.first ?? [:]
        XCTAssertTrue(same(stack["correspondent_id"], works), "\(value)")
        XCTAssertEqual(stack["count"] as? Int, 2)
        XCTAssertEqual(stack["name"] as? String, "Stadtwerke Beispiel")
        XCTAssertTrue(same((stack["folder"] as? [String: Any])?["id"], energy))
        XCTAssertEqual((stack["documents"] as? [[String: Any]])?.count, 2)
        _ = b

        // still being read: own group, at the end of what can be filed
        let fresh = try await document(w, "neu")
        let now = try await inbox(w)
        XCTAssertEqual(entry(now, fresh)["group"] as? String, "reading")
    }

    func testAKIN1_twoDatesBecomeAQuestionAndTheListPages() async throws {
        let w = try await world(), engine = ScriptedOCREngine()
        let d = try await uploadText(w, engine, seed: "zwei", text: "Rechnung Nr. 7 Rechnungsdatum 03.05.2026 Liefertermin: Datum 11.06.2026 Betrag 12,00 EUR")
        try await drain(engine)
        let value = try await inbox(w)
        let questions = entry(value, d)["questions"] as? [[String: Any]] ?? []
        XCTAssertTrue(questions.contains { $0["field"] as? String == "doc_date" && ($0["choices"] as? [[String: Any]])?.count == 2 }, "\(value)")

        _ = try await document(w, "eins"); _ = try await document(w, "drei")
        let first = try await inbox(w, query: "?limit=2")
        XCTAssertEqual(entries(first).count, 2); XCTAssertEqual(first["total"] as? Int, 3)
        let cursor = first["next_cursor"] as? String ?? ""
        let rest = try await inbox(w, query: "?limit=2&cursor=\(cursor)")
        XCTAssertEqual(entries(rest).count, 1)
        XCTAssertEqual(Set((entries(first) + entries(rest)).compactMap { $0["id"] as? String }).count, 3)
    }

    // MARK: AK-IN-2 filing is review

    func testAKIN2_filingIsReviewAlsoForAStackOf250() async throws {
        let w = try await world()
        let energy = try await folder(w, "Energie"), works = try await sender(w, "Stadtwerke Beispiel")
        var ids: [String] = []
        for i in 0..<250 { ids.append(try await document(w, "abschlag\(i)", sender: works)) }
        try await markRead()
        try await db.raw("UPDATE dms_documents SET status = 'needs_review', source = 'import'").run()

        let value = try await inbox(w, query: "?limit=50")
        XCTAssertEqual(value["total"] as? Int, 250)
        let stack = (value["stacks"] as? [[String: Any]])?.first ?? [:]
        XCTAssertEqual(stack["count"] as? Int, 250)
        let documents = stack["documents"] as? [[String: Any]] ?? []
        XCTAssertEqual(documents.count, 250)

        // one call files the whole stack
        let r = try await file(w, ["documents": documents, "folder_id": energy])
        XCTAssertEqual(r.status, .ok, "\(r.json)")
        XCTAssertEqual(r.json["filed"] as? Int, 250)
        try await aEq(try await count("dms_documents", where: "folder_id IS NOT NULL AND status = 'archived'"), 250)
        try await aEq(try await count("dms_documents", where: "status = 'needs_review'"), 0, "no second state next to the folder")
        try await aEq(try await inbox(w)["total"] as? Int, 0)
        let stats = try await call(app1, .GET, api(w) + "/stats", token: w.alice.token)
        XCTAssertEqual(stats.json["inbox"] as? Int, 0)
        _ = ids
    }

    func testAKIN2_valuesConflictsAndDecidedProposals() async throws {
        let w = try await world()
        let tax = try await folder(w, "Steuer"), letter = try await makeType(w, "Brief"), works = try await sender(w, "Finanzamt Beispiel")
        let rule = try await folder(w, "Post")
        try await makeRule(w, name: "Post", conditions: [["type": "filename_contains", "value": "nichts-davon"]], actions: ["folder_id": rule])
        let d = try await document(w, "brief")
        try await markRead()
        let token = try await apiToken(w, ["dms.suggest"])
        _ = try await mcp(token, "dms_suggest", ["document_id": d, "kind": "folder", "value": ["folder_id": rule], "reason": "Looks like mail"])
        _ = try await mcp(token, "dms_suggest", ["document_id": d, "kind": "title", "value": ["title": "Bescheid"], "reason": "Heading"])

        var r = try await file(w, ["documents": [["id": d, "rev": 999, "folder_id": tax]]])
        XCTAssertEqual((r.json["results"] as? [[String: Any]])?.first?["status"] as? String, "conflict")
        XCTAssertEqual(r.json["filed"] as? Int, 0)
        r = try await file(w, ["documents": [try await target(w, d)]])
        XCTAssertEqual((r.json["results"] as? [[String: Any]])?.first?["code"] as? String, "folder_required", "\(r.json)")

        r = try await file(w, ["documents": [try await target(w, d, ["folder_id": tax, "document_type_id": letter, "correspondent_id": works, "doc_date": "2026-03-01"])]])
        XCTAssertEqual(r.json["filed"] as? Int, 1, "\(r.json)")
        let doc = try await docJSON(w, d)
        XCTAssertTrue(same(doc["folder_id"], tax)); XCTAssertTrue(same(doc["document_type_id"], letter)); XCTAssertTrue(same(doc["correspondent_id"], works))
        XCTAssertEqual(doc["doc_date"] as? String, "2026-03-01"); XCTAssertEqual(doc["status"] as? String, "archived")
        try await aEq(try await count("dms_suggestions", where: "document_id = '\(d)' AND kind = 'folder' AND state = 'rejected'"), 1, "the person chose another folder")
        try await aEq(try await count("dms_suggestions", where: "document_id = '\(d)' AND kind = 'title' AND state = 'open'"), 1, "what filing does not decide stays open")

        // taking the folder away puts it back into the inbox as unreviewed
        _ = try await call(app1, .PATCH, api(w) + "/documents/\(d)", json: ["folder_id": NSNull()], token: w.alice.token)
        try await aEq(try await docJSON(w, d)["status"] as? String, "needs_review")
    }

    // MARK: AK-IN-3 learning and rules

    func testAKIN3_filingTeachesTheOtherWaitingDocumentsAndBecomesARuleOnRequest() async throws {
        let w = try await world()
        let car = try await folder(w, "Auto"), insurer = try await sender(w, "Versicherung Beispiel")
        let first = try await document(w, "police", sender: insurer), second = try await document(w, "nachtrag", sender: insurer)
        try await markRead()
        try await aEq(entry(try await inbox(w), second)["group"] as? String, "no_folder")

        let r = try await file(w, ["documents": [try await target(w, first, ["folder_id": car])], "remember": true])
        XCTAssertEqual(r.status, .ok, "\(r.json)")
        let ruleID = r.json["rule_id"] as? String
        XCTAssertNotNil(ruleID, "\(r.json)")
        let value = try await inbox(w)
        XCTAssertTrue(same(proposedFolder(value, second)["id"], car), "\(value)")
        let rules = try await call(app1, .GET, api(w) + "/rules", token: w.alice.token)
        let made = items(rules).first { same($0["id"], ruleID ?? "") } ?? [:]
        XCTAssertEqual(made["mode"] as? String, "auto")
        XCTAssertTrue(same((made["actions"] as? [String: Any])?["folder_id"], car))

        // asking again changes the same rule
        let money = try await folder(w, "Geld")
        let again = try await file(w, ["documents": [try await target(w, second, ["folder_id": money])], "remember": true])
        XCTAssertTrue(same(again.json["rule_id"], ruleID ?? ""), "\(again.json)")
        try await aEq(try await count("dms_rules", where: "deleted_at IS NULL"), 1)

        // without one common sender there is nothing to remember
        let loose = try await document(w, "lose")
        let none = try await file(w, ["documents": [try await target(w, loose, ["folder_id": car])], "remember": true])
        XCTAssertEqual(none.status, .unprocessableEntity, "\(none.json)")
    }

    func testAKIN3_aRuleThatFilesByItselfShowsInTheHistory() async throws {
        let w = try await world(), engine = ScriptedOCREngine()
        let bank = try await folder(w, "Bank")
        try await makeRule(w, name: "Kontoauszug", conditions: [["type": "text_contains", "value": "Kontoauszug"]], actions: ["folder_id": bank], mode: "auto")
        let d = try await uploadText(w, engine, seed: "auszug", text: "Kontoauszug Beispielbank")
        try await drain(engine)
        try await aEq(try await docJSON(w, d)["status"] as? String, "archived")
        let history = try await call(app1, .GET, api(w) + "/filings", token: w.alice.token)
        XCTAssertEqual(items(history).first?["by_rule"] as? Bool, true, "\(history.json)")
        XCTAssertEqual(items(history).first?["documents"] as? Int, 1)
    }

    // MARK: AK-IN-4 history and undo

    func testAKIN4_filingCanBeUndoneLater() async throws {
        let w = try await world()
        let energy = try await folder(w, "Energie"), elsewhere = try await folder(w, "Anderes"), works = try await sender(w, "Stadtwerke Beispiel")
        let a = try await document(w, "eins"), b = try await document(w, "zwei")
        try await markRead()
        let token = try await apiToken(w, ["dms.suggest"])
        _ = try await mcp(token, "dms_suggest", ["document_id": a, "kind": "folder", "value": ["folder_id": energy], "reason": "Energy bill"])
        let r = try await file(w, ["documents": [try await target(w, a, ["folder_id": energy, "correspondent_id": works]), try await target(w, b, ["folder_id": energy])]])
        let filing = r.json["filing_id"] as? String ?? ""
        XCTAssertEqual(r.json["filed"] as? Int, 2, "\(r.json)")

        var history = try await call(app2, .GET, api(w) + "/filings", token: w.alice.token)
        XCTAssertEqual(history.status, .ok, "\(history.json)")
        XCTAssertTrue(same(items(history).first?["id"], filing))
        XCTAssertEqual(items(history).first?["documents"] as? Int, 2)
        XCTAssertEqual((items(history).first?["items"] as? [[String: Any]])?.count, 2)

        // somebody moved one of them since: it stays where it is and is reported
        _ = try await call(app1, .PATCH, api(w) + "/documents/\(b)", json: ["folder_id": elsewhere], token: w.alice.token)
        let undo = try await call(app1, .POST, api(w) + "/filings/\(filing)/undo", token: w.alice.token)
        XCTAssertEqual(undo.status, .ok, "\(undo.json)")
        XCTAssertEqual(undo.json["restored"] as? Int, 1)
        XCTAssertEqual((undo.json["skipped"] as? [[String: Any]])?.first?["code"] as? String, "changed_since")
        let back = try await docJSON(w, a)
        XCTAssertNil(back["folder_id"] as? String); XCTAssertNil(back["correspondent_id"] as? String); XCTAssertEqual(back["status"] as? String, "needs_review")
        try await aEq(self.same(try await docJSON(w, b)["folder_id"], elsewhere), true)
        try await aEq(try await count("dms_suggestions", where: "document_id = '\(a)' AND state = 'open'"), 1, "the proposal is open again")
        history = try await call(app1, .GET, api(w) + "/filings", token: w.alice.token)
        XCTAssertNotNil(items(history).first?["undone_at"] as? String)
        let twice = try await call(app1, .POST, api(w) + "/filings/\(filing)/undo", token: w.alice.token)
        XCTAssertEqual(twice.status, .conflict, "\(twice.json)")

        // "archive" gets a way back through the same history: filing is the only way to close a document in the new flow
        try await aEq(try await inbox(w)["total"] as? Int, 1)
    }

    func testAKIN4_undoStillWorksWhenTheOldTypeAndSenderAreGone() async throws {
        let w = try await world()
        let energy = try await folder(w, "Energie"), old = try await sender(w, "Alt Beispiel"), new = try await sender(w, "Neu Beispiel")
        func type(_ name: String) async throws -> String {
            try await call(app1, .POST, api(w) + "/types", json: ["name": name], token: w.alice.token).json["id"] as? String ?? ""
        }
        let before = try await type("Vorher"), after = try await type("Nachher")
        let a = try await document(w, "eins", sender: old)
        _ = try await call(app1, .PATCH, api(w) + "/documents/\(a)", json: ["document_type_id": before], token: w.alice.token)
        try await markRead()
        let r = try await file(w, ["documents": [try await target(w, a, ["folder_id": energy, "correspondent_id": new, "document_type_id": after])]])
        let filing = r.json["filing_id"] as? String ?? ""
        let gone = try await call(app1, .DELETE, api(w) + "/types/\(before)", token: w.alice.token)
        XCTAssertEqual(gone.status, .noContent, "\(gone.json)")
        try await db.raw("DELETE FROM contacts WHERE id = \(bind: UUID(uuidString: old)!)").run()

        let undo = try await call(app1, .POST, api(w) + "/filings/\(filing)/undo", token: w.alice.token)
        XCTAssertEqual(undo.status, .ok, "\(undo.json)")
        let back = try await docJSON(w, a)
        XCTAssertNil(back["folder_id"] as? String); XCTAssertNil(back["document_type_id"] as? String); XCTAssertNil(back["correspondent_id"] as? String)
    }

    // MARK: AK-IN-5 duplicates, read errors, passwords

    func testAKIN5_duplicatesAndReadErrorsAreExplainedAtTheDocument() async throws {
        let w = try await world()
        let first = try await document(w, "gleich")
        let r = try await upload(w.alice, w.tenantA, pdf("gleich"), query: "title=nochmal")
        let second = r.json["id"] as? String ?? ""
        let broken = try await document(w, "kaputt")
        try await markRead()
        try await db.raw("UPDATE dms_ingest_items SET state = 'failed_permanent', error_code = 'input_invalid', resume_state = 'ocr_queued' WHERE document_id = \(bind: UUID(uuidString: broken))").run()
        let value = try await inbox(w)
        XCTAssertTrue(same((entry(value, second)["duplicate"] as? [String: Any])?["document_id"], first), "\(value)")
        XCTAssertEqual(entry(value, broken)["group"] as? String, "unreadable")
        let error = entry(value, broken)["error"] as? [String: Any] ?? [:]
        XCTAssertEqual(error["code"] as? String, "input_invalid")
        XCTAssertEqual(error["action"] as? String, "file_manually")
        XCTAssertTrue((error["text"] as? String ?? "").contains("beschädigt"), "\(error)")
        XCTAssertEqual(entries(value).last?["group"] as? String, "unreadable")

        // a broken mailbox is one line with since when and why
        try await db.raw("""
            INSERT INTO dms_sources (tenant_id, kind, name, enabled, config, last_run_at, last_status, last_error, created_by)
            VALUES (\(bind: UUID(uuidString: w.tenantA)), 'mail', 'Rechnungen', true, '{}'::jsonb, now(), 'error', 'auth_failed', \(bind: UUID(uuidString: w.alice.userID)))
            """).run()
        let sources = try await inbox(w)["sources"] as? [[String: Any]] ?? []
        XCTAssertEqual(sources.first?["name"] as? String, "Rechnungen", "\(sources)")
        XCTAssertNotNil(sources.first?["since"] as? String)
        XCTAssertTrue((sources.first?["reason"] as? String ?? "").contains("Anmeld"), "\(sources)")
    }

    func testAKIN5_passwordUnlocksAPDFAndIsNeverStored() async throws {
        let w = try await world(), engine = PasswordEngine()
        let secret = "Tr0ub4dor-synthetic"
        let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("inbox-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let plain = dir.appendingPathComponent("plain.pdf"), locked = dir.appendingPathComponent("locked.pdf")
        try PasswordEngine.minimalPDF().write(to: plain)
        let made = try await ToolProcess.run("qpdf", ["--encrypt", secret, secret, "256", "--", plain.path, locked.path], workDir: dir, timeout: 30)
        XCTAssertEqual(made.exitCode, 0, made.stderr)
        let up = try await upload(w.alice, w.tenantA, try Data(contentsOf: locked), query: "title=gesperrt")
        let d = up.json["id"] as? String ?? ""
        try await drain(engine)
        var value = try await inbox(w)
        XCTAssertEqual((entry(value, d)["error"] as? [String: Any])?["action"] as? String, "password", "\(value)")

        let lines = PasswordLog()
        app1.logger = Logger(label: "test.inbox") { _ in PasswordLogHandler(lines: lines) }
        let path = api(w) + "/documents/\(d)/processing/password"
        let wrong = try await call(app1, .POST, path, json: ["password": "not-it-\(secret)"], token: w.alice.token)
        XCTAssertEqual(wrong.status, .unprocessableEntity, "\(wrong.json)")
        XCTAssertEqual((wrong.json["errors"] as? [[String: Any]])?.first?["code"] as? String, "wrong_password")
        let right = try await call(app1, .POST, path, json: ["password": secret], token: w.alice.token)
        XCTAssertEqual(right.status, .ok, "\(right.json)")
        try await drain(engine)
        value = try await inbox(w)
        XCTAssertNil(entry(value, d)["error"] as? [String: Any], "\(value)")
        try await aEq(try await count("dms_document_texts", where: "document_id = '\(d)'"), 1)

        XCTAssertFalse(lines.all.contains { $0.contains(secret) }, "not in the log")
        XCTAssertFalse(String(describing: wrong.json).contains(secret), "not echoed")
        for table in try await db.raw("SELECT table_name::text AS v FROM information_schema.tables WHERE table_schema = 'public' AND table_type = 'BASE TABLE'").all() {
            let name = try table.decode(column: "v", as: String.self)
            try await aEq(try await count("\"\(name)\" x", where: "to_jsonb(x)::text LIKE '%\(secret)%'"), 0, name)
        }
        let again = try await call(app1, .POST, path, json: ["password": secret], token: w.alice.token)
        XCTAssertEqual(again.status, .conflict, "\(again.json)")
    }

    // MARK: AK-IN-6 due dates and seen

    func testAKIN6_dueCanBeTickedOffAndNewIsPerPerson() async throws {
        let w = try await world(), engine = ScriptedOCREngine()
        let d = try await uploadText(w, engine, seed: "faellig", text: "Rechnung Nr. 9 Rechnungsdatum 01.02.2026 zahlbar bis 15.02.2026 Betrag 20,00 EUR")
        try await drain(engine)
        let path = api(w) + "/due"
        var due = try await call(app1, .GET, path, token: w.alice.token)
        XCTAssertEqual(due.status, .ok, "\(due.json)")
        XCTAssertEqual(items(due).first?["due_date"] as? String, "2026-02-15", "\(due.json)")
        XCTAssertEqual(items(due).first?["overdue"] as? Bool, true)
        try await aEq(try await call(app1, .GET, api(w) + "/stats", token: w.alice.token).json["due"] as? Int, 1)

        let done = try await call(app1, .PUT, api(w) + "/documents/\(d)/done", json: ["done": true], token: w.alice.token)
        XCTAssertEqual(done.status, .ok, "\(done.json)")
        XCTAssertNotNil(done.json["done_at"] as? String)
        try await aEq(self.items(try await call(app1, .GET, path, token: w.alice.token)).count, 0)
        due = try await call(app1, .GET, path + "?done=true", token: w.alice.token)
        XCTAssertEqual(items(due).count, 1)
        let stats = try await call(app1, .GET, api(w) + "/stats", token: w.alice.token)
        XCTAssertEqual(stats.json["due"] as? Int, 0); XCTAssertEqual(stats.json["overdue"] as? Int, 0)
        _ = try await call(app1, .PUT, api(w) + "/documents/\(d)/done", json: ["done": false], token: w.alice.token)
        try await aEq(self.items(try await call(app1, .GET, path, token: w.alice.token)).count, 1)

        let mia = try await addUser("member", handle: "mia", tenant: w.tenantA, by: w.alice)
        try await aEq(self.entry(try await inbox(w), d)["new"] as? Bool, true)
        let seen = try await call(app1, .POST, api(w) + "/documents/seen", json: ["ids": [d, UUID().uuidString]], token: w.alice.token)
        XCTAssertEqual(seen.json["seen"] as? Int, 1, "\(seen.json)")
        try await aEq(self.entry(try await inbox(w), d)["new"] as? Bool, false)
        try await aEq(self.entry(try await inbox(w, token: mia.token), d)["new"] as? Bool, true, "seen is per person")
    }

    // MARK: AK-IN-7 assistants

    func testAKIN7_anAssistantReadsTheInboxAndOnlyProposes() async throws {
        let w = try await world()
        let health = try await folder(w, "Gesundheit")
        let d = try await document(w, "rezept")
        try await markRead()
        let token = try await apiToken(w, ["dms.read", "dms.suggest"])
        var r = try await mcp(token, "dms_list_inbox")
        XCTAssertFalse(r.error, "\(r.value)")
        XCTAssertEqual(r.value["total"] as? Int, 1)
        XCTAssertEqual(entry(r.value, d)["group"] as? String, "no_folder")

        r = try await mcp(token, "dms_suggest", ["document_id": d, "kind": "folder", "value": ["folder_id": health], "reason": "Prescription"])
        XCTAssertFalse(r.error, "\(r.value)")
        r = try await mcp(token, "dms_list_inbox")
        XCTAssertTrue(same(proposedFolder(r.value, d)["id"], health), "\(r.value)")
        XCTAssertEqual(proposedFolder(r.value, d)["reason"] as? String, "Assistent: Prescription")
        try await aNil(try await docJSON(w, d)["folder_id"] as? String, "a proposal files nothing")

        let listed = try await mcp(token, "dms_list_suggestions")
        XCTAssertEqual((listed.value["items"] as? [[String: Any]])?.count, 1, "\(listed.value)")
        for name in ["dms_list_due", "dms_list_filings"] { let r = try await mcp(token, name); XCTAssertFalse(r.error, "\(name) \(r.value)") }
        r = try await mcp(token, "dms_suggest", ["document_id": d, "kind": "done", "value": ["done": "true"], "reason": "Paid"])
        XCTAssertFalse(r.error, "\(r.value)")
        try await aNil(try await docJSON(w, d)["done_at"] as? String, "ticking off needs a person")

        // there is no tool that files, and the token cannot call the route
        let tools = try await call(app1, .POST, "mcp", json: ["jsonrpc": "2.0", "id": 1, "method": "tools/list", "params": [String: Any]()], token: token)
        let names = ((tools.json["result"] as? [String: Any])?["tools"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }
        XCTAssertFalse(names.contains { $0.contains("_file_") || $0.contains("undo") || $0.contains("password") }, "\(names)")
        let direct = try await file(w, ["documents": [try await target(w, d, ["folder_id": health])]], token: token)
        XCTAssertTrue([.unauthorized, .forbidden].contains(direct.status), "\(direct.status)")

        // the person confirms
        let confirmed = try await file(w, ["documents": [try await target(w, d)], "use_proposals": true])
        XCTAssertEqual(confirmed.json["filed"] as? Int, 1, "\(confirmed.json)")
        try await aEq(self.same(try await docJSON(w, d)["folder_id"], health), true)
        try await aEq(try await count("dms_suggestions", where: "document_id = '\(d)' AND kind = 'folder' AND state = 'accepted'"), 1)
    }

    // MARK: AK-IN-8 tenants and roles

    func testAKIN8_otherCompaniesAndRoles() async throws {
        let w = try await world(), t = w.alice.token
        let mine = try await folder(w, "Geheim"), d = try await document(w, "meins")
        try await markRead()
        let filing = (try await file(w, ["documents": [try await target(w, d, ["folder_id": mine])]])).json["filing_id"] as? String ?? ""
        let other = (try await call(app1, .POST, "api/v1/tenants", json: ["name": "Fremd"], token: t)).json["id"] as? String ?? ""
        try await setModule(other, true, by: w.alice)
        let b = base(other)
        try await aEq(try await call(app1, .GET, b + "/inbox", token: t).json["total"] as? Int, 0)
        try await aEq(self.items(try await call(app1, .GET, b + "/filings", token: t)).count, 0)
        try await aEq(try await call(app1, .POST, b + "/filings/\(filing)/undo", token: t).status, .notFound)
        try await aEq(try await call(app1, .PUT, b + "/documents/\(d)/done", json: ["done": true], token: t).status, .notFound)
        try await aEq(try await call(app1, .POST, b + "/documents/\(d)/processing/password", json: ["password": "x"], token: t).status, .notFound)
        let foreign = try await call(app1, .POST, b + "/inbox/file", json: ["documents": [["id": d, "rev": 1]], "folder_id": mine], token: t)
        XCTAssertEqual(foreign.status, .unprocessableEntity, "\(foreign.json)")

        let advisor = try await addUser("tax_advisor", handle: "theo", tenant: w.tenantA, by: w.alice), viewer = try await addUser("customer_viewer", handle: "vera", tenant: w.tenantA, by: w.alice)
        let member = try await addUser("member", handle: "mia", tenant: w.tenantA, by: w.alice)
        try await aEq(try await call(app1, .GET, api(w) + "/inbox", token: viewer.token).status, .forbidden)
        try await aEq(try await call(app1, .GET, api(w) + "/inbox", token: advisor.token).status, .ok)
        try await aNil(try await inbox(w, token: member.token)["sources"] as? [Any], "mailboxes only for people who may see them")
        try await aEq(try await call(app1, .POST, api(w) + "/filings/\(filing)/undo", token: advisor.token).status, .forbidden)
        try await aEq(try await call(app1, .PUT, api(w) + "/documents/\(d)/done", json: ["done": true], token: advisor.token).status, .forbidden)
    }
}

/// Fails like the real reader while the file is encrypted.
private final class PasswordEngine: OCRExtracting, @unchecked Sendable {
    func extract(input: URL, mime: String, workDir: URL) async throws -> OCRExtraction {
        if try Data(contentsOf: input).range(of: Data("/Encrypt".utf8)) != nil { throw OCRFailure(code: "pdf_encrypted", permanent: true) }
        return OCRExtraction(text: "unlocked synthetic text", lang: "de", engine: "fake", archive: nil, pages: 1, usedOCR: false, pdfa: false)
    }

    static func minimalPDF() -> Data {
        var body = "%PDF-1.4\n", offsets: [Int] = []
        for object in ["<< /Type /Catalog /Pages 2 0 R >>", "<< /Type /Pages /Kids [3 0 R] /Count 1 >>", "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 200 200] >>"] {
            offsets.append(body.utf8.count)
            body += "\(offsets.count) 0 obj\n\(object)\nendobj\n"
        }
        let xref = body.utf8.count
        body += "xref\n0 4\n0000000000 65535 f \n" + offsets.map { String(format: "%010d 00000 n \n", $0) }.joined()
        body += "trailer\n<< /Size 4 /Root 1 0 R >>\nstartxref\n\(xref)\n%%EOF\n"
        return Data(body.utf8)
    }
}

private final class PasswordLog: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []
    func append(_ line: String) { lock.withLock { lines.append(line) } }
    var all: [String] { lock.withLock { lines } }
}

private struct PasswordLogHandler: LogHandler {
    let lines: PasswordLog
    var metadata: Logger.Metadata = [:]
    var logLevel: Logger.Level = .trace
    subscript(metadataKey key: String) -> Logger.Metadata.Value? {
        get { metadata[key] }
        set { metadata[key] = newValue }
    }
    func log(level: Logger.Level, message: Logger.Message, metadata: Logger.Metadata?, source: String, file: String, function: String, line: UInt) {
        lines.append("\(level) \(message) \(self.metadata.merging(metadata ?? [:]) { _, new in new })")
    }
}
