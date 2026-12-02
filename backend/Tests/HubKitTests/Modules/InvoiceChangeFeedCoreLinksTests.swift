import XCTVapor
import Fluent
import SQLKit
@testable import HubCore
@testable import HubKit
@testable import HubModuleDMS
@testable import HubModuleInvoice

/// WP-R4c-Rest (b): Der Änderungs-Feed führt auch die generischen Verknüpfungen des Kerns (Tabelle `links`, Art `core_link`). Entfernen (`removed_at`) ergibt einen Löschmarker,
/// Rückgängig wieder einen Upsert. Verknüpfungen zu Modulen, die der Aufrufer nicht sehen darf, fehlen wie in der generischen Verknüpfungsroute. Nur synthetische Daten.
final class InvoiceChangeFeedCoreLinksTests: InvoicePaymentTestBase, @unchecked Sendable {
    override var testModules: [any HubModule] { [DMSModule(objectStore: ObjectStoreConfig(kind: .db), maxUploadBytes: 1_000_000), InvoiceModule()] }

    private func linksURL(_ s: Setup, _ id: String? = nil) -> String { "api/v1/tenants/\(s.w.tenantA)/links" + (id.map { "/\($0)" } ?? "") }

    private func coreLinks(_ s: Setup, cursor: String? = nil, via: Application? = nil, token: String? = nil) async throws -> (items: [[String: Any]], next: String) {
        let r = try await call(via ?? app1, .GET, s.base + "/sync/changes?kinds=core_link" + (cursor.map { "&cursor=\($0)" } ?? ""), token: token ?? s.token)
        XCTAssertEqual(r.status, .ok, "\(r.json)")
        return (items(r), r.json["next_cursor"] as? String ?? "")
    }

    /// AK-R4cRest-2: Anlegen, Entfernen und Rückgängig einer Kern-Verknüpfung erscheinen mit steigender Revision; Entfernen ist ein Löschmarker ohne Nutzdaten.
    func testAKR4cRest2_CoreLinksAreInTheFeed() async throws {
        let s = try await setup()
        let doc = try await invoice(s, "119")
        let created = try await call(app1, .POST, linksURL(s), json: ["from_type": "invoice.document", "from_id": doc, "to_type": "contact", "to_id": s.contact, "kind": "correspondent"], token: s.token)
        XCTAssertEqual(created.status, .created, "\(created.json)")
        let linkID = try XCTUnwrap(created.json["id"] as? String).uppercased()
        let first = try await coreLinks(s)
        XCTAssertEqual(first.items.count, 1)
        let item = try XCTUnwrap(first.items.first)
        XCTAssertEqual(item["kind"] as? String, "core_link"); XCTAssertEqual(item["id"] as? String, linkID)
        XCTAssertEqual(item["op"] as? String, "upsert"); XCTAssertEqual(item["rev"] as? Int, 1)
        let data = try XCTUnwrap(item["data"] as? [String: Any])
        XCTAssertEqual(data["id"] as? String, linkID)
        XCTAssertEqual(data["from_type"] as? String, "invoice.document"); XCTAssertEqual((data["from_id"] as? String)?.uppercased(), doc.uppercased())
        XCTAssertEqual(data["to_type"] as? String, "contact"); XCTAssertEqual((data["to_id"] as? String)?.uppercased(), s.contact.uppercased())
        XCTAssertEqual(data["kind"] as? String, "correspondent"); XCTAssertEqual(data["source"] as? String, "manual")
        XCTAssertNotNil(data["created_at"]); XCTAssertTrue(data["removed_at"] is NSNull || data["removed_at"] == nil)
        XCTAssertNil(data["created_by"], "keine Nutzer-IDs im Feed"); XCTAssertNil(data["removed_by"])
        // Entfernen über die andere Instanz: Löschmarker, Revision 2.
        let removed = try await call(app2, .DELETE, linksURL(s, linkID.lowercased()), token: s.token)
        XCTAssertEqual(removed.status, .noContent, "\(removed.json)")
        let marker = try await coreLinks(s, cursor: first.next, via: app2)
        XCTAssertEqual(marker.items.count, 1); XCTAssertEqual(marker.items.first?["id"] as? String, linkID)
        XCTAssertEqual(marker.items.first?["op"] as? String, "delete"); XCTAssertEqual(marker.items.first?["rev"] as? Int, 2)
        XCTAssertNil(marker.items.first?["data"])
        // Rückgängig: wieder Upsert mit Daten, Revision 3; ein Neubeginn zeigt nur den Endstand.
        let restored = try await call(app1, .POST, linksURL(s, linkID.lowercased()) + "/restore", token: s.token)
        XCTAssertEqual(restored.status, .ok, "\(restored.json)")
        let back = try await coreLinks(s, cursor: marker.next)
        XCTAssertEqual(back.items.first?["op"] as? String, "upsert"); XCTAssertEqual(back.items.first?["rev"] as? Int, 3)
        XCTAssertNotNil(back.items.first?["data"])
        let fresh = try await coreLinks(s)
        XCTAssertEqual(fresh.items.count, 1)
        // Ohne `kinds` ist die Art enthalten; die Beleg-Verknüpfung (`link`) bleibt eine eigene Art.
        let all = try await call(app1, .GET, s.base + "/sync/changes", token: s.token)
        XCTAssertTrue(Set(items(all).compactMap { $0["kind"] as? String }).contains("core_link"))
    }

