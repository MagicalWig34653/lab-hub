import XCTVapor
import Fluent
import SQLKit
@testable import HubCore
@testable import HubKit
@testable import HubModuleDMS

/// Card 02AB965A: folders, automatic folders and filing the existing documents. Invented data only.
/// AK-FO-1 folders  AK-FO-2 filing  AK-FO-3 automatic folders  AK-FO-4 rules and suggestions  AK-FO-5 mapping of existing documents
/// AK-FO-6 tenants and permissions  AK-FO-7 export  AK-FO-8 migration  AK-FO-9 two instances at once
final class DMSFoldersTests: DMSRulesTestBase, @unchecked Sendable {

    // MARK: Helpers

    private func folder(_ w: World, _ name: String, in parent: String? = nil) async throws -> String {
        var body: [String: Any] = ["name": name]
        if let parent { body["parent_id"] = parent }
        let r = try await call(app1, .POST, api(w) + "/folders", json: body, token: w.alice.token)
        XCTAssertEqual(r.status, .created, "\(r.json)")
        return r.json["id"] as? String ?? UUID().uuidString
    }
    private func tree(_ w: World) async throws -> (inbox: Int?, byID: [String: [String: Any]], names: [String]) {
        let r = try await call(app2, .GET, api(w) + "/folders", token: w.alice.token)
        XCTAssertEqual(r.status, .ok, "\(r.json)")
        return (r.json["inbox"] as? Int, Dictionary(items(r).map { ($0["id"] as? String ?? "", $0) }) { a, _ in a }, items(r).compactMap { $0["name"] as? String })
    }
    private func document(_ w: World, _ seed: String, tags: [String] = [], type: String? = nil, folder: String? = nil) async throws -> String {
        var query = "title=\(seed)"
        if let type { query += "&document_type_id=\(type)" }
        if let folder { query += "&folder_id=\(folder)" }
        let id = try await newDoc(w.alice, w.tenantA, seed: seed, query: query)["id"] as? String ?? ""
        if !tags.isEmpty {
            let r = try await call(app1, .PATCH, api(w) + "/documents/\(id)", json: ["tag_ids": tags], token: w.alice.token)
            XCTAssertEqual(r.status, .ok, "\(r.json)")
        }
        return id
    }
    private func folderOf(_ w: World, _ id: String) async throws -> String? { try await docJSON(w, id)["folder_id"] as? String }
    private func titles(_ r: Resp) -> [String] { items(r).compactMap { $0["title"] as? String }.sorted() }
    private func field(_ r: Resp) -> String? { (r.json["errors"] as? [[String: Any]])?.first.map { "\($0["field"] ?? ""):\($0["code"] ?? "")" } }
    private func code(_ r: Resp) -> String? { r.json["code"] as? String }
    private func mapping(_ kind: String, _ source: String, _ folder: String) -> [String: Any] { ["source_kind": kind, "source_id": source, "folder_id": folder] }

    // MARK: AK-FO-1 folders

