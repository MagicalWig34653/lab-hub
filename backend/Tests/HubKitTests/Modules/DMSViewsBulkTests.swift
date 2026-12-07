import XCTVapor
import Fluent
import SQLKit
@testable import HubCore
@testable import HubKit
@testable import HubModuleDMS

/// WP-PA5: gespeicherte Ansichten und Massenbearbeitung. Nur synthetische Daten.
final class DMSViewsBulkTests: DMSTestBase, @unchecked Sendable {

    // MARK: AK-PA5-1 Ansichten

    /// AK-PA5-1: Ansicht speichern, in der Liste aufrufen (zweite Instanz), löschen; nur eigene Ansichten, fremder Mandant 404, ungültige Filter 422.
    func testAKPA5_1_SavedViewsPerUserAndTenant() async throws {
        let w = try await world()
        let a = base(w.tenantA)
        let filter: [String: Any] = ["q": "Strom", "tags": "\(UUID().uuidString),\(UUID().uuidString)", "sort": "amount", "order": "desc", "open": "1"]
        let created = try await call(app1, .POST, a + "/views", json: ["name": "Offene Stromrechnungen", "filter": filter], token: w.alice.token)
        XCTAssertEqual(created.status, .created, "\(created.json)")
        let id = try XCTUnwrap(created.json["id"] as? String)
        XCTAssertEqual(created.json["name"] as? String, "Offene Stromrechnungen")
        XCTAssertEqual((created.json["filter"] as? [String: String])?["q"], "Strom")
        try await aEq(try await auditCount("dms.view.created", tenant: w.tenantA), 1)

        let second = try await call(app2, .POST, a + "/views", json: ["name": "Alle Verträge", "filter": ["kind": "contract"]], token: w.alice.token)
        XCTAssertEqual(second.status, .created, "\(second.json)")
        let list = try await call(app2, .GET, a + "/views", token: w.alice.token)
        XCTAssertEqual(list.status, .ok)
        XCTAssertEqual(items(list).compactMap { $0["name"] as? String }, ["Alle Verträge", "Offene Stromrechnungen"], "nach Name sortiert")
        XCTAssertEqual((items(list).last?["filter"] as? [String: String])?["sort"], "amount")

        // gleicher Name (ohne Rücksicht auf Groß-/Kleinschreibung) beim selben Nutzer: 409
        let dup = try await call(app1, .POST, a + "/views", json: ["name": "alle verträge", "filter": [:] as [String: Any]], token: w.alice.token)
        XCTAssertEqual(dup.status, .conflict)
        XCTAssertEqual(dup.json["code"] as? String, "view_name_taken")

        // ungültige Eingaben
        for (body, field) in [(["name": "", "filter": [:] as [String: Any]], "name"), (["name": String(repeating: "n", count: 101), "filter": [:] as [String: Any]], "name"),
                              (["name": "X", "filter": ["unbekannt": "1"]], "filter.unbekannt"), (["name": "X", "filter": ["q": 5]], "filter.q"),
                              (["name": "X", "filter": ["q": String(repeating: "x", count: 501)]], "filter.q"), (["name": "X"], "filter")] as [([String: Any], String)] {
            let r = try await call(app1, .POST, a + "/views", json: body, token: w.alice.token)
            XCTAssertEqual(r.status, .unprocessableEntity, field)
            XCTAssertTrue((r.json["errors"] as? [[String: Any]] ?? []).contains { $0["field"] as? String == field }, "\(field): \(r.json)")
        }

        // ein anderer Nutzer desselben Mandanten sieht die Ansichten nicht und kann sie nicht löschen; derselbe Name ist für ihn frei
        let member = try await addUser("member", handle: "mia", tenant: w.tenantA, by: w.alice)
        try await aEq(items(try await call(app1, .GET, a + "/views", token: member.token)).count, 0)
        let v1 = try await call(app1, .DELETE, a + "/views/\(id)", token: member.token).status
        XCTAssertEqual(v1, .notFound)
        let v2 = try await call(app1, .POST, a + "/views", json: ["name": "Alle Verträge", "filter": [:] as [String: Any]], token: member.token).status
        XCTAssertEqual(v2, .created)

        // fremder Mandant: die Ansicht gibt es dort nicht
        let tenantB = (try await call(app1, .POST, "api/v1/tenants", json: ["name": "Fremd"], token: w.alice.token)).json["id"] as! String
        try await setModule(tenantB, true, by: w.alice)
        try await aEq(items(try await call(app1, .GET, base(tenantB) + "/views", token: w.alice.token)).count, 0)
        let v3 = try await call(app1, .DELETE, base(tenantB) + "/views/\(id)", token: w.alice.token).status
        XCTAssertEqual(v3, .notFound)

        // ohne DMS-Leserecht: 403
        let viewer = try await addUser("customer_viewer", handle: "vera", tenant: w.tenantA, by: w.alice)
        let v4 = try await call(app1, .GET, a + "/views", token: viewer.token).status
        XCTAssertEqual(v4, .forbidden)

        // löschen (zweite Instanz), danach weg
        let del = try await call(app2, .DELETE, a + "/views/\(id)", token: w.alice.token)
        XCTAssertEqual(del.status, .noContent)
        let afterDelete = try await call(app1, .GET, a + "/views", token: w.alice.token)
        XCTAssertEqual(items(afterDelete).compactMap { $0["name"] as? String }, ["Alle Verträge"])
        let v5 = try await call(app1, .DELETE, a + "/views/\(id)", token: w.alice.token).status
        XCTAssertEqual(v5, .notFound)
        try await aEq(try await auditCount("dms.view.deleted", tenant: w.tenantA), 1)
    }

