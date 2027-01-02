import XCTVapor
import Fluent
import SQLKit
@testable import HubCore
@testable import HubKit
@testable import HubModuleDMS

// MCP-Server V1 (Karte 7D0C2DE4): `POST /mcp` als Adapter derselben DMS-Dienste. Alles synthetisch (erfundene Titel, example.org).
// AK-MCP-1 Lesen (Suche, Metadaten, OCR-Text, Klärstapel)    AK-MCP-2 Vorschlag (Quelle ai, nichts ändert sich ohne Bestätigung, kein Löschen)
// AK-MCP-3 Scope, Mandant, ungültiges Token (Rate-Limit), Protokoll je Aufruf
final class MCPTests: DMSTestBase {
    struct Doc { let id: String; let title: String }

    func makeToken(_ s: TestSession, tenant: String, scopes: [String]) async throws -> (id: String, token: String) {
        let r = try await call(app1, .POST, "api/v1/auth/api-tokens", json: ["name": "MCP Test", "scopes": scopes, "tenant_id": tenant], token: s.token)
        XCTAssertEqual(r.status, .created, "\(r.json)")
        return (r.json["id"] as? String ?? "", r.json["token"] as? String ?? "")
    }

    /// JSON-RPC-Aufruf an `/mcp`.
    func rpc(_ token: String?, _ method: String, _ params: [String: Any] = [:], id: Int = 1) async throws -> Resp {
        try await call(app1, .POST, "mcp", json: ["jsonrpc": "2.0", "id": id, "method": method, "params": params], token: token)
    }

    func tool(_ token: String, _ name: String, _ arguments: [String: Any] = [:]) async throws -> (error: Bool, value: [String: Any]) {
        let r = try await rpc(token, "tools/call", ["name": name, "arguments": arguments])
        XCTAssertEqual(r.status, .ok, "\(r.json)")
        let result = r.json["result"] as? [String: Any] ?? [:]
        return (result["isError"] as? Bool ?? true, result["structuredContent"] as? [String: Any] ?? [:])
    }

    func errorCode(_ r: (error: Bool, value: [String: Any])) -> String? { (r.value["error"] as? [String: Any])?["code"] as? String }

    func assertErr(_ token: String, _ name: String, _ arguments: [String: Any] = [:], _ code: String, line: UInt = #line) async throws {
        let r = try await tool(token, name, arguments)
        XCTAssertTrue(r.error, "\(r.value)", line: line)
        XCTAssertEqual(errorCode(r), code, line: line)
    }

    func names(_ token: String) async throws -> [String] {
        let r = try await rpc(token, "tools/list")
        XCTAssertEqual(r.status, .ok, "\(r.json)")
        let result: [String: Any] = r.json["result"] as? [String: Any] ?? [:]
        let tools: [[String: Any]] = result["tools"] as? [[String: Any]] ?? []
        return tools.compactMap { $0["name"] as? String }.sorted()
    }

    func doc(_ w: World, _ seed: String, title: String, text: String? = nil, tenant: String? = nil, by: TestSession? = nil) async throws -> Doc {
        let r = try await upload(by ?? w.alice, tenant ?? w.tenantA, pdf(seed), query: "title=\(title)")
        XCTAssertEqual(r.status, .created, "\(r.json)")
        let id = r.json["id"] as! String
        if let text {
            let docID = UUID(uuidString: id)!
            let tenantID = UUID(uuidString: tenant ?? w.tenantA)!
            let database: any Database = app1.db(.psql)
            _ = try await DMSTexts.add(document: docID, tenant: tenantID, engine: "test", lang: "de", text: text, on: database)
        }
        return Doc(id: id, title: title)
    }

    func auditRows() async throws -> [(tool: String?, ok: Bool, code: String?)] {
        try await db.raw("SELECT tool, ok, error_code FROM mcp_audit ORDER BY occurred_at, id").all().map {
            (try $0.decode(column: "tool", as: String?.self), try $0.decode(column: "ok", as: Bool.self), try $0.decode(column: "error_code", as: String?.self))
        }
    }

    func tag(_ w: World, _ name: String) async throws -> String {
        let r = try await call(app1, .POST, base(w.tenantA) + "/tags", json: ["name": name], token: w.alice.token)
        XCTAssertEqual(r.status, .created, "\(r.json)")
        return r.json["id"] as! String
    }

    // MARK: AK-MCP-1 Lesen