    func testAKFO1_createRenameMoveAndDeleteFolders() async throws {
        let w = try await world(), t = w.alice.token
        let doctor = try await folder(w, " Arzt "), work = try await folder(w, "Arbeit")
        let dentist = try await folder(w, "Zahnarzt", in: doctor)
        var now = try await tree(w)
        XCTAssertEqual(now.names, ["Arbeit", "Arzt", "Zahnarzt"], "sorted by name, children after their parent")
        XCTAssertEqual(now.byID[dentist]?["parent_id"] as? String, doctor)
        XCTAssertEqual(now.inbox, 0)

        // the same name is free elsewhere, taken next to it (regardless of case)
        _ = try await folder(w, "Arzt", in: work)
        let taken = try await call(app1, .POST, api(w) + "/folders", json: ["name": "ARZT"], token: t)
        XCTAssertEqual(taken.status, .conflict); XCTAssertEqual(code(taken), "folder_name_taken")
        for (body, want) in [(["name": " "], "name:required"), (["name": String(repeating: "x", count: 101)], "name:too_long"), (["name": "a\u{7}b"], "name:invalid"),
                             (["name": "A", "colour": "red"], "colour:unknown_field"), (["name": "A", "parent_id": UUID().uuidString], "parent_id:unknown")] as [([String: Any], String)] {
            let r = try await call(app1, .POST, api(w) + "/folders", json: body, token: t)
            XCTAssertEqual(r.status, .unprocessableEntity, want); XCTAssertEqual(field(r), want)
        }

        // rename and move; never below itself
        var r = try await call(app2, .PATCH, api(w) + "/folders/\(dentist)", json: ["name": "Zahnärztin", "parent_id": NSNull()], token: t)
        XCTAssertEqual(r.status, .ok, "\(r.json)"); XCTAssertNil(r.json["parent_id"] as? String)
        r = try await call(app1, .PATCH, api(w) + "/folders/\(dentist)", json: ["parent_id": doctor], token: t)
        XCTAssertEqual(r.json["parent_id"] as? String, doctor)
        r = try await call(app1, .PATCH, api(w) + "/folders/\(doctor)", json: ["parent_id": dentist], token: t)
        XCTAssertEqual(r.status, .unprocessableEntity); XCTAssertEqual(field(r), "parent_id:cycle")
        r = try await call(app1, .PATCH, api(w) + "/folders/\(doctor)", json: ["parent_id": doctor], token: t)
        XCTAssertEqual(field(r), "parent_id:cycle")

        // at most ten levels, also when a whole branch moves
        var deep = work
        for i in 2...10 { deep = try await folder(w, "Ebene \(i)", in: deep) }
        r = try await call(app1, .POST, api(w) + "/folders", json: ["name": "Ebene 11", "parent_id": deep], token: t)
        XCTAssertEqual(field(r), "parent_id:too_deep")
        r = try await call(app1, .PATCH, api(w) + "/folders/\(work)", json: ["parent_id": doctor], token: t)
        XCTAssertEqual(field(r), "parent_id:too_deep")

        // deleting needs the number the person saw, never deletes documents and takes the subfolders along
        let a = try await document(w, "Befund", folder: doctor), b = try await document(w, "Zahn", folder: dentist), c = try await document(w, "Muell", folder: dentist)
        let trashed = try await call(app1, .POST, api(w) + "/documents/\(c)/trash", json: ["reason": "doppelt"], token: t)
        XCTAssertEqual(trashed.status, .ok)
        now = try await tree(w)
        XCTAssertEqual(now.byID[doctor]?["documents"] as? Int, 1); XCTAssertEqual(now.byID[doctor]?["documents_total"] as? Int, 2)
        r = try await call(app1, .DELETE, api(w) + "/folders/\(doctor)", token: t)
        XCTAssertEqual(field(r), "expected_documents:required")
        r = try await call(app1, .DELETE, api(w) + "/folders/\(doctor)?expected_documents=1", token: t)
        XCTAssertEqual(r.status, .conflict); XCTAssertEqual(code(r), "folder_count_changed")
        r = try await call(app2, .DELETE, api(w) + "/folders/\(doctor)?expected_documents=2", token: t)
        XCTAssertEqual(r.status, .ok, "\(r.json)"); XCTAssertEqual(r.json["documents"] as? Int, 2); XCTAssertEqual(r.json["folders"] as? Int, 2)
        for id in [a, b, c] { try await aNil(try await folderOf(w, id)) }
        now = try await tree(w)
        XCTAssertEqual(now.inbox, 2); XCTAssertNil(now.byID[dentist])
        try await aEq(try await count("dms_documents"), 3)
        for action in ["created", "updated", "deleted"] { try await aGE(try await auditCount("dms.folder.\(action)", tenant: w.tenantA), 1, action) }
    }

    // MARK: AK-FO-2 filing

    func testAKFO2_fileSingleSelectionAndUpload() async throws {
        let w = try await world(), t = w.alice.token
        let bills = try await folder(w, "Rechnungen"), power = try await folder(w, "Strom", in: bills)
        let a = try await document(w, "Eins"), b = try await document(w, "Zwei"), c = try await document(w, "Drei", folder: power)
        try await aEq(try await folderOf(w, c), power)
        var r = try await call(app1, .PATCH, api(w) + "/documents/\(a)", json: ["folder_id": bills], token: t)
        XCTAssertEqual(r.status, .ok, "\(r.json)"); XCTAssertEqual(r.json["folder_id"] as? String, bills); XCTAssertEqual(r.json["rev"] as? Int, 2)
        r = try await call(app1, .PATCH, api(w) + "/documents/\(a)", json: ["folder_id": UUID().uuidString], token: t)
        XCTAssertEqual(field(r), "folder_id:unknown")
        r = try await call(app1, .PATCH, api(w) + "/documents/\(a)", json: ["title": "Eins neu"], token: t)
        XCTAssertEqual(r.json["folder_id"] as? String, bills, "another change keeps the folder")

        r = try await call(app2, .POST, api(w) + "/documents/bulk", json: ["documents": [["id": a, "rev": 3], ["id": b, "rev": 1]], "folder_id": power], token: t)
        XCTAssertEqual(r.json["updated"] as? Int, 2, "\(r.json)")
        r = try await call(app2, .POST, api(w) + "/documents/bulk", json: ["documents": [["id": b, "rev": 2]], "folder_id": NSNull()], token: t)
        XCTAssertEqual(r.json["updated"] as? Int, 1, "\(r.json)"); try await aNil(try await folderOf(w, b))
        r = try await call(app2, .POST, api(w) + "/documents/bulk", json: ["documents": [["id": b, "rev": 3]], "folder_id": UUID().uuidString], token: t)
        XCTAssertEqual(field(r), "folder_id:unknown")

        // list and search take the same filter
        for route in ["/documents", "/search"] {
            try await aEq(self.titles(try await call(app1, .GET, api(w) + route + "?folder_id=\(power)", token: t)), ["Drei", "Eins neu"], route)
            try await aEq(self.titles(try await call(app1, .GET, api(w) + route + "?folder_id=\(bills)", token: t)), [], route)
            try await aEq(self.titles(try await call(app1, .GET, api(w) + route + "?folder_id=\(bills)&subfolders=true", token: t)), ["Drei", "Eins neu"], route)
            try await aEq(self.titles(try await call(app1, .GET, api(w) + route + "?folder_id=inbox", token: t)), ["Zwei"], route)
            r = try await call(app1, .GET, api(w) + route + "?folder_id=x", token: t)
            XCTAssertEqual(field(r), "folder_id:invalid", route)
        }
        let hit = items(try await call(app1, .GET, api(w) + "/search?q=Drei", token: t)).first
        XCTAssertEqual(hit?["folder_id"] as? String, power)
        let bad = try await upload(w.alice, w.tenantA, pdf("Vier"), query: "folder_id=\(UUID().uuidString)")
        XCTAssertEqual(bad.status, .unprocessableEntity)

        // the app's change feed names the folder and follows its name
        let feed = items(try await call(app1, .GET, api(w) + "/sync/changes?kinds=folder", token: t))
        XCTAssertEqual(Set(feed.compactMap { ($0["data"] as? [String: Any])?["name"] as? String }), ["Rechnungen", "Strom"])
        XCTAssertEqual(feed.compactMap { ($0["data"] as? [String: Any])?["parent_id"] as? String }, [bills])
    }

