import XCTVapor
import Fluent
import SQLKit
import Crypto
@testable import HubCore
@testable import HubKit
@testable import HubModuleDMS
@testable import HubModuleInvoice

/// WP-AB2: Änderungs-Feed des DMS (`GET dms/sync/changes`) für den Zwischenstand der App. Nur synthetische Daten.
final class DMSChangeFeedTests: DMSTestBase, @unchecked Sendable {
    override var testModules: [any HubModule] {
        [DMSModule(objectStore: ObjectStoreConfig(kind: .db), maxUploadBytes: Self.uploadLimit, defaultRetentionYears: 0), InvoiceModule()]
    }

    struct Page { let items: [[String: Any]]; let next: String; let more: Bool }

    private func feed(_ tenant: String, _ token: String, query: String = "", via: Application? = nil) async throws -> Resp {
        try await call(via ?? app1, .GET, base(tenant) + "/sync/changes" + query, token: token)
    }
    private func page(_ w: World, kinds: String? = nil, cursor: String? = nil, limit: Int = 100, via: Application? = nil) async throws -> Page {
        var q = "?limit=\(limit)"
        if let kinds { q += "&kinds=\(kinds)" }
        if let cursor { q += "&cursor=\(cursor)" }
        let r = try await feed(w.tenantA, w.alice.token, query: q, via: via)
        XCTAssertEqual(r.status, .ok, "\(r.json)")
        return Page(items: items(r), next: r.json["next_cursor"] as? String ?? "", more: r.json["has_more"] as? Bool ?? false)
    }
    private func ids(_ p: Page) -> [String] { p.items.compactMap { $0["id"] as? String } }
    private func data(_ p: Page, _ id: String) -> [String: Any] { p.items.first { $0["id"] as? String == id }?["data"] as? [String: Any] ?? [:] }
    private func make(_ w: World, _ segment: String, _ body: [String: Any]) async throws -> String {
        let r = try await call(app1, .POST, base(w.tenantA) + "/" + segment, json: body, token: w.alice.token)
        XCTAssertEqual(r.status, .created, "\(r.json)")
        return try XCTUnwrap(r.json["id"] as? String).uppercased()
    }
    private func doc(_ w: World, _ seed: String) async throws -> String {
        let json = try await newDoc(w.alice, w.tenantA, seed: seed)
        return try XCTUnwrap(json["id"] as? String)
    }
    private func ok(_ method: HTTPMethod, _ path: String, json: Any? = nil, _ w: World, via: Application? = nil) async throws {
        let r = try await call(via ?? app1, method, path, json: json, token: w.alice.token)
        XCTAssertTrue((200..<300).contains(Int(r.status.code)), "\(method) \(path) \(r.status) \(r.json)")
    }

    // MARK: AK-AB2-1

    /// AK-AB2-1: Anlegen, Ändern, Papierkorb und endgültiges Löschen erscheinen am Cursor; Löschen als Marker ohne Daten; Wiederholung am selben Cursor ist gleich.
    func testAKAB2_1_DocumentsAndDeletionsSinceCursor() async throws {
        let w = try await world()
        let a = try await doc(w, "a")
        let first = try await page(w)
        XCTAssertEqual(ids(first), [a]); XCTAssertEqual(first.items.first?["kind"] as? String, "document")
        XCTAssertEqual(first.items.first?["op"] as? String, "upsert"); XCTAssertEqual(first.items.first?["rev"] as? Int, 1)
        XCTAssertEqual((data(first, a)["files"] as? [[String: Any]])?.first?["role"] as? String, "original")
        let idle = try await page(w, cursor: first.next)
        XCTAssertEqual(idle.items.count, 0); XCTAssertEqual(idle.next, first.next)

        let tag = try await make(w, "tags", ["name": "Steuer"])
        let afterTag = try await page(w, cursor: first.next)
        XCTAssertEqual(ids(afterTag), [tag]); XCTAssertEqual(afterTag.items.first?["kind"] as? String, "tag")
        try await ok(.PATCH, base(w.tenantA) + "/documents/\(a)", json: ["title": "Neu", "tag_ids": [tag]], w)
        let changed = try await page(w, cursor: afterTag.next)
        XCTAssertEqual(ids(changed), [a])
        XCTAssertEqual(data(changed, a)["title"] as? String, "Neu"); XCTAssertEqual(data(changed, a)["tag_ids"] as? [String], [tag])
        let again = try await page(w, cursor: afterTag.next, via: app2)
        XCTAssertEqual(ids(again), ids(changed)); XCTAssertEqual(again.next, changed.next)

        try await ok(.POST, base(w.tenantA) + "/documents/\(a)/trash", json: ["reason": "Test"], w)
        let trashed = try await page(w, cursor: changed.next)
        XCTAssertEqual(ids(trashed), [a]); XCTAssertEqual(trashed.items.first?["op"] as? String, "upsert")
        XCTAssertNotNil(data(trashed, a)["trashed_at"] as? String)

        try await ok(.POST, base(w.tenantA) + "/documents/\(a)/purge", w)
        let purged = try await page(w, kinds: "document", cursor: trashed.next)
        XCTAssertEqual(ids(purged), [a]); XCTAssertEqual(purged.items.first?["op"] as? String, "delete"); XCTAssertNil(purged.items.first?["data"])
    }