    func testAKMCP1_toolsFollowTheScopes() async throws {
        let w = try await world()
        let read = try await makeToken(w.alice, tenant: w.tenantA, scopes: ["dms.read"]).token
        let suggest = try await makeToken(w.alice, tenant: w.tenantA, scopes: ["dms.suggest"]).token
        let both = try await makeToken(w.alice, tenant: w.tenantA, scopes: ["dms.read", "dms.suggest"]).token
        let readTools = ["dms_get_document", "dms_get_document_text", "dms_list_documents", "dms_list_folders", "dms_list_inbox", "dms_list_kinds", "dms_search"]
        try await XCTAssertEqualAsync(try await names(read), readTools)
        try await XCTAssertEqualAsync(try await names(suggest), ["dms_suggest", "dms_suggest_many"])
        try await XCTAssertEqualAsync(try await names(both), (readTools + ["dms_suggest", "dms_suggest_many"]).sorted())
        // der Server meldet sich mit Name und Protokollversion
        let initialize = try await rpc(read, "initialize", ["protocolVersion": "2025-06-18"])
        let result = initialize.json["result"] as? [String: Any] ?? [:]
        XCTAssertEqual((result["serverInfo"] as? [String: Any])?["name"] as? String, "lab-hub")
        XCTAssertEqual(result["protocolVersion"] as? String, "2025-06-18")
    }

    // card 62A39513: folders and automatic folders are sorted by AI clients through their own access
    func testFolderToolsNeedTheirOwnScope() async throws {
        let w = try await world()
        let read = try await makeToken(w.alice, tenant: w.tenantA, scopes: ["dms.read"]).token
        let folders = try await makeToken(w.alice, tenant: w.tenantA, scopes: ["dms.folders.write"]).token
        try await XCTAssertEqualAsync(try await names(folders), ["dms_create_folder", "dms_delete_auto_folder", "dms_delete_folder", "dms_save_auto_folder", "dms_update_folder"])
        let denied = try await rpc(read, "tools/call", ["name": "dms_create_folder", "arguments": ["name": "Wohnung"]])
        XCTAssertTrue(denied.json["error"] != nil || (denied.json["result"] as? [String: Any])?["isError"] as? Bool == true, "\(denied.json)")

        let created = try await tool(folders, "dms_create_folder", ["name": "Wohnung"])
        XCTAssertFalse(created.error, "\(created.value)")
        let id = try XCTUnwrap(created.value["id"] as? String)
        let renamed = try await tool(folders, "dms_update_folder", ["folder_id": id, "name": "Haus"])
        XCTAssertEqual(renamed.value["name"] as? String, "Haus", "\(renamed.value)")
        let auto = try await tool(folders, "dms_save_auto_folder", ["name": "Rechnungen", "filter": ["q": "rechnung"]])
        XCTAssertFalse(auto.error, "\(auto.value)")
        let autoID = try XCTUnwrap(auto.value["id"] as? String)
        let changed = try await tool(folders, "dms_save_auto_folder", ["auto_folder_id": autoID, "group_by": "year"])
        XCTAssertEqual(changed.value["group_by"] as? String, "year", "\(changed.value)")
        let removed = try await tool(folders, "dms_delete_auto_folder", ["auto_folder_id": autoID])
        XCTAssertFalse(removed.error, "\(removed.value)")
        let stale = try await tool(folders, "dms_delete_folder", ["folder_id": id, "expected_documents": 3])
        XCTAssertTrue(stale.error, "\(stale.value)")
        let deleted = try await tool(folders, "dms_delete_folder", ["folder_id": id, "expected_documents": 0])
        XCTAssertFalse(deleted.error, "\(deleted.value)")
    }