    // MARK: AK-FO-3 automatic folders

    func testAKFO3_savedViewsAreAutomaticFolders() async throws {
        let w = try await world(), t = w.alice.token
        let contact = try await makeContact(w, ["kind": "organization", "display_name": "Stadtwerke Beispielstadt"]), type = try await makeType(w, "Rechnung")
        let home = try await folder(w, "Haus")
        let a = try await document(w, "Strom 2025", type: type, folder: home), b = try await document(w, "Strom 2026", type: type), c = try await document(w, "Ohne Datum")
        for (id, body) in [(a, ["doc_date": "2025-03-01", "correspondent_id": contact]), (b, ["doc_date": "2026-11-02"])] {
            let r = try await call(app1, .PATCH, api(w) + "/documents/\(id)", json: body, token: t); XCTAssertEqual(r.status, .ok, "\(r.json)")
        }
        // a view saved by the present web app shows up unchanged
        let view = try await call(app1, .POST, api(w) + "/views", json: ["name": "Alles", "filter": ["sort": "date"]], token: t)
        let id = view.json["id"] as? String ?? ""
        var list = items(try await call(app2, .GET, api(w) + "/auto-folders", token: t))
        XCTAssertEqual(list.map { $0["name"] as? String }, ["Alles"]); XCTAssertEqual(list.first?["filter"] as? [String: String], ["sort": "date"])
        XCTAssertNil(list.first?["group_by"] as? String)

        func groups(_ by: String) async throws -> [String] {
            let set = try await call(app1, .PATCH, api(w) + "/auto-folders/\(id)", json: ["group_by": by], token: t)
            XCTAssertEqual(set.status, .ok, "\(set.json)")
            let r = try await call(app2, .GET, api(w) + "/auto-folders/\(id)/groups", token: t)
            XCTAssertEqual(r.json["documents"] as? Int, 3, "\(r.json)")
            return items(r).map { "\($0["key"] ?? "")|\($0["name"] as? String ?? "-")|\($0["documents"] ?? "")" }
        }
        try await aEq(try await groups("year"), ["2026|2026|1", "2025|2025|1", "none|-|1"])
        try await aEq(try await groups("month"), ["2026-11|2026-11|1", "2025-03|2025-03|1", "none|-|1"])
        try await aEq(try await groups("correspondent"), ["\(contact)|Stadtwerke Beispielstadt|1", "none|-|2"])
        try await aEq(try await groups("type"), ["\(type)|Rechnung|2", "none|-|1"])
        try await aEq(self.titles(try await call(app1, .GET, api(w) + "/auto-folders/\(id)/documents?group=\(type)", token: t)), ["Strom 2025", "Strom 2026"])
        try await aEq(self.titles(try await call(app1, .GET, api(w) + "/auto-folders/\(id)/documents?group=none", token: t)), ["Ohne Datum"])
        try await aEq(self.titles(try await call(app1, .GET, api(w) + "/auto-folders/\(id)/documents", token: t)), ["Ohne Datum", "Strom 2025", "Strom 2026"])
        var r = try await call(app1, .GET, api(w) + "/auto-folders/\(id)/documents?group=quatsch", token: t)
        XCTAssertEqual(field(r), "group:invalid")
        try await aEq(try await folderOf(w, a), home, "the document stays in its folder")

        // it fills itself, and a folder can be part of the filter
        let inHouse = try await call(app1, .POST, api(w) + "/auto-folders", json: ["name": "Haus 2025", "filter": ["folder": home, "from": "2025-01-01", "to": "2025-12-31"], "group_by": "year"], token: t)
        XCTAssertEqual(inHouse.status, .created, "\(inHouse.json)")
        let second = inHouse.json["id"] as? String ?? ""
        try await aEq(self.titles(try await call(app1, .GET, api(w) + "/auto-folders/\(second)/documents", token: t)), ["Strom 2025"])
        _ = try await call(app1, .PATCH, api(w) + "/documents/\(c)", json: ["folder_id": home, "doc_date": "2025-05-05"], token: t)
        try await aEq(self.titles(try await call(app1, .GET, api(w) + "/auto-folders/\(second)/documents?group=2025", token: t)), ["Ohne Datum", "Strom 2025"])
        // the trash is a filter of the present views
        _ = try await call(app1, .POST, api(w) + "/documents/\(b)/trash", json: ["reason": "x"], token: t)
        r = try await call(app1, .PATCH, api(w) + "/auto-folders/\(second)", json: ["name": "Papier", "filter": ["trash": "1"]], token: t)
        XCTAssertEqual(r.json["name"] as? String, "Papier"); XCTAssertEqual(r.json["group_by"] as? String, "year", "what is not sent stays")
        try await aEq(self.titles(try await call(app1, .GET, api(w) + "/auto-folders/\(second)/documents", token: t)), ["Strom 2026"])

        r = try await call(app1, .PATCH, api(w) + "/auto-folders/\(second)", json: ["name": "alles"], token: t)
        XCTAssertEqual(code(r), "view_name_taken")
        r = try await call(app1, .PATCH, api(w) + "/auto-folders/\(second)", json: ["group_by": "colour"], token: t)
        XCTAssertEqual(field(r), "group_by:invalid")
        // personal: nobody else in the company sees them
        let mia = try await addUser("member", handle: "mia", tenant: w.tenantA, by: w.alice)
        list = items(try await call(app1, .GET, api(w) + "/auto-folders", token: mia.token)); XCTAssertEqual(list.count, 0)
        for (method, path) in [(HTTPMethod.PATCH, ""), (.DELETE, ""), (.GET, "/groups"), (.GET, "/documents")] {
            r = try await call(app1, method, api(w) + "/auto-folders/\(id)" + path, json: method == .PATCH ? ["name": "x"] : nil, token: mia.token)
            XCTAssertEqual(r.status, .notFound, path)
        }
        let gone = try await call(app1, .DELETE, api(w) + "/auto-folders/\(second)", token: t); XCTAssertEqual(gone.status, .noContent)
        try await aEq(try await count("dms_documents"), 3)
    }