    /// AK-R4cRest-2: Gleichzeitige Schreiber über zwei Instanzen; ein fortlaufender Leser verliert keine Verknüpfung.
    func testAKR4cRest2_ConcurrentLinkWritersLeaveNoGap() async throws {
        let s = try await setup()
        var cursor: String? = nil, seen = Set<String>(), made = Set<String>()
        func drain() async throws {
            while true {
                let r = try await coreLinks(s, cursor: cursor, via: app2)
                seen.formUnion(r.items.compactMap { $0["id"] as? String }); cursor = r.next
                let more = try await call(app2, .GET, s.base + "/sync/changes?kinds=core_link&limit=2" + (cursor.map { "&cursor=\($0)" } ?? ""), token: s.token)
                if (more.json["has_more"] as? Bool) != true { break }
            }
        }
        try await withThrowingTaskGroup(of: String.self) { group in
            for i in 0..<6 {
                group.addTask {
                    let r = try await self.call(i % 2 == 0 ? self.app1 : self.app2, .POST, self.linksURL(s), json: [
                        "from_type": "invoice.document", "from_id": UUID().uuidString, "to_type": "contact", "to_id": s.contact, "kind": "k\(i)"], token: s.token)
                    return (r.json["id"] as? String ?? "").uppercased()
                }
            }
            for try await id in group { made.insert(id); try await drain() }
        }
        try await drain()
        XCTAssertEqual(made.count, 6); XCTAssertEqual(seen, made)
    }

    /// AK-R4cRest-2: Verknüpfungen zu einem Modul, das der Aufrufer nicht sehen darf (hier: DMS nicht aktiv), fehlen im Feed wie in der generischen Route, auch ihre Löschmarker.
    func testAKR4cRest2_HiddenModuleLinksAreLeftOut() async throws {
        let s = try await setup()
        let doc = try await invoice(s, "119")
        let visible = try await call(app1, .POST, linksURL(s), json: ["from_type": "invoice.document", "from_id": doc, "to_type": "contact", "to_id": s.contact, "kind": "correspondent"], token: s.token)
        XCTAssertEqual(visible.status, .created, "\(visible.json)")
        let hiddenID = try await scalar("""
            INSERT INTO links (tenant_id, from_type, from_id, to_type, to_id, kind, source) VALUES ('\(s.w.tenantA)', 'dms.document', gen_random_uuid(), 'contact', '\(s.contact)', 'correspondent', 'system')
            RETURNING id::text AS v
            """, as: String.self).uppercased()
        let feed = try await coreLinks(s)
        XCTAssertEqual(feed.items.count, 1); XCTAssertNotEqual(feed.items.first?["id"] as? String, hiddenID)
        // Ihr Löschmarker bleibt ebenso verborgen.
        _ = try await scalar("UPDATE links SET removed_at = now() WHERE id = '\(hiddenID)' RETURNING id::text AS v", as: String.self)
        let afterRemove = try await coreLinks(s, cursor: feed.next)
        XCTAssertEqual(afterRemove.items.count, 0)
        // Mit aktivem DMS und Leserecht erscheinen sie: Neubeginn zeigt beide Verknüpfungen, den entfernten als Marker.
        let on = try await call(app1, .PUT, "api/v1/tenants/\(s.w.tenantA)/modules/dms", json: ["enabled": true], token: s.token)
        XCTAssertEqual(on.status, .ok, "\(on.json)")
        let all = try await coreLinks(s, via: app2)
        XCTAssertEqual(all.items.count, 2)
        XCTAssertEqual(all.items.first { ($0["id"] as? String) == hiddenID }?["op"] as? String, "delete")
    }