    func testAKMCP1_searchMetadataTextAndInbox() async throws {
        let w = try await world()
        let rechnung = try await doc(w, "a", title: "Stromrechnung Januar", text: "Rechnung der Stadtwerke Beispielstadt über 84,30 EUR Verbrauch Strom")
        let vertrag = try await doc(w, "b", title: "Mietvertrag Lager", text: "Mietvertrag zwischen Beispiel GmbH und Muster KG")
        let token = try await makeToken(w.alice, tenant: w.tenantA, scopes: ["dms.read"]).token

        // Suche: Volltext trifft nur das passende Dokument; ohne Suchbegriff Durchsuchen
        let found = try await tool(token, "dms_search", ["query": "Stadtwerke"])
        XCTAssertFalse(found.error, "\(found.value)")
        let hits = found.value["items"] as? [[String: Any]] ?? []
        XCTAssertEqual(hits.compactMap { $0["id"] as? String }, [rechnung.id])
        XCTAssertEqual(hits.first?["title"] as? String, rechnung.title)
        let browse = try await tool(token, "dms_search", ["limit": 1])
        XCTAssertEqual((browse.value["items"] as? [[String: Any]])?.count, 1)
        XCTAssertNotNil(browse.value["next_cursor"] as? String)

        // Metadaten
        let meta = try await tool(token, "dms_get_document", ["document_id": vertrag.id])
        XCTAssertFalse(meta.error, "\(meta.value)")
        XCTAssertEqual(meta.value["id"] as? String, vertrag.id)
        XCTAssertEqual(meta.value["title"] as? String, vertrag.title)
        XCTAssertNotNil(meta.value["files"])
        let origin = meta.value["origin"] as? [String: Any]
        XCTAssertEqual(origin?["kind"] as? String, "upload", "where the document came from (card E48E431C)")
        XCTAssertNotNil(origin?["at"] as? String)
        XCTAssertNotNil(origin?["by"] as? String)

        // OCR-Text, in Abschnitten
        let text = try await tool(token, "dms_get_document_text", ["document_id": rechnung.id])
        XCTAssertFalse(text.error, "\(text.value)")
        XCTAssertEqual(text.value["text"] as? String, "Rechnung der Stadtwerke Beispielstadt über 84,30 EUR Verbrauch Strom")
        XCTAssertEqual(text.value["truncated"] as? Bool, false)
        let part = try await tool(token, "dms_get_document_text", ["document_id": rechnung.id, "offset": 3, "limit": 7])
        XCTAssertEqual(part.value["text"] as? String, "hnung d")
        XCTAssertEqual(part.value["truncated"] as? Bool, true)
        // Dokument ohne Text: leerer Text, kein Fehler
        let none = try await doc(w, "c", title: "Ohne Text")
        let empty = try await tool(token, "dms_get_document_text", ["document_id": none.id])
        XCTAssertFalse(empty.error, "\(empty.value)")
        XCTAssertEqual(empty.value["text"] as? String, "")

        // Klärstapel: offene Vorschläge, entschiedene nicht
        let tagID = try await tag(w, "Strom")
        for (key, state) in [("open", "open"), ("done", "rejected")] {
            try await db.raw("""
                INSERT INTO dms_suggestions (tenant_id, document_id, kind, value, value_key, source, confidence, reason, state, decided_at)
                VALUES (\(bind: UUID(uuidString: w.tenantA)!), \(bind: UUID(uuidString: rechnung.id)!), 'tag', \(bind: "{\"tag_id\":\"\(tagID)\"}")::text::jsonb, \(bind: key), 'contact_match', 0.5, 'Test',
                        \(bind: state), CASE WHEN \(bind: state) = 'open' THEN NULL ELSE now() END)
                """).run()
        }
        let inbox = try await tool(token, "dms_list_inbox")
        XCTAssertFalse(inbox.error, "\(inbox.value)")
        let open = inbox.value["items"] as? [[String: Any]] ?? []
        XCTAssertEqual(open.count, 1)
        XCTAssertEqual(open.first?["document_id"] as? String, rechnung.id)
        XCTAssertEqual(open.first?["state"] as? String, "open")

        // falsche Eingaben: Fehler im Ergebnis, kein HTTP-Fehler
        try await assertErr(token, "dms_get_document", ["document_id": "kein-uuid"], "invalid_arguments")
        try await assertErr(token, "dms_get_document", ["document_id": UUID().uuidString], "not_found")
        try await assertErr(token, "dms_search", ["limit": 5000], "invalid_arguments")
    }

    // MARK: AK-MCP-2 Vorschlag

    func testAKMCP2_suggestionLandsInInboxAsAIAndChangesNothing() async throws {
        let w = try await world()
        let d = try await doc(w, "s", title: "Brief vom Amt", text: "Schreiben der Behörde")
        let tagID = try await tag(w, "Amt")
        let token = try await makeToken(w.alice, tenant: w.tenantA, scopes: ["dms.read", "dms.suggest"]).token
        let before = try await call(app1, .GET, base(w.tenantA) + "/documents/\(d.id)", token: w.alice.token)

        let made = try await tool(token, "dms_suggest", ["document_id": d.id, "kind": "tag", "value": ["tag_id": tagID], "reason": "Absender ist eine Behörde", "confidence": 0.8])
        XCTAssertFalse(made.error, "\(made.value)")
        XCTAssertEqual(made.value["source"] as? String, "ai")
        XCTAssertEqual(made.value["state"] as? String, "open")
        XCTAssertEqual(made.value["applied_automatically"] as? Bool, false)
        let suggestionID = made.value["id"] as! String

        // im Klärstapel sichtbar, in der Oberfläche (Sitzungsroute) auch
        let inbox = try await tool(token, "dms_list_inbox")
        XCTAssertEqual((inbox.value["items"] as? [[String: Any]])?.compactMap { $0["id"] as? String }, [suggestionID])
        XCTAssertEqual((inbox.value["items"] as? [[String: Any]])?.first?["source"] as? String, "ai")
        let ui = try await call(app1, .GET, base(w.tenantA) + "/suggestions", token: w.alice.token)
        XCTAssertEqual((ui.json["items"] as? [[String: Any]])?.first?["source"] as? String, "ai")

        // ein Vorschlag ändert nichts: Dokument unverändert (Stand, Tags)
        let after = try await call(app1, .GET, base(w.tenantA) + "/documents/\(d.id)", token: w.alice.token)
        XCTAssertEqual(after.json["rev"] as? Int, before.json["rev"] as? Int)
        XCTAssertEqual((after.json["tag_ids"] as? [String]) ?? [], [])

        // zweimal derselbe Vorschlag legt keinen zweiten an
        let again = try await tool(token, "dms_suggest", ["document_id": d.id, "kind": "tag", "value": ["tag_id": tagID], "reason": "Noch einmal"])
        XCTAssertFalse(again.error, "\(again.value)")
        XCTAssertEqual(again.value["id"] as? String, suggestionID)
        let count = try await scalar("SELECT count(*)::text AS v FROM dms_suggestions WHERE source = 'ai'", as: String.self)
        XCTAssertEqual(count, "1")

        // erst die Bestätigung durch einen Nutzer übernimmt ihn
        let accepted = try await call(app1, .POST, base(w.tenantA) + "/suggestions/\(suggestionID)/accept", token: w.alice.token)
        XCTAssertEqual(accepted.status, .ok, "\(accepted.json)")
        let applied = try await call(app1, .GET, base(w.tenantA) + "/documents/\(d.id)", token: w.alice.token)
        XCTAssertEqual(applied.json["tag_ids"] as? [String], [tagID])
    }