    // MARK: AK-FO-4 rules and suggestions

    func testAKFO4_rulesSendSendersToFolders() async throws {
        let w = try await world(), engine = ScriptedOCREngine()
        let sure = try await makeContact(w, ["kind": "organization", "display_name": "Stadtwerke Beispielstadt", "bank_accounts": [["iban": Self.iban]]])
        let named = try await makeContact(w, ["kind": "organization", "display_name": "Praxis Sonnenschein"])
        let bills = try await folder(w, "Rechnungen"), doctor = try await folder(w, "Arzt")
        try await makeRule(w, name: "Strom", conditions: [["type": "correspondent_is", "value": sure]], actions: ["folder_id": bills], mode: "auto")
        try await makeRule(w, name: "Praxis", conditions: [["type": "correspondent_is", "value": named]], actions: ["folder_id": doctor], mode: "auto")
        var r = try await call(app1, .POST, api(w) + "/rules", json: ["name": "X", "conditions": ["conditions": [["type": "source_is", "value": "mail"]]], "actions": ["folder_id": UUID().uuidString]], token: w.alice.token)
        XCTAssertEqual(field(r), "actions.folder_id:unknown")
        r = try await call(app1, .POST, api(w) + "/rules", json: ["name": "X", "conditions": ["conditions": [["type": "correspondent_is", "value": UUID().uuidString]]], "actions": ["folder_id": bills]], token: w.alice.token)
        XCTAssertEqual(r.status, .unprocessableEntity); XCTAssertEqual(field(r), "conditions.conditions[0].value:unknown")

        let certain = try await uploadText(w, engine, seed: "fo4-a", text: "Abschlag, IBAN \(Self.iban), Stadtwerke Beispielstadt")
        let likely = try await uploadText(w, engine, seed: "fo4-b", text: "Befund der Praxis Sonnenschein vom Montag")
        let filed = try await uploadText(w, engine, seed: "fo4-c", text: "Abschlag, IBAN \(Self.iban)", query: "folder_id=\(doctor)")
        try await drain(engine)
        try await aEq(try await folderOf(w, certain), bills, "the bank account names the sender for sure: filed at once")
        try await aNil(try await folderOf(w, likely), "only the name matches: proposed, not filed")
        try await aEq(try await folderOf(w, filed), doctor, "a folder somebody chose is never overwritten")

        let proposal = try await suggestions(w, doc: likely, state: "open").first { $0["kind"] as? String == "folder" }
        XCTAssertEqual((proposal?["value"] as? [String: String])?["folder_id"], doctor.lowercased())
        XCTAssertTrue((proposal?["reason"] as? String ?? "").contains("Praxis Sonnenschein"), "\(proposal ?? [:])")
        let accepted = try await call(app2, .POST, api(w) + "/suggestions/\(proposal?["id"] ?? "")/accept", token: w.alice.token)
        XCTAssertEqual(accepted.status, .ok, "\(accepted.json)")
        try await aEq(try await folderOf(w, likely), doctor)
        // a rule pointing to a deleted folder proposes nothing
        _ = try await call(app1, .DELETE, api(w) + "/folders/\(bills)?expected_documents=1", token: w.alice.token)
        let late = try await uploadText(w, engine, seed: "fo4-d", text: "Nachtrag, IBAN \(Self.iban)")
        try await drain(engine)
        try await aNil(try await folderOf(w, late))
        let open = try await suggestions(w, doc: late, state: "open"); XCTAssertFalse(open.contains { $0["kind"] as? String == "folder" })
    }