    // MARK: AK-PA5-2 Massenbearbeitung

    private func doc(_ w: World, _ seed: String) async throws -> (id: String, rev: Int) {
        let d = try await newDoc(w.alice, w.tenantA, seed: seed)
        return (try XCTUnwrap(d["id"] as? String), try XCTUnwrap(d["rev"] as? Int))
    }
    private func get(_ w: World, _ id: String) async throws -> [String: Any] {
        try await call(app1, .GET, base(w.tenantA) + "/documents/\(id)", token: w.alice.token).json
    }
    private func results(_ r: Resp) -> [String: [String: Any]] {
        Dictionary(uniqueKeysWithValues: (r.json["results"] as? [[String: Any]] ?? []).map { (($0["id"] as? String ?? "").lowercased(), $0) })
    }

    /// AK-PA5-2: Typ, Korrespondent und Tags (hinzufügen/entfernen) für mehrere Dokumente; `rev`-Konflikt nur am betroffenen Dokument; je Dokument Audit.
    func testAKPA5_2_BulkEditTypeCorrespondentTags() async throws {
        let w = try await world()
        let a = base(w.tenantA), t = w.alice.token
        let type = (try await call(app1, .POST, a + "/types", json: ["name": "Rechnung"], token: t)).json["id"] as! String
        let keep = (try await call(app1, .POST, a + "/tags", json: ["name": "Strom"], token: t)).json["id"] as! String
        let add = (try await call(app1, .POST, a + "/tags", json: ["name": "Steuer 2026"], token: t)).json["id"] as! String
        let remove = (try await call(app1, .POST, a + "/tags", json: ["name": "Ungeprüft"], token: t)).json["id"] as! String
        let contact = (try await call(app1, .POST, "api/v1/tenants/\(w.tenantA)/contacts", json: ["kind": "organization", "display_name": "Stadtwerke Beispielstadt"], token: t)).json["id"] as! String

        var d1 = try await doc(w, "bulk-1"), d2 = try await doc(w, "bulk-2")
        let d3 = try await doc(w, "bulk-3")
        for d in [d1, d2] {
            let r = try await call(app1, .PATCH, a + "/documents/\(d.id)", json: ["tag_ids": [keep, remove]], token: t)
            XCTAssertEqual(r.status, .ok, "\(r.json)")
        }
        d1.rev = try await get(w, d1.id)["rev"] as! Int
        d2.rev = try await get(w, d2.id)["rev"] as! Int
        let auditBefore = try await auditCount("dms.document.updated", tenant: w.tenantA)
        // Suchtreffer tragen den rev (die Übersicht schickt ihn bei der Massenbearbeitung mit)
        let hits = items(try await call(app1, .GET, a + "/search?q=", token: t))
        XCTAssertEqual(hits.first { ($0["id"] as? String)?.lowercased() == d1.id.lowercased() }?["rev"] as? Int, d1.rev)

        // d3 wurde inzwischen geändert (veralteter rev): nur d3 meldet den Konflikt
        let bulk = try await call(app2, .POST, a + "/documents/bulk", json: [
            "documents": [["id": d1.id, "rev": d1.rev], ["id": d2.id, "rev": d2.rev], ["id": d3.id, "rev": d3.rev - 1], ["id": UUID().uuidString, "rev": 1]],
            "document_type_id": type, "correspondent_id": contact, "add_tag_ids": [add], "remove_tag_ids": [remove]], token: t)
        XCTAssertEqual(bulk.status, .ok, "\(bulk.json)")
        let res = results(bulk)
        XCTAssertEqual(res[d1.id.lowercased()]?["status"] as? String, "updated")
        XCTAssertEqual(res[d2.id.lowercased()]?["status"] as? String, "updated")
        XCTAssertEqual(res[d1.id.lowercased()]?["rev"] as? Int, d1.rev + 1)
        XCTAssertEqual(res[d3.id.lowercased()]?["status"] as? String, "conflict")
        XCTAssertEqual(bulk.json["updated"] as? Int, 2)
        XCTAssertEqual((bulk.json["results"] as? [[String: Any]])?.count, 4, "ein Ergebnis je Dokument, Reihenfolge der Anfrage")
        XCTAssertEqual((bulk.json["results"] as? [[String: Any]])?.filter { $0["status"] as? String == "not_found" }.count, 1)

        for d in [d1, d2] {
            let doc = try await get(w, d.id)
            XCTAssertEqual(doc["document_type_id"] as? String, type)
            XCTAssertEqual(doc["correspondent_id"] as? String, contact)
            XCTAssertEqual(Set(doc["tag_ids"] as? [String] ?? []), [keep, add], "Strom bleibt, Steuer kommt dazu, Ungeprüft geht")
        }
        try await aEq(try await auditCount("dms.document.updated", tenant: w.tenantA), auditBefore + 2)

        // ein falscher rev ist ein Konflikt, das Dokument bleibt unverändert
        let conflict = try await call(app1, .POST, a + "/documents/bulk", json: ["documents": [["id": d3.id, "rev": d3.rev + 5]], "add_tag_ids": [add]], token: t)
        XCTAssertEqual(results(conflict)[d3.id.lowercased()]?["status"] as? String, "conflict")
        XCTAssertEqual(conflict.json["updated"] as? Int, 0)
        let v6 = (try await get(w, d3.id)["tag_ids"] as? [String] ?? []).count
        XCTAssertEqual(v6, 0)

        // null entfernt Typ und Korrespondent
        let cleared = try await call(app1, .POST, a + "/documents/bulk", json: ["documents": [["id": d1.id, "rev": d1.rev + 1]], "document_type_id": NSNull(), "correspondent_id": NSNull()], token: t)
        XCTAssertEqual(results(cleared)[d1.id.lowercased()]?["status"] as? String, "updated", "\(cleared.json)")
        let after = try await get(w, d1.id)
        XCTAssertNil(after["document_type_id"] as? String)
        XCTAssertNil(after["correspondent_id"] as? String)

        // unbekannte Bezüge, leere Änderung, zu viele Dokumente: 422, nichts geändert
        let rev = after["rev"] as! Int
        for (body, field) in [(["document_type_id": UUID().uuidString], "document_type_id"), (["correspondent_id": UUID().uuidString], "correspondent_id"),
                              (["add_tag_ids": [UUID().uuidString]], "add_tag_ids"), ([:], "changes"), (["add_tag_ids": [add], "remove_tag_ids": [add]], "remove_tag_ids")] as [([String: Any], String)] {
            var json = body; json["documents"] = [["id": d1.id, "rev": rev]]
            let r = try await call(app1, .POST, a + "/documents/bulk", json: json, token: t)
            XCTAssertEqual(r.status, .unprocessableEntity, field)
            XCTAssertTrue((r.json["errors"] as? [[String: Any]] ?? []).contains { $0["field"] as? String == field }, "\(field): \(r.json)")
        }
        let many = (0...200).map { _ in ["id": UUID().uuidString, "rev": 1] as [String: Any] }
        let v7 = try await call(app1, .POST, a + "/documents/bulk", json: ["documents": many, "add_tag_ids": [add]], token: t).status
        XCTAssertEqual(v7, .unprocessableEntity)
        let v8 = try await call(app1, .POST, a + "/documents/bulk", json: ["documents": [] as [Any], "add_tag_ids": [add]], token: t).status
        XCTAssertEqual(v8, .unprocessableEntity)
        try await aEq(try await get(w, d1.id)["rev"] as! Int, rev)

        // Rechte: Steuerberater darf lesen, aber nicht ändern; fremder Mandant sieht die Dokumente nicht
        let advisor = try await addUser("tax_advisor", handle: "theo", tenant: w.tenantA, by: w.alice)
        let v9 = try await call(app1, .POST, a + "/documents/bulk", json: ["documents": [["id": d1.id, "rev": rev]], "add_tag_ids": [add]], token: advisor.token).status
        XCTAssertEqual(v9, .forbidden)
        let tenantB = (try await call(app1, .POST, "api/v1/tenants", json: ["name": "Fremd"], token: t)).json["id"] as! String
        try await setModule(tenantB, true, by: w.alice)
        let foreign = try await call(app1, .POST, base(tenantB) + "/documents/bulk", json: ["documents": [["id": d1.id, "rev": rev]], "document_type_id": NSNull()], token: t)
        XCTAssertEqual(results(foreign)[d1.id.lowercased()]?["status"] as? String, "not_found", "\(foreign.json)")
        try await aEq(try await get(w, d1.id)["rev"] as! Int, rev)
    }