    /// AK-FO-4 (card 02AB965A): an AI lists folders and proposes one; only a person files the document. Automatic folders are those of the token's owner.
    func testAKFO4_listFoldersAndProposeOne() async throws {
        let w = try await world(), d = try await doc(w, "fo", title: "Befund")
        let token = try await makeToken(w.alice, tenant: w.tenantA, scopes: ["dms.read", "dms.suggest"]).token
        let doctor = try await call(app1, .POST, base(w.tenantA) + "/folders", json: ["name": "Arzt"], token: w.alice.token)
        let id = doctor.json["id"] as? String ?? UUID().uuidString
        let dentist = try await call(app1, .POST, base(w.tenantA) + "/folders", json: ["name": "Zahnarzt", "parent_id": id], token: w.alice.token)
        XCTAssertEqual(dentist.status, .created, "\(dentist.json)")
        _ = try await call(app1, .POST, base(w.tenantA) + "/views", json: ["name": "Strom", "filter": ["q": "Strom"]], token: w.alice.token)
        let listed = try await tool(token, "dms_list_folders")
        XCTAssertEqual((listed.value["folders"] as? [[String: Any]])?.compactMap { $0["path"] as? String }, ["Arzt", "Arzt / Zahnarzt"], "\(listed.value)")
        XCTAssertEqual(listed.value["inbox"] as? Int, 1)
        XCTAssertEqual((listed.value["automatic_folders"] as? [[String: Any]])?.compactMap { $0["name"] as? String }, ["Strom"])

        let made = try await tool(token, "dms_suggest", ["document_id": d.id, "kind": "folder", "value": ["folder_id": id], "reason": "Befund einer Praxis"])
        XCTAssertFalse(made.error, "\(made.value)")
        let before = try await call(app1, .GET, base(w.tenantA) + "/documents/\(d.id)", token: w.alice.token)
        XCTAssertNil(before.json["folder_id"] as? String, "a proposal files nothing")
        let accepted = try await call(app1, .POST, base(w.tenantA) + "/suggestions/\(made.value["id"] ?? "")/accept", token: w.alice.token)
        XCTAssertEqual(accepted.status, .ok, "\(accepted.json)")
        let found = try await tool(token, "dms_search", ["folder_id": id])
        XCTAssertEqual((found.value["items"] as? [[String: Any]])?.compactMap { $0["folder_id"] as? String }, [id])
        let inbox = try await tool(token, "dms_search", ["folder_id": "inbox"])
        XCTAssertEqual((inbox.value["items"] as? [[String: Any]])?.count, 0)
        try await assertErr(token, "dms_suggest", ["document_id": d.id, "kind": "folder", "value": ["folder_id": UUID().uuidString], "reason": "x"], "invalid_arguments")
        // storage paths are no longer offered: people see folders only
        try await assertErr(token, "dms_suggest", ["document_id": d.id, "kind": "path", "value": ["storage_path_id": UUID().uuidString], "reason": "x"], "invalid_arguments")
    }

    func testAKMCP2_suggestionInputIsValidated() async throws {
        let w = try await world()
        let d = try await doc(w, "v", title: "Prüfung")
        let token = try await makeToken(w.alice, tenant: w.tenantA, scopes: ["dms.suggest"]).token
        func code(_ args: [String: Any]) async throws -> String? { errorCode(try await tool(token, "dms_suggest", args)) }
        let ok: [String: Any] = ["document_id": d.id, "kind": "title", "value": ["title": "Neuer Titel"], "reason": "Passt besser"]
        // unbekannte Art, fehlender Grund, falsche Wertform, unbekanntes Ziel, unbekanntes Dokument
        var bad = ok; bad["kind"] = "delete"
        let unknownKind = try await code(bad); XCTAssertEqual(unknownKind, "invalid_arguments")
        bad = ok; bad["reason"] = ""
        let emptyReason = try await code(bad); XCTAssertEqual(emptyReason, "invalid_arguments")
        bad = ok; bad["value"] = ["unknown": "x"]
        let wrongShape = try await code(bad); XCTAssertEqual(wrongShape, "invalid_arguments")
        bad = ok; bad["kind"] = "tag"; bad["value"] = ["tag_id": UUID().uuidString]
        let unknownTarget = try await code(bad); XCTAssertEqual(unknownTarget, "invalid_arguments")
        bad = ok; bad["document_id"] = UUID().uuidString
        let unknownDocument = try await code(bad); XCTAssertEqual(unknownDocument, "not_found")
        bad = ok; bad["confidence"] = 1.5
        let confidence = try await code(bad); XCTAssertEqual(confidence, "invalid_arguments")
        // Dokument im Papierkorb nimmt keine Vorschläge an
        let trashed = try await call(app1, .POST, base(w.tenantA) + "/documents/\(d.id)/trash", json: ["reason": "Test"], token: w.alice.token)
        XCTAssertEqual(trashed.status, .ok, "\(trashed.json)")
        let inTrash = try await code(ok); XCTAssertEqual(inTrash, "document_trashed")
        let n = try await scalar("SELECT count(*)::text AS v FROM dms_suggestions", as: String.self)
        XCTAssertEqual(n, "0")
    }