    // MARK: AK-FO-5 filing what is already there

    /// The way of the card: propose a tree, confirm it, see the numbers, file, remove the tags, take everything back.
    func testAKFO5_proposalPreviewApplyRemoveTagsAndUndo() async throws {
        let w = try await world(), t = w.alice.token
        let doctor = try await makeTag(w, "Arzt"), dentist = try await makeTag(w, "Zahnarzt"), new = try await makeTag(w, "Neu"), bill = try await makeType(w, "Rechnung")
        let d1 = try await document(w, "Blutbild", tags: [doctor]), d2 = try await document(w, "Krone", tags: [doctor, dentist, new], type: bill)
        let d3 = try await document(w, "Prophylaxe", tags: [doctor, dentist]), d4 = try await document(w, "Strom", tags: [new], type: bill), d5 = try await document(w, "Zettel", tags: [new])
        let own = try await folder(w, "Privat"), d6 = try await document(w, "Tagebuch", tags: [doctor], folder: own)

        // 1. the proposal creates nothing
        let proposal = try await call(app1, .GET, api(w) + "/folder-mapping/proposal", token: t)
        XCTAssertEqual(proposal.status, .ok, "\(proposal.json)")
        let folders = proposal.json["folders"] as? [[String: Any]] ?? [], rows = proposal.json["items"] as? [[String: Any]] ?? []
        XCTAssertEqual(Set(folders.compactMap { $0["name"] as? String }), ["Arzt", "Zahnarzt", "Rechnung"], "the marker Neu is no folder")
        let key = { (name: String) in folders.first { $0["name"] as? String == name }?["key"] as? String }
        XCTAssertEqual(folders.first { $0["name"] as? String == "Zahnarzt" }?["parent_key"] as? String, key("Arzt"), "every dentist document is also a doctor document")
        XCTAssertEqual(rows.compactMap { $0["source_name"] as? String }, ["Zahnarzt", "Arzt", "Rechnung"], "the special one first")
        try await aEq(try await count("dms_folders"), 1)

        // 2. preview of the draft: numbers per folder, nothing changes
        let draft: [String: Any] = ["folders": folders, "items": rows.map { $0.filter { $0.key != "source_name" } }]
        let before = try await scalar("SELECT string_agg(id::text || rev::text, ',' ORDER BY id) AS v FROM dms_documents", as: String.self)
        let preview = try await call(app1, .POST, api(w) + "/folder-mapping/preview", json: draft, token: t)
        XCTAssertEqual(preview.status, .ok, "\(preview.json)")
        func numbers(_ r: Resp) -> [Int?] { ["documents", "without_folder", "several_matches"].map { r.json[$0] as? Int } }
        XCTAssertEqual(numbers(preview), [4, 1, 2], "\(preview.json)")
        let perFolder = (preview.json["folders"] as? [[String: Any]] ?? []).reduce(into: [String: Int]()) { $0[$1["folder_key"] as? String ?? ""] = $1["documents"] as? Int }
        XCTAssertEqual(perFolder, [key("Zahnarzt") ?? "a": 2, key("Arzt") ?? "b": 1, key("Rechnung") ?? "c": 1])
        XCTAssertEqual((preview.json["items"] as? [[String: Any]])?.map { [$0["matches"] as? Int, $0["documents"] as? Int] }, [[2, 2], [3, 1], [2, 1]])

        // 3. confirm: folders and mapping appear together
        let saved = try await call(app2, .PUT, api(w) + "/folder-mapping", json: draft, token: t)
        XCTAssertEqual(saved.status, .ok, "\(saved.json)")
        XCTAssertEqual(items(saved).compactMap { $0["folder_name"] as? String }, ["Zahnarzt", "Arzt", "Rechnung"])
        let ids = Dictionary(items(saved).map { ($0["folder_name"] as? String ?? "", $0["folder_id"] as? String ?? "") }) { a, _ in a }
        try await aEq(try await scalar("SELECT string_agg(id::text || rev::text, ',' ORDER BY id) AS v FROM dms_documents", as: String.self), before, "no document changed so far")

        // 4. apply with the number the person saw
        var r = try await call(app1, .POST, api(w) + "/folder-mapping/runs", json: ["expected_documents": 3], token: t)
        XCTAssertEqual(r.status, .conflict); XCTAssertEqual(code(r), "folder_count_changed")
        r = try await call(app1, .POST, api(w) + "/folder-mapping/runs", json: ["expected_documents": 4], token: t)
        XCTAssertEqual(r.status, .created, "\(r.json)"); XCTAssertEqual(r.json["documents"] as? Int, 4); XCTAssertEqual(r.json["removable_tags"] as? Int, 3)
        let run = r.json["id"] as? String ?? ""
        for (id, want) in [(d1, ids["Arzt"]), (d2, ids["Zahnarzt"]), (d3, ids["Zahnarzt"]), (d4, ids["Rechnung"]), (d5, nil), (d6, own)] { try await aEq(try await folderOf(w, id), want) }
        r = try await call(app1, .POST, api(w) + "/folder-mapping/runs", json: ["expected_documents": 0], token: t)
        XCTAssertEqual(field(r), "expected_documents:nothing_to_file")

        // 5. only the tag that became the folder goes; the others say something the folder does not
        r = try await call(app2, .POST, api(w) + "/folder-mapping/runs/\(run)/remove-tags", token: t)
        XCTAssertEqual(r.status, .ok, "\(r.json)"); XCTAssertEqual(r.json["tags_removed"] as? Int, 3); XCTAssertEqual(r.json["removable_tags"] as? Int, 0)
        func tags(_ id: String) async throws -> Set<String> { Set(try await docJSON(w, id)["tag_ids"] as? [String] ?? []) }
        try await aEq(try await tags(d1), []); try await aEq(try await tags(d2), [doctor, new]); try await aEq(try await tags(d6), [doctor])

        // 6. undo: what somebody moved meanwhile stays, tags come back
        _ = try await call(app1, .PATCH, api(w) + "/documents/\(d3)", json: ["folder_id": own], token: t)
        r = try await call(app1, .POST, api(w) + "/folder-mapping/runs/\(run)/undo", token: t)
        XCTAssertEqual(r.status, .ok, "\(r.json)"); XCTAssertEqual(r.json["state"] as? String, "undone"); XCTAssertEqual(r.json["kept_documents"] as? Int, 1)
        for id in [d1, d2, d4, d5] { try await aNil(try await folderOf(w, id)) }
        try await aEq(try await folderOf(w, d3), own)
        try await aEq(try await tags(d1), [doctor]); try await aEq(try await tags(d2), [doctor, dentist, new]); try await aEq(try await tags(d3), [doctor, dentist])
        for path in ["undo", "remove-tags"] {
            r = try await call(app2, .POST, api(w) + "/folder-mapping/runs/\(run)/\(path)", token: t)
            XCTAssertEqual(r.status, .conflict, path); XCTAssertEqual(code(r), "folder_run_undone", path)
        }
        let runs = items(try await call(app1, .GET, api(w) + "/folder-mapping/runs", token: t))
        XCTAssertEqual(runs.map { $0["state"] as? String }, ["undone"])
        for action in ["dms.folder_mapping.updated", "dms.folder_run.applied", "dms.folder_run.tags_removed", "dms.folder_run.undone"] { try await aEq(try await auditCount(action, tenant: w.tenantA), 1, action) }
        try await aEq(try await count("dms_documents"), 6)
    }