    /// AK-AB2-1: Stammdaten (alle Arten) mit Löschmarkern; Umbenennen eines Tags meldet auch das Dokument; `kinds` und `limit` greifen.
    func testAKAB2_1_MasterDataAndPaging() async throws {
        let w = try await world()
        let type = try await make(w, "types", ["name": "Vertrag"])
        let group = try await make(w, "tag-groups", ["name": "Gruppe"])
        let tag = try await make(w, "tags", ["name": "Alt", "group_id": group])
        let path = try await make(w, "storage-paths", ["name": "Ablage", "template": "{title}"])
        let field = try await make(w, "custom-fields", ["name": "Betrag", "code": "betrag", "data_type": "decimal"])
        let a = try await doc(w, "m")
        try await ok(.PATCH, base(w.tenantA) + "/documents/\(a)", json: ["tag_ids": [tag]], w)
        let all = try await page(w)
        XCTAssertEqual(Set(all.items.compactMap { $0["kind"] as? String }), ["document", "type", "tag_group", "tag", "storage_path", "custom_field"])
        XCTAssertEqual(Set(ids(all)), [type, group, tag, path, field, a])
        XCTAssertEqual(data(all, tag)["name"] as? String, "Alt"); XCTAssertEqual(data(all, tag)["group_id"] as? String, group)
        XCTAssertNil(data(all, tag)["tenant_id"])

        var seen: [String] = [], cursor: String? = nil
        while true {
            let p = try await page(w, cursor: cursor, limit: 2, via: app2)
            XCTAssertLessThanOrEqual(p.items.count, 2); seen += ids(p); cursor = p.next
            if !p.more { break }
        }
        XCTAssertEqual(seen.count, 6); XCTAssertEqual(Set(seen), Set(ids(all)))

        try await ok(.PATCH, base(w.tenantA) + "/tags/\(tag)", json: ["name": "Neu"], w)
        let renamed = try await page(w, cursor: all.next)
        XCTAssertEqual(Set(ids(renamed)), [tag, a])
        try await ok(.DELETE, base(w.tenantA) + "/storage-paths/\(path)", w)
        let gone = try await page(w, cursor: renamed.next)
        XCTAssertEqual(ids(gone), [path]); XCTAssertEqual(gone.items.first?["op"] as? String, "delete"); XCTAssertNil(gone.items.first?["data"])
        let onlyTags = try await page(w, kinds: "tag")
        XCTAssertEqual(ids(onlyTags), [tag])
        for (q, code) in [("?kinds=tag,nothing", "invalid_kinds"), ("?limit=0", "invalid_limit"), ("?limit=201", "invalid_limit"), ("?cursor=abc", "invalid_cursor")] {
            let r = try await feed(w.tenantA, w.alice.token, query: q)
            XCTAssertEqual(r.status, .badRequest, "\(q) \(r.json)"); XCTAssertEqual(r.problemCode, code, q)
        }
    }