    /// Abnahme f-d23b8dbb Befund 2: die Karte nennt auch Betrag und Notiz. Beide landen als Vorschlag im Klärstapel und ändern erst mit der Annahme etwas.
    func testAKMCP2_amountAndNoteSuggestions() async throws {
        let w = try await world()
        let d = try await doc(w, "bn", title: "Rechnung Büromaterial")
        let token = try await makeToken(w.alice, tenant: w.tenantA, scopes: ["dms.read", "dms.suggest"]).token
        let amountField = try await call(app1, .POST, base(w.tenantA) + "/custom-fields", json: ["name": "Betrag", "code": "betrag", "data_type": "decimal"], token: w.alice.token)
        XCTAssertEqual(amountField.status, .created, "\(amountField.json)")
        let textField = try await call(app1, .POST, base(w.tenantA) + "/custom-fields", json: ["name": "Referenz", "code": "referenz", "data_type": "string"], token: w.alice.token)
        XCTAssertEqual(textField.status, .created, "\(textField.json)")
        // Eingaben: falsche Schreibweise, Feld ist kein Dezimalfeld, unbekanntes Feld, leere Notiz, zu lange Notiz
        try await assertErr(token, "dms_suggest", ["document_id": d.id, "kind": "amount", "value": ["field": "betrag", "amount": "12,50 EUR"], "reason": "x"], "invalid_arguments")
        try await assertErr(token, "dms_suggest", ["document_id": d.id, "kind": "amount", "value": ["field": "referenz", "amount": "12.50"], "reason": "x"], "invalid_arguments")
        try await assertErr(token, "dms_suggest", ["document_id": d.id, "kind": "amount", "value": ["field": "gibtsnicht", "amount": "12.50"], "reason": "x"], "invalid_arguments")
        try await assertErr(token, "dms_suggest", ["document_id": d.id, "kind": "amount", "value": ["amount": "12.50"], "reason": "x"], "invalid_arguments")
        try await assertErr(token, "dms_suggest", ["document_id": d.id, "kind": "note", "value": ["body": "  "], "reason": "x"], "invalid_arguments")
        try await assertErr(token, "dms_suggest", ["document_id": d.id, "kind": "note", "value": ["body": String(repeating: "a", count: 2001)], "reason": "x"], "invalid_arguments")
        let none = try await scalar("SELECT count(*)::text AS v FROM dms_suggestions", as: String.self)
        XCTAssertEqual(none, "0")

        let amount = try await tool(token, "dms_suggest", ["document_id": d.id, "kind": "amount", "value": ["field": "betrag", "amount": "119.00"], "reason": "Bruttosumme im Text", "confidence": 0.7])
        XCTAssertFalse(amount.error, "\(amount.value)")
        XCTAssertEqual(amount.value["kind"] as? String, "amount"); XCTAssertEqual(amount.value["source"] as? String, "ai")
        let note = try await tool(token, "dms_suggest", ["document_id": d.id, "kind": "note", "value": ["body": "Skonto bis Monatsende möglich"], "reason": "Hinweis im Dokument"])
        XCTAssertFalse(note.error, "\(note.value)")
        let again = try await tool(token, "dms_suggest", ["document_id": d.id, "kind": "amount", "value": ["field": "betrag", "amount": "119.00"], "reason": "noch einmal"])
        XCTAssertEqual(again.value["id"] as? String, amount.value["id"] as? String)
        let inbox = try await tool(token, "dms_list_inbox", ["kind": "amount"])
        XCTAssertEqual((inbox.value["items"] as? [[String: Any]])?.count, 1)

        // vor der Annahme ändert sich nichts
        let fields = try await scalar("SELECT count(*)::text AS v FROM dms_document_fields", as: String.self), notes = try await scalar("SELECT count(*)::text AS v FROM dms_document_notes", as: String.self)
        XCTAssertEqual(fields, "0"); XCTAssertEqual(notes, "0")
        for id in [amount.value["id"], note.value["id"]] {
            let r = try await call(app1, .POST, base(w.tenantA) + "/suggestions/\(id as! String)/accept", token: w.alice.token)
            XCTAssertEqual(r.status, .ok, "\(r.json)")
        }
        let value = try await scalar("SELECT value_numeric::text AS v FROM dms_document_fields", as: String.self)
        XCTAssertEqual(value, "119.00")
        let body = try await scalar("SELECT body AS v FROM dms_document_notes", as: String.self)
        XCTAssertEqual(body, "Skonto bis Monatsende möglich")
    }