    func testAKFO5_mappingKindsOrderAndValidation() async throws {
        let w = try await world(), t = w.alice.token
        let first = try await folder(w, "Eins"), second = try await folder(w, "Zwei")
        let type = try await makeType(w, "Vertrag"), tag = try await makeTag(w, "Auto"), contact = try await makeContact(w, ["kind": "organization", "display_name": "Beispiel AG"])
        let path = (try await call(app1, .POST, api(w) + "/storage-paths", json: ["name": "Ablage", "template": "{title}"], token: t)).json["id"] as? String ?? ""
        let a = try await document(w, "A", tags: [tag], type: type), b = try await document(w, "B"), c = try await document(w, "C")
        for (id, body) in [(b, ["storage_path_id": path]), (c, ["correspondent_id": contact])] { _ = try await call(app1, .PATCH, api(w) + "/documents/\(id)", json: body, token: t) }
        func put(_ rows: [[String: Any]]) async throws -> Resp { try await call(app1, .PUT, api(w) + "/folder-mapping", json: ["items": rows], token: t) }
        func preview() async throws -> [Int?] { (try await call(app1, .POST, api(w) + "/folder-mapping/preview", json: [:] as [String: Any], token: t)).json["items"].flatMap { $0 as? [[String: Any]] }?.map { $0["documents"] as? Int } ?? [] }

        // the visible order decides
        var r = try await put([mapping("document_type", type, first), mapping("tag", tag, second), mapping("storage_path", path, first), mapping("correspondent", contact, second)])
        XCTAssertEqual(r.status, .ok, "\(r.json)"); try await aEq(try await preview(), [1, 0, 1, 1])
        r = try await put([mapping("tag", tag, second), mapping("document_type", type, first), mapping("storage_path", path, first), mapping("correspondent", contact, second)])
        try await aEq(try await preview(), [1, 0, 1, 1])
        r = try await call(app2, .POST, api(w) + "/folder-mapping/runs", json: ["expected_documents": 3], token: t)
        XCTAssertEqual(r.status, .created, "\(r.json)")
        for (id, want) in [(a, second), (b, first), (c, second)] { try await aEq(try await folderOf(w, id), want) }

        for (rows, want) in [([mapping("colour", tag, first)], "items[0].source_kind:invalid"), ([mapping("tag", type, first)], "items[0].source_id:unknown"), ([mapping("tag", tag, UUID().uuidString)], "items[0].folder_id:unknown"),
                             ([mapping("tag", tag, first), mapping("tag", tag, second)], "items[1].source_id:duplicate"), ([["source_kind": "tag", "source_id": tag]], "items[0].folder_id:required"),
                             ([["source_kind": "tag", "source_id": tag, "folder_key": "x"]], "items[0].folder_key:unknown")] as [([[String: Any]], String)] {
            r = try await put(rows); XCTAssertEqual(r.status, .unprocessableEntity, want); XCTAssertEqual(field(r), want)
        }
        try await aEq(self.items(try await call(app1, .GET, api(w) + "/folder-mapping", token: t)).count, 4, "a rejected mapping changes nothing")
        // deleting a folder or a tag takes its lines along
        _ = try await call(app1, .DELETE, api(w) + "/folders/\(second)?expected_documents=2", token: t)
        try await aEq(self.items(try await call(app1, .GET, api(w) + "/folder-mapping", token: t)).count, 2)
    }