    /// AK-AB2-1: Mandantentrennung (nichts Fremdes, fremder Cursor 400), Rechte (ohne `dms.document.read` 403), Modul aus 404, Gerätetoken nur mit Modul `dms`.
    func testAKAB2_1_TenantAndPermissionFiltering() async throws {
        let w = try await world()
        let a = try await doc(w, "t")
        let created = try await call(app1, .POST, "api/v1/tenants", json: ["name": "Zweiter Mandant"], token: w.alice.token)
        let tenantB = try XCTUnwrap(created.json["id"] as? String)
        let disabled = try await feed(tenantB, w.alice.token)
        XCTAssertEqual(disabled.status, .notFound); XCTAssertEqual(disabled.problemCode, "module_disabled")
        try await setModule(tenantB, true, by: w.alice)
        let other = try await feed(tenantB, w.alice.token)
        XCTAssertEqual(other.status, .ok); XCTAssertEqual(items(other).count, 0)
        let mine = try await page(w)
        let crossed = try await feed(tenantB, w.alice.token, query: "?cursor=\(mine.next)")
        XCTAssertEqual(crossed.status, .badRequest); XCTAssertEqual(crossed.problemCode, "invalid_cursor")
        // Ein Cursor des Rechnungs-Feeds desselben Mandanten gilt hier nicht.
        try await ok(.PUT, "api/v1/tenants/\(w.tenantA)/modules/invoice", json: ["enabled": true], w)
        let inv = try await call(app1, .GET, "api/v1/tenants/\(w.tenantA)/invoice/sync/changes", token: w.alice.token)
        let invCursor = try XCTUnwrap(inv.json["next_cursor"] as? String)
        let mixed = try await feed(w.tenantA, w.alice.token, query: "?cursor=\(invCursor)")
        XCTAssertEqual(mixed.status, .badRequest, "\(mixed.json)")

        let viewer = try await addUser("customer_viewer", handle: "u_viewer", tenant: w.tenantA, by: w.alice)
        let denied = try await feed(w.tenantA, viewer.token)
        XCTAssertEqual(denied.status, .forbidden, "\(denied.json)"); XCTAssertNil(denied.json["items"])
        let member = try await addUser("member", handle: "u_member", tenant: w.tenantA, by: w.alice)
        let stranger = try await feed(tenantB, member.token)
        XCTAssertNotEqual(stranger.status, .ok); XCTAssertNil(stranger.json["items"])
        let anonymous = try await call(app1, .GET, base(w.tenantA) + "/sync/changes")
        XCTAssertEqual(anonymous.status, .unauthorized)

        let docsApp = try await deviceToken(member, tenant: w.tenantA, module: "dms")
        let viaDevice = try await feed(w.tenantA, docsApp, via: app2)
        XCTAssertEqual(viaDevice.status, .ok, "\(viaDevice.json)"); XCTAssertEqual(items(viaDevice).compactMap { $0["id"] as? String }, [a])
        let invoiceApp = try await deviceToken(w.alice, tenant: w.tenantA, module: "invoice")
        let wrongApp = try await feed(w.tenantA, invoiceApp)
        XCTAssertNotEqual(wrongApp.status, .ok); XCTAssertNil(wrongApp.json["items"])
    }

    private func deviceToken(_ user: TestSession, tenant: String, module: String) async throws -> String {
        let verifier = Data((0..<32).map { _ in UInt8.random(in: 0...255) }).base64URL
        let redirect = "org.example.\(module):/callback"
        let code = try await call(app1, .POST, "api/v1/auth/device-codes", json: [
            "module": module, "tenant_id": tenant, "code_challenge": Data(SHA256.hash(data: Data(verifier.utf8))).base64URL, "code_challenge_method": "S256",
            "redirect_uri": redirect, "device_name": "Synthetic device", "state": "test"], token: user.token)
        XCTAssertEqual(code.status, .created, "\(code.json)")
        let token = try await call(app2, .POST, "api/v1/auth/device-tokens", json: [
            "code": try XCTUnwrap(code.json["code"] as? String), "code_verifier": verifier, "redirect_uri": redirect])
        return try XCTUnwrap(token.json["token"] as? String, "\(token.json)")
    }

    // MARK: AK-AB2-2

    private actor Gate {
        private var open = false
        private var waiting: [CheckedContinuation<Void, Never>] = []
        func wait() async { if !open { await withCheckedContinuation { waiting.append($0) } } }
        func release() { open = true; waiting.forEach { $0.resume() }; waiting = [] }
    }

    /// AK-AB2-2: Verbindung A schreibt zuerst und bleibt offen, Verbindung B schreibt danach und schließt ab, der Leser rückt vor, dann schließt A ab:
    /// die Änderung von A erscheint trotzdem hinter dem Cursor.
    func testAKAB2_2_TwoConnectionsLoseNoChange() async throws {
        let w = try await world()
        let a = try await doc(w, "slow"), b = try await doc(w, "fast")
        let start = try await page(w)
        let written = Gate(), commit = Gate()
        let db1 = app1.db(.psql)
        let slow = Task {
            try await db1.transaction { tx in
                try await (tx as! any SQLDatabase).raw("UPDATE dms_documents SET title = 'slow' WHERE id = \(bind: UUID(uuidString: a)!)").run()
                await written.release()
                await commit.wait()
            }
        }
        await written.wait()
        try await (app2.db(.psql) as! any SQLDatabase).raw("UPDATE dms_documents SET title = 'fast' WHERE id = \(bind: UUID(uuidString: b)!)").run()
        let during = try await page(w, cursor: start.next, via: app2)
        XCTAssertEqual(ids(during), [b], "offene Änderung darf noch nicht sichtbar sein")
        await commit.release()
        try await slow.value
        let after = try await page(w, cursor: during.next, via: app2)
        XCTAssertEqual(ids(after), [a]); XCTAssertEqual(data(after, a)["title"] as? String, "slow")
    }