    func testAKMCP2_noDeleteAndNoRightsChange() async throws {
        let w = try await world()
        let d = try await doc(w, "x", title: "Bleibt")
        let token = try await makeToken(w.alice, tenant: w.tenantA, scopes: ["dms.read", "dms.suggest"]).token
        for tool in try await names(token) {
            for word in ["delete", "trash", "purge", "remove", "restore", "role", "member", "permission", "grant", "accept", "update", "patch"] {
                XCTAssertFalse(tool.contains(word), "Werkzeug \(tool) enthält \(word)")
            }
        }
        for name in ["dms_delete_document", "dms_trash_document", "dms_accept_suggestion", "dms_set_role"] {
            let r = try await tool(token, name, ["document_id": d.id])
            XCTAssertTrue(r.error)
            XCTAssertEqual(errorCode(r), "unknown_tool")
        }
        // Changing a document needs its own scope (card 19349F2B); reading and proposing do not reach it.
        let refused = try await tool(token, "dms_update_document", ["document_id": d.id, "amount": "1"])
        XCTAssertTrue(refused.error)
        XCTAssertEqual(errorCode(refused), "insufficient_scope")
        let stillThere = try await call(app1, .GET, base(w.tenantA) + "/documents/\(d.id)", token: w.alice.token)
        XCTAssertEqual(stillThere.status, .ok)
        XCTAssertNil(stillThere.json["trashed_at"] as? String)
    }

    // MARK: AK-MCP-3 Scope, Mandant, Token, Protokoll

    func testAKMCP3_scopeViolationIsRejectedAndLogged() async throws {
        let w = try await world()
        let d = try await doc(w, "sc", title: "Scope")
        let read = try await makeToken(w.alice, tenant: w.tenantA, scopes: ["dms.read"]).token
        let suggest = try await makeToken(w.alice, tenant: w.tenantA, scopes: ["dms.suggest"]).token
        let upload = try await makeToken(w.alice, tenant: w.tenantA, scopes: ["dms.upload"]).token
        let byRead = try await tool(read, "dms_suggest", ["document_id": d.id, "kind": "title", "value": ["title": "X"], "reason": "Test"])
        XCTAssertTrue(byRead.error); XCTAssertEqual(errorCode(byRead), "insufficient_scope")
        let bySuggest = try await tool(suggest, "dms_search")
        XCTAssertTrue(bySuggest.error); XCTAssertEqual(errorCode(bySuggest), "insufficient_scope")
        let byUpload = try await tool(upload, "dms_get_document", ["document_id": d.id])
        XCTAssertTrue(byUpload.error); XCTAssertEqual(errorCode(byUpload), "insufficient_scope")
        let rows = try await auditRows()
        XCTAssertEqual(rows.map(\.tool), ["dms_suggest", "dms_search", "dms_get_document"])
        XCTAssertEqual(rows.map(\.ok), [false, false, false])
        XCTAssertEqual(rows.map(\.code), ["insufficient_scope", "insufficient_scope", "insufficient_scope"])
        let n = try await scalar("SELECT count(*)::text AS v FROM dms_suggestions", as: String.self)
        XCTAssertEqual(n, "0")
    }

    func testAKMCP3_foreignTenantAndRoleAreRespected() async throws {
        let w = try await world()
        let secret = try await doc(w, "t", title: "Geheimer Brief", text: "Vertraulicher Inhalt Alpha")
        let b = (try await call(app1, .POST, "api/v1/tenants", json: ["name": "Zweiter Mandant"], token: w.alice.token)).json["id"] as! String
        try await setModule(b, true, by: w.alice)
        let ownB = try await doc(w, "u", title: "Brief in B", text: "Vertraulicher Inhalt Beta", tenant: b)
        let tokenB = try await makeToken(w.alice, tenant: b, scopes: ["dms.read", "dms.suggest"]).token
        // Token gilt nur im eigenen Mandanten: fremdes Dokument = nicht gefunden, Suche sieht es nicht, Vorschlag darauf scheitert
        try await assertErr(tokenB, "dms_get_document", ["document_id": secret.id], "not_found")
        try await assertErr(tokenB, "dms_get_document_text", ["document_id": secret.id], "not_found")
        let search = try await tool(tokenB, "dms_search", ["query": "Vertraulicher"])
        XCTAssertEqual((search.value["items"] as? [[String: Any]])?.compactMap { $0["id"] as? String }, [ownB.id])
        try await assertErr(tokenB, "dms_suggest", ["document_id": secret.id, "kind": "title", "value": ["title": "Y"], "reason": "Test"], "not_found")
        // Mandant lässt sich nicht per Argument wählen
        let override = try await tool(tokenB, "dms_search", ["query": "Vertraulicher", "tenant_id": w.tenantA])
        XCTAssertEqual(errorCode(override), "invalid_arguments")

        // Modul im Mandanten aus: keine Werkzeuge, Aufruf abgewiesen
        try await setModule(b, false, by: w.alice)
        try await XCTAssertEqualAsync(try await names(tokenB), [])
        try await assertErr(tokenB, "dms_search", [:], "module_disabled")

        // Rolle ohne Recht (Steuerberater darf lesen, aber keine Vorschläge entscheiden/anlegen)
        let advisor = try await addUser("tax_advisor", handle: "berta", tenant: w.tenantA, by: w.alice)
        let advisorToken = try await makeToken(advisor, tenant: w.tenantA, scopes: ["dms.read", "dms.suggest"]).token
        let advisorRead = try await tool(advisorToken, "dms_get_document", ["document_id": secret.id])
        XCTAssertFalse(advisorRead.error)
        try await assertErr(advisorToken, "dms_suggest", ["document_id": secret.id, "kind": "title", "value": ["title": "Z"], "reason": "Test"], "forbidden")
    }