    // MARK: AK-FO-6 tenants and permissions

    func testAKFO6_otherCompaniesAndRoles() async throws {
        let w = try await world(), t = w.alice.token
        let mine = try await folder(w, "Geheim"), tag = try await makeTag(w, "Geheim"), d = try await document(w, "Meins", tags: [tag], folder: mine)
        let other = (try await call(app1, .POST, "api/v1/tenants", json: ["name": "Fremd"], token: t)).json["id"] as? String ?? ""
        try await setModule(other, true, by: w.alice)
        let b = base(other), theirs = (try await newDoc(w.alice, other, seed: "fremd"))["id"] as? String ?? ""
        try await aEq(self.items(try await call(app1, .GET, b + "/folders", token: t)).count, 0)
        for (method, path, body) in [(HTTPMethod.PATCH, "/folders/\(mine)", ["name": "x"]), (.DELETE, "/folders/\(mine)?expected_documents=1", nil)] as [(HTTPMethod, String, [String: Any]?)] {
            let r = try await call(app1, method, b + path, json: body, token: t); XCTAssertEqual(r.status, .notFound, path)
        }
        for (path, method, body) in [("/folders", HTTPMethod.POST, ["name": "x", "parent_id": mine]), ("/documents/\(theirs)", .PATCH, ["folder_id": mine]),
                                     ("/folder-mapping", .PUT, ["items": [mapping("tag", tag, mine)]]), ("/folder-mapping/preview", .POST, ["items": [mapping("tag", tag, mine)]])] as [(String, HTTPMethod, [String: Any])] {
            let r = try await call(app1, method, b + path, json: body, token: t); XCTAssertEqual(r.status, .unprocessableEntity, path)
        }
        try await aEq(self.items(try await call(app1, .GET, b + "/documents?folder_id=\(mine)&subfolders=true", token: t)).count, 0)
        // the database refuses it as well
        for statement in ["UPDATE dms_documents SET folder_id = '\(mine)' WHERE id = '\(theirs)'", "INSERT INTO dms_folders (tenant_id, parent_id, name) VALUES ('\(other)', '\(mine)', 'x')",
                          "UPDATE dms_folders SET parent_id = id WHERE id = '\(mine)'"] {
            do { try await db.raw("\(unsafeRaw: statement)").run(); XCTFail("accepted: \(statement)") } catch {}
        }
        // another company cannot touch a run
        _ = try await call(app1, .PATCH, api(w) + "/documents/\(d)", json: ["folder_id": NSNull()], token: t)
        _ = try await call(app1, .PUT, api(w) + "/folder-mapping", json: ["items": [mapping("tag", tag, mine)]], token: t)
        let run = (try await call(app1, .POST, api(w) + "/folder-mapping/runs", json: ["expected_documents": 1], token: t)).json["id"] as? String ?? ""
        for path in ["undo", "remove-tags"] { let r = try await call(app1, .POST, b + "/folder-mapping/runs/\(run)/\(path)", token: t); XCTAssertEqual(r.status, .notFound, path) }

        // roles: members file documents, only accounting changes folders; the tax adviser reads; viewers see nothing
        let member = try await addUser("member", handle: "mia", tenant: w.tenantA, by: w.alice), advisor = try await addUser("tax_advisor", handle: "theo", tenant: w.tenantA, by: w.alice)
        let accountant = try await addUser("accountant", handle: "anna", tenant: w.tenantA, by: w.alice), viewer = try await addUser("customer_viewer", handle: "vera", tenant: w.tenantA, by: w.alice)
        func status(_ s: TestSession, _ m: HTTPMethod, _ p: String, _ body: [String: Any]? = nil) async throws -> UInt { try await call(app1, m, api(w) + p, json: body, token: s.token).status.code }
        for (who, want) in [(member, 200), (advisor, 200), (viewer, 403)] as [(TestSession, UInt)] { try await aEq(try await status(who, .GET, "/folders"), want) }
        try await aEq(try await status(member, .PATCH, "/documents/\(d)", ["folder_id": mine]), 200); try await aEq(try await status(advisor, .PATCH, "/documents/\(d)", ["folder_id": mine]), 403)
        for s in [member, advisor, viewer] {
            for (m, p) in [(HTTPMethod.POST, "/folders"), (.PATCH, "/folders/\(mine)"), (.DELETE, "/folders/\(mine)?expected_documents=1"), (.GET, "/folder-mapping"), (.PUT, "/folder-mapping"), (.POST, "/folder-mapping/preview"),
                           (.GET, "/folder-mapping/proposal"), (.GET, "/folder-mapping/runs"), (.POST, "/folder-mapping/runs"), (.POST, "/folder-mapping/runs/\(run)/undo"), (.POST, "/folder-mapping/runs/\(run)/remove-tags")] {
                try await aEq(try await status(s, m, p, m == .GET || m == .DELETE ? nil : ["name": "x"]), 403, "\(m) \(p)")
            }
        }
        try await aEq(try await status(accountant, .POST, "/folders", ["name": "Steuer"]), 201)
    }