    /// AK-AB2-2: Gleichzeitige Schreiber in gegensätzlicher Reihenfolge (Dokument und DMS-Audit-Kette, DMS- und Rechnungs-Feed) über zwei Instanzen:
    /// keine Verklemmung beim COMMIT, ein fortlaufender Leser sieht am Ende jedes Objekt.
    func testAKAB2_2_OpposedWritersNeitherDeadlockNorLoseChanges() async throws {
        let w = try await world()
        let tenant = try XCTUnwrap(UUID(uuidString: w.tenantA))
        var docs: [String] = []
        for i in 0..<8 { docs.append(try await doc(w, "p\(i)")) }
        var cursor = try await page(w).next
        var seen = Set<String>()
        let dbs = [app1.db(.psql), app2.db(.psql)]
        for round in 0..<10 {
            try await withThrowingTaskGroup(of: Void.self) { group in
                for (i, id) in docs.enumerated() {
                    let db = dbs[i % 2], uuid = UUID(uuidString: id)!
                    group.addTask {
                        try await db.transaction { tx in
                            let s = tx as! any SQLDatabase
                            let update: SQLQueryString = "UPDATE dms_documents SET title = \(bind: "r\(round)") WHERE id = \(bind: uuid)"
                            let audit: SQLQueryString = "INSERT INTO audit_log (action, tenant_id, meta) VALUES ('dms.test.touched', \(bind: tenant), '{}')"
                            let contact: SQLQueryString = "INSERT INTO contacts (tenant_id, kind, display_name) VALUES (\(bind: tenant), 'person', 'Synthetisch')"
                            let steps = i % 2 == 0 ? [update, audit, contact] : [contact, audit, update]
                            for step in steps { try await s.raw(step).run() }
                        }
                    }
                }
                try await group.waitForAll()
            }
            let p = try await page(w, cursor: cursor, via: app2)
            seen.formUnion(ids(p)); cursor = p.next
            XCTAssertFalse(p.more)
        }
        XCTAssertEqual(seen, Set(docs))
        let final = try await page(w, kinds: "document")
        XCTAssertEqual(Set(final.items.compactMap { ($0["data"] as? [String: Any])?["title"] as? String }), ["r9"])
    }

    // MARK: Aufräumen, Cursor-Ablauf, Migration

    /// Alte Löschmarker werden entfernt; ein Cursor davor ist abgelaufen (410), der Neubeginn funktioniert.
    func testAKAB2_1_PurgedMarkersExpireOldCursors() async throws {
        let w = try await world()
        let a = try await doc(w, "keep")
        let tag = try await make(w, "tags", ["name": "weg"])
        let start = try await page(w)
        try await ok(.DELETE, base(w.tenantA) + "/tags/\(tag)", w)
        let head = try await page(w, cursor: start.next)
        let sweeps = DMSModule().jobSweeps(environment: [:])
        let sweep = try XCTUnwrap(sweeps[DMSExport.kind])
        try await sweep(db)
        try await aEq(try await count("dms_changes", where: "op = 'delete'"), 1)
        try await db.raw("UPDATE dms_changes SET changed_at = now() - interval '91 days' WHERE op = 'delete'").run()
        try await sweep(db)
        try await aEq(try await count("dms_changes", where: "op = 'delete'"), 0)
        let expired = try await feed(w.tenantA, w.alice.token, query: "?cursor=\(start.next)")
        XCTAssertEqual(expired.status, .gone, "\(expired.json)"); XCTAssertEqual(expired.problemCode, "cursor_expired")
        let current = try await page(w, cursor: head.next)
        XCTAssertEqual(current.items.count, 0)
        let fresh = try await page(w)
        XCTAssertEqual(ids(fresh), [a])
    }

    /// Die Migration trägt den Bestand nach und ist rückbaubar.
    func testAKAB2_1_MigrationBackfillsAndReverts() async throws {
        let w = try await world()
        let tag = try await make(w, "tags", ["name": "Bestand"])
        let a = try await doc(w, "old")
        let m = try XCTUnwrap(DMSModule().migrations.first { $0.name == "dms_046_change_feed" } as? any AsyncMigration)
        try await db.raw("DROP TRIGGER dms_feed ON dms_folders").run()  // card 02AB965A: a later migration, uses a function of this one
        try await m.revert(on: app1.db(.psql))
        let gone = try await db.raw("SELECT to_regclass('dms_changes')::text AS t").first()!.decode(column: "t", as: String?.self)
        XCTAssertNil(gone)
        _ = try await doc(w, "without-feed")
        try await m.prepare(on: app1.db(.psql))
        let p = try await page(w)
        XCTAssertEqual(p.items.count, 3); XCTAssertTrue(ids(p).contains(a)); XCTAssertTrue(ids(p).contains(tag))
        let idle = try await page(w, cursor: p.next)
        XCTAssertEqual(idle.items.count, 0)
    }
}