    func testAKMCP3_invalidTokensAreRejectedAndRateLimited() async throws {
        let w = try await world()
        app1.authSettings?.rateLimitMax = 2
        let good = try await makeToken(w.alice, tenant: w.tenantA, scopes: ["dms.read"])
        // gültiges Token geht, solange das Limit nicht erreicht ist
        let ok = try await rpc(good.token, "ping")
        XCTAssertEqual(ok.status, .ok, "\(ok.json)")
        // ohne Token, falscher Aufbau, unbekanntes Token: 401 mit Hinweis auf die Anmeldung
        let none = try await rpc(nil, "ping")
        XCTAssertEqual(none.status, .unauthorized)
        XCTAssertNotNil(none.headers.first(name: .wwwAuthenticate))
        let wrong = try await rpc("lhp_" + String(repeating: "a", count: 43), "ping")
        XCTAssertEqual(wrong.status, .unauthorized)
        let session = try await rpc(w.alice.token, "ping")   // Sitzungstoken sind kein MCP-Zugang
        XCTAssertEqual(session.status, .unauthorized)
        // nach zwei Fehlversuchen (ohne Token zählt nicht) von derselben Adresse: 429 mit Retry-After, auch für das gültige Token
        let blocked = try await rpc("lhp_" + String(repeating: "b", count: 43), "ping")
        XCTAssertEqual(blocked.status, .tooManyRequests)
        XCTAssertNotNil(blocked.headers.first(name: .retryAfter))
        // das gültige Token des Besitzers bleibt trotzdem nutzbar (Adresse kann geteilt sein)
        let stillGood = try await rpc(good.token, "ping")
        XCTAssertEqual(stillGood.status, .ok, "\(stillGood.json)")

        // widerrufenes Token: 401
        app1.authSettings?.rateLimitMax = 10_000
        try await db.raw("DELETE FROM rate_limit_events").run()
        let revoke = try await call(app1, .DELETE, "api/v1/auth/api-tokens/\(good.id)", token: w.alice.token)
        XCTAssertEqual(revoke.status, .noContent)
        let revoked = try await rpc(good.token, "ping")
        XCTAssertEqual(revoked.status, .unauthorized)
        // abgewiesene Aufrufe stehen im Protokoll, ohne Token-Inhalt
        let rows = try await auditRows()
        XCTAssertTrue(rows.contains { !$0.ok && $0.code == "invalid_token" })
        let leaked = try await scalar("SELECT count(*)::text AS v FROM mcp_audit x WHERE x::text LIKE '%' || \(good.token.sqlLiteral) || '%'", as: String.self)
        XCTAssertEqual(leaked, "0")
    }

    func testAKMCP3_perTokenBudgetAndToolListFollowsRole() async throws {
        let w = try await world()
        let t = try await makeToken(w.alice, tenant: w.tenantA, scopes: ["dms.read"])
        // Budget je Token: ab der 121. Anfrage in 5 Minuten 429, andere Token unberührt
        let other = try await makeToken(w.alice, tenant: w.tenantA, scopes: ["dms.read"])
        for _ in 0..<MCP.tokenBudget { let r = try await rpc(t.token, "ping"); XCTAssertEqual(r.status, .ok) }
        let over = try await rpc(t.token, "ping")
        XCTAssertEqual(over.status, .tooManyRequests)
        XCTAssertNotNil(over.headers.first(name: .retryAfter))
        let fine = try await rpc(other.token, "ping")
        XCTAssertEqual(fine.status, .ok)
        // ein Steuerberater sieht `dms_suggest` gar nicht erst (Recht fehlt), die Lesewerkzeuge schon
        let advisor = try await addUser("tax_advisor", handle: "berta", tenant: w.tenantA, by: w.alice)
        let advisorToken = try await makeToken(advisor, tenant: w.tenantA, scopes: ["dms.read", "dms.suggest"]).token
        try await XCTAssertEqualAsync(try await names(advisorToken), ["dms_get_document", "dms_get_document_text", "dms_list_documents", "dms_list_folders", "dms_list_inbox", "dms_list_kinds", "dms_search"])
    }