    // MARK: AK-FO-8 migration

    func testAKFO8_migrationKeepsViewsAndDocumentsAndReverts() async throws {
        let w = try await world(), t = w.alice.token
        _ = try await call(app1, .POST, api(w) + "/views", json: ["name": "Alt", "filter": ["q": "Strom"]], token: t)
        let d = try await document(w, "Bestand", folder: try await folder(w, "Weg"))
        let state = "SELECT (SELECT string_agg(name || filter::text || updated_at::text, ',') FROM dms_saved_views) || (SELECT string_agg(id::text || title || rev::text || updated_at::text, ',') FROM dms_documents) AS v"
        let before = try await scalar(state, as: String.self)
        try await CreateDMSInbox().revert(on: app1.db(.psql))   // card E6DED770: its trigger reads the folder column
        try await CreateDMSFolders().revert(on: app1.db(.psql))
        try await aEq(try await count("information_schema.tables", where: "table_name LIKE 'dms_folder%' AND table_name <> 'dms_folder_observations'"), 0)
        try await CreateDMSFolders().prepare(on: app1.db(.psql))
        try await CreateDMSInbox().prepare(on: app1.db(.psql))
        try await aEq(try await scalar(state, as: String.self), before, "views and documents are as they were")
        try await aNil(try await folderOf(w, d), "everything starts in the inbox")
        try await aEq(self.items(try await call(app1, .GET, api(w) + "/auto-folders", token: t)).count, 1)
    }

    // MARK: AK-FO-9 two instances

    func testAKFO9_concurrentMovesAndRunsStayConsistent() async throws {
        let w = try await world(), t = w.alice.token
        for round in 0..<5 {
            let a = try await folder(w, "A\(round)"), b = try await folder(w, "B\(round)")
            async let one = call(app1, .PATCH, api(w) + "/folders/\(a)", json: ["parent_id": b], token: t)
            async let two = call(app2, .PATCH, api(w) + "/folders/\(b)", json: ["parent_id": a], token: t)
            let codes = try await [one.status.code, two.status.code].sorted()
            XCTAssertEqual(codes, [200, 422], "no circle from two instances")
        }
        let target = try await folder(w, "Ziel"), tag = try await makeTag(w, "Ziel")
        for i in 0..<4 { _ = try await document(w, "Doc\(i)", tags: [tag]) }
        _ = try await call(app1, .PUT, api(w) + "/folder-mapping", json: ["items": [mapping("tag", tag, target)]], token: t)
        async let one = call(app1, .POST, api(w) + "/folder-mapping/runs", json: ["expected_documents": 4], token: t)
        async let two = call(app2, .POST, api(w) + "/folder-mapping/runs", json: ["expected_documents": 4], token: t)
        let codes = try await [one.status.code, two.status.code].sorted()
        XCTAssertEqual(codes.first, 201); XCTAssertNotEqual(codes.last, 201, "filed once")
        try await aEq(try await count("dms_folder_run_items"), 4)
        // deleting a folder while somebody files into it: no error 500, no document pointing nowhere
        let docs = try await db.raw("SELECT id::text AS id, rev FROM dms_documents").all().map { (try $0.decode(column: "id", as: String.self), try $0.decode(column: "rev", as: Int.self)) }
        let empty = try await folder(w, "Leer")
        async let file = call(app1, .PATCH, api(w) + "/documents/\(docs[0].0)", json: ["folder_id": empty], token: t)
        async let drop = call(app2, .DELETE, api(w) + "/folders/\(empty)?expected_documents=0", token: t)
        let (filed, dropped) = try await (file.status.code, drop.status.code)
        XCTAssertTrue([[200, 409], [422, 200]].contains([filed, dropped]), "\(filed) \(dropped)")
    }
}