    /// AK-R4cRest-2: Mandanten bleiben getrennt.
    func testAKR4cRest2_TenantsStayApart() async throws {
        let s = try await setup()
        let doc = try await invoice(s, "119")
        _ = try await call(app1, .POST, linksURL(s), json: ["from_type": "invoice.document", "from_id": doc, "to_type": "contact", "to_id": s.contact, "kind": "correspondent"], token: s.token)
        let second = try await call(app1, .POST, "api/v1/tenants", json: ["name": "Zweiter Mandant"], token: s.token)
        let tenantB = try XCTUnwrap(second.json["id"] as? String)
        try await setModule(tenantB, true, by: s.w.alice)
        let other = Setup(w: World(alice: s.w.alice, tenantA: tenantB), contact: "", types: [:])
        let b = try await coreLinks(other)
        XCTAssertEqual(b.items.count, 0)
        let foreign = try await call(app1, .GET, other.base + "/sync/changes?kinds=core_link&cursor=\(try await coreLinks(s).next)", token: s.token)
        XCTAssertEqual(foreign.status, .badRequest, "\(foreign.json)"); XCTAssertEqual(foreign.problemCode, "invalid_cursor")
    }

    /// Die Migration `invoice_039_change_feed_core_links` trägt vorhandene Verknüpfungen nach (entfernte als Löschmarker) und ist rückbaubar.
    func testAKR4cRest2_MigrationBackfillsAndReverts() async throws {
        let s = try await setup()
        let doc = try await invoice(s, "119")
        let a = try await call(app1, .POST, linksURL(s), json: ["from_type": "invoice.document", "from_id": doc, "to_type": "contact", "to_id": s.contact, "kind": "correspondent"], token: s.token)
        let b = try await call(app1, .POST, linksURL(s), json: ["from_type": "invoice.document", "from_id": doc, "to_type": "contact", "to_id": s.contact, "kind": "other"], token: s.token)
        let bID = try XCTUnwrap(b.json["id"] as? String)
        XCTAssertEqual(a.status, .created); XCTAssertEqual(b.status, .created)
        _ = try await call(app1, .DELETE, linksURL(s, bID), token: s.token)
        let m = try XCTUnwrap(InvoiceModule().migrations.first { $0.name == "invoice_039_change_feed_core_links" } as? any AsyncMigration)
        let database = app1.db(.psql)
        try await m.revert(on: database)
        try await aEq(try await count("invoice_changes", where: "kind = 'core_link'"), 0)
        let during = try await call(app1, .POST, linksURL(s), json: ["from_type": "invoice.document", "from_id": doc, "to_type": "contact", "to_id": s.contact, "kind": "third"], token: s.token)
        XCTAssertEqual(during.status, .created)
        try await aEq(try await count("invoice_changes", where: "kind = 'core_link'"), 0)
        try await m.prepare(on: database)
        let all = try await coreLinks(s)
        XCTAssertEqual(all.items.count, 3)
        XCTAssertEqual(all.items.first { ($0["id"] as? String) == bID.uppercased() }?["op"] as? String, "delete")
        XCTAssertEqual(all.items.filter { ($0["op"] as? String) == "upsert" }.count, 2)
    }
}