    func testAKMCP3_everyCallIsLoggedWithoutContent() async throws {
        let w = try await world()
        let d = try await doc(w, "l", title: "Protokoll", text: "streng vertraulicher Text")
        let t = try await makeToken(w.alice, tenant: w.tenantA, scopes: ["dms.read"])
        _ = try await tool(t.token, "dms_search", ["query": "streng"])
        _ = try await tool(t.token, "dms_get_document", ["document_id": d.id])
        _ = try await tool(t.token, "dms_get_document", ["document_id": UUID().uuidString])
        _ = try await tool(t.token, "dms_nope")
        let rows = try await auditRows()
        XCTAssertEqual(rows.map(\.tool), ["dms_search", "dms_get_document", "dms_get_document", "dms_nope"])
        XCTAssertEqual(rows.map(\.ok), [true, true, false, false])
        XCTAssertEqual(rows.map(\.code), [nil, nil, "not_found", "unknown_tool"])
        let tokenIDs = try await db.raw("SELECT DISTINCT token_id::text AS v, tenant_id::text AS t FROM mcp_audit").all()
        XCTAssertEqual(tokenIDs.count, 1)
        XCTAssertEqual(try tokenIDs[0].decode(column: "v", as: String.self).lowercased(), t.id.lowercased())
        XCTAssertEqual(try tokenIDs[0].decode(column: "t", as: String.self).lowercased(), w.tenantA.lowercased())
        // weder Suchbegriff noch Dokument-ID noch Text landen im Protokoll
        let dump = try await scalar("SELECT string_agg(x::text, ' ') AS v FROM mcp_audit x", as: String.self)
        XCTAssertFalse(dump.contains("streng"))
        XCTAssertFalse(dump.contains(d.id))
    }

    // MARK: Audit log retention and visible write errors (card 853517F7)

    func testAuditEntriesOlderThanRetentionAreRemoved() async throws {
        let w = try await world()
        let t = try await makeToken(w.alice, tenant: w.tenantA, scopes: ["dms.read"]).token
        for (tool, age) in [("expired", 91), ("kept", 89)] {
            try await db.raw("INSERT INTO mcp_audit (method, tool, ok, occurred_at) VALUES ('tools/call', \(bind: tool), true, now() - make_interval(days => \(bind: age)::int))").run()
        }
        let r = try await rpc(t, "ping")
        XCTAssertEqual(r.status, .ok)
        let tools = try await auditRows().compactMap(\.tool)
        XCTAssertEqual(tools, ["kept"])
    }

    func testAuditWriteFailureIsLoggedAndTheCallStillSucceeds() async throws {
        let w = try await world()
        let t = try await makeToken(w.alice, tenant: w.tenantA, scopes: ["dms.read"]).token
        let lines = CapturedLog()
        app1.logger = Logger(label: "test.mcp") { _ in CapturingLogHandler(lines: lines) }
        try await db.raw("ALTER TABLE mcp_audit ADD CONSTRAINT mcp_audit_test_reject CHECK (false) NOT VALID").run()
        let r = try await rpc(t, "ping")
        try await db.raw("ALTER TABLE mcp_audit DROP CONSTRAINT mcp_audit_test_reject").run()
        XCTAssertEqual(r.status, .ok)
        let warnings = lines.all.filter { $0.contains("mcp_audit") }
        XCTAssertEqual(warnings.count, 1, "\(lines.all)")
        // 23514 = check_violation: enough to find the cause, without the bound values or the token
        XCTAssertTrue(warnings.first?.hasPrefix("warning ") == true && warnings.first?.contains("23514") == true, "\(warnings)")
        XCTAssertFalse(warnings.contains { $0.contains(t) || $0.contains(w.tenantA.lowercased()) })
    }
}

private final class CapturedLog: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []
    func append(_ line: String) { lock.withLock { lines.append(line) } }
    var all: [String] { lock.withLock { lines } }
}

private struct CapturingLogHandler: LogHandler {
    let lines: CapturedLog
    var metadata: Logger.Metadata = [:]
    var logLevel: Logger.Level = .info
    subscript(metadataKey key: String) -> Logger.Metadata.Value? {
        get { metadata[key] }
        set { metadata[key] = newValue }
    }
    func log(level: Logger.Level, message: Logger.Message, metadata: Logger.Metadata?, source: String, file: String, function: String, line: UInt) {
        lines.append("\(level) \(message) \(self.metadata.merging(metadata ?? [:]) { _, new in new })")
    }
}

private extension String {
    var sqlLiteral: String { "'" + replacingOccurrences(of: "'", with: "''") + "'" }
}

func XCTAssertEqualAsync<T: Equatable>(_ a: @autoclosure () async throws -> T, _ b: @autoclosure () -> T, file: StaticString = #filePath, line: UInt = #line) async throws {
    let value = try await a()
    XCTAssertEqual(value, b(), file: file, line: line)
}