    /// AK-PA5-2: mehrere Dokumente in den Papierkorb (mit Grund, `rev` je Dokument); nur mit `dms.document.trash`; bereits gelöschte melden `trashed`.
    func testAKPA5_2_BulkTrash() async throws {
        let w = try await world()
        let a = base(w.tenantA), t = w.alice.token
        let d1 = try await doc(w, "trash-1"), d2 = try await doc(w, "trash-2"), d3 = try await doc(w, "trash-3")

        let member = try await addUser("member", handle: "mia", tenant: w.tenantA, by: w.alice)
        let v10 = try await call(app1, .POST, a + "/documents/bulk-trash", json: ["documents": [["id": d1.id, "rev": d1.rev]], "reason": "doppelt"], token: member.token).status
        XCTAssertEqual(v10, .forbidden)
        let noReason = try await call(app1, .POST, a + "/documents/bulk-trash", json: ["documents": [["id": d1.id, "rev": d1.rev]]], token: t)
        XCTAssertEqual(noReason.status, .unprocessableEntity)

        let r = try await call(app2, .POST, a + "/documents/bulk-trash", json: ["documents": [["id": d1.id, "rev": d1.rev], ["id": d2.id, "rev": d2.rev], ["id": d3.id, "rev": d3.rev + 1]],
                                                                                "reason": "Testablage aufgeräumt"], token: t)
        XCTAssertEqual(r.status, .ok, "\(r.json)")
        XCTAssertEqual(r.json["updated"] as? Int, 2)
        XCTAssertEqual(results(r)[d3.id.lowercased()]?["status"] as? String, "conflict")
        let v11 = try await get(w, d1.id)["trashed_at"] as? String
        XCTAssertNotNil(v11)
        let v12 = try await get(w, d3.id)["trashed_at"] as? String
        XCTAssertNil(v12)
        try await aEq(try await auditCount("dms.document.trashed", tenant: w.tenantA), 2)

        let again = try await call(app1, .POST, a + "/documents/bulk-trash", json: ["documents": [["id": d1.id, "rev": d1.rev + 1]], "reason": "nochmal"], token: t)
        XCTAssertEqual(results(again)[d1.id.lowercased()]?["status"] as? String, "trashed")
        // Bearbeiten eines gelöschten Dokuments: `trashed`
        let edit = try await call(app1, .POST, a + "/documents/bulk", json: ["documents": [["id": d2.id, "rev": d2.rev + 1]], "add_tag_ids": [] as [String], "document_type_id": NSNull()], token: t)
        XCTAssertEqual(results(edit)[d2.id.lowercased()]?["status"] as? String, "trashed", "\(edit.json)")
    }
}
