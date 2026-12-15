import XCTVapor
import Fluent
import SQLKit
@testable import HubCore
@testable import HubKit
@testable import HubModuleDMS
@testable import HubModuleInvoice

/// WP-R4c (Teil 2): Der Änderungs-Feed führt auch Kontakte, Zahlungen und Beleg-Verknüpfungen; alte Löschmarker werden aufgeräumt, ein Cursor vor dem Aufräumen läuft ab (410).
/// Nur synthetische Daten.
final class InvoiceChangeFeedKindsTests: InvoicePaymentTestBase, @unchecked Sendable {

    struct Page { let items: [[String: Any]]; let next: String; let more: Bool }

    private func page(_ s: Setup, kinds: String? = nil, cursor: String? = nil, limit: Int = 100, via: Application? = nil) async throws -> Page {
        var path = s.base + "/sync/changes?limit=\(limit)"
        if let kinds { path += "&kinds=\(kinds)" }
        if let cursor { path += "&cursor=\(cursor)" }
        let r = try await call(via ?? app1, .GET, path, token: s.token)
        XCTAssertEqual(r.status, .ok, "\(r.json)")
        return Page(items: items(r), next: r.json["next_cursor"] as? String ?? "", more: r.json["has_more"] as? Bool ?? false)
    }

    private func ids(_ p: Page) -> [String] { p.items.compactMap { $0["id"] as? String } }
    private func ops(_ p: Page) -> [String] { p.items.compactMap { $0["op"] as? String } }
    private func contactURL(_ s: Setup, _ id: String? = nil) -> String { "api/v1/tenants/\(s.w.tenantA)/contacts" + (id.map { "/\($0)" } ?? "") }

    /// AK-R4c-1 (Kontakte): Anlegen, Ändern des Kontakts und seiner Unterlisten, Löschen (Marker) und Zusammenführen erscheinen mit steigender Revision am Cursor.
    func testAKR4c1_ContactsAreInTheFeed() async throws {
        let s = try await setup()
        let first = try await page(s, kinds: "contact")
        XCTAssertEqual(ids(first), [s.contact]); XCTAssertEqual(first.items.first?["kind"] as? String, "contact")
        XCTAssertEqual(first.items.first?["op"] as? String, "upsert"); XCTAssertEqual(first.items.first?["rev"] as? Int, 1)
        XCTAssertEqual((first.items.first?["data"] as? [String: Any])?["display_name"] as? String, "Kunde AG")
        // Änderung am Kontakt und an einer Unterliste: je Commit eine höhere Revision, nur ein Eintrag je Objekt.
        let renamed = try await call(app1, .PATCH, contactURL(s, s.contact), json: ["display_name": "Kunde SE"], token: s.token)
        XCTAssertEqual(renamed.status, .ok, "\(renamed.json)")
        let withMail = try await call(app2, .PATCH, contactURL(s, s.contact), json: ["emails": [["email": "info@kunde.example"]]], token: s.token)
        XCTAssertEqual(withMail.status, .ok, "\(withMail.json)")
        let delta = try await page(s, kinds: "contact", cursor: first.next)
        XCTAssertEqual(ids(delta), [s.contact]); XCTAssertEqual(delta.items.first?["rev"] as? Int, 3)
        let data = try XCTUnwrap(delta.items.first?["data"] as? [String: Any])
        XCTAssertEqual(data["display_name"] as? String, "Kunde SE")
        XCTAssertEqual((data["emails"] as? [[String: Any]])?.first?["email"] as? String, "info@kunde.example")
        // Löschen (weiches Löschen im Kern) wird zum Löschmarker ohne Nutzdaten.
        let other = try await call(app1, .POST, contactURL(s), json: ["kind": "person", "display_name": "Max Muster"], token: s.token)
        let otherID = try XCTUnwrap(other.json["id"] as? String)
        let afterCreate = try await page(s, kinds: "contact", cursor: delta.next)
        XCTAssertEqual(ids(afterCreate), [otherID])
        let gone = try await call(app2, .DELETE, contactURL(s, otherID), token: s.token)
        XCTAssertEqual(gone.status, .noContent)
        let marker = try await page(s, kinds: "contact", cursor: afterCreate.next)
        XCTAssertEqual(ids(marker), [otherID]); XCTAssertEqual(ops(marker), ["delete"]); XCTAssertNil(marker.items.first?["data"])
        let fresh = try await page(s, kinds: "contact")
        XCTAssertEqual(Set(ids(fresh)), Set([s.contact, otherID]))
        XCTAssertEqual(fresh.items.filter { ($0["id"] as? String) == otherID }.compactMap { $0["op"] as? String }, ["delete"])
    }

    /// AK-R4c-1 (Zahlungen): Eine Zahlung erscheint mit Zuordnungen; Zuordnen, Rücknahme und Storno erhöhen die Revision.
    func testAKR4c1_PaymentsAreInTheFeed() async throws {
        let s = try await setup()
        let inv = try await invoice(s, "119")
        let pay = try await payment(s, "119")
        let first = try await page(s, kinds: "payment")
        XCTAssertEqual(ids(first), [pay]); XCTAssertEqual(first.items.first?["kind"] as? String, "payment"); XCTAssertEqual(first.items.first?["rev"] as? Int, 1)
        let d1 = try XCTUnwrap(first.items.first?["data"] as? [String: Any])
        XCTAssertEqual(d1["amount"] as? String, "119.00"); XCTAssertEqual((d1["allocations"] as? [Any])?.count, 0)
        let alloc = try await allocate(s, pay, inv, "119", via: app2)
        XCTAssertEqual(alloc.status, .created, "\(alloc.json)")
        let second = try await page(s, kinds: "payment", cursor: first.next)
        XCTAssertEqual(ids(second), [pay]); XCTAssertEqual(second.items.first?["rev"] as? Int, 2)
        let d2 = try XCTUnwrap(second.items.first?["data"] as? [String: Any])
        XCTAssertEqual((d2["allocations"] as? [[String: Any]])?.count, 1); XCTAssertEqual(d2["unallocated"] as? String, "0.00")
        // Ein Leser ohne Filter sieht Beleg, Kontakt, Zahlung je einmal.
        let all = try await page(s)
        XCTAssertEqual(Set(all.items.compactMap { $0["kind"] as? String }), Set(["document", "contact", "payment"]))
        XCTAssertEqual(all.items.count, 3)
        // Zahlungen eines anderen Mandanten erscheinen nicht.
        let second2 = try await call(app1, .POST, "api/v1/tenants", json: ["name": "Zweiter Mandant"], token: s.token)
        let tenantB = try XCTUnwrap(second2.json["id"] as? String)
        try await setModule(tenantB, true, by: s.w.alice)
        let foreign = try await page(Setup(w: World(alice: s.w.alice, tenantA: tenantB), contact: "", types: [:]))
        XCTAssertEqual(foreign.items.count, 0)
    }

    /// AK-R4c-1 (Verknüpfungen): Gutschrift und Umwandlung erzeugen eine Verknüpfung; sie verschwindet mit dem Entwurf als Löschmarker.
    func testAKR4c1_DocumentLinksAreInTheFeed() async throws {
        let s = try await setup()
        let inv = try await invoice(s, "119")
        let note = try await creditNote(s, inv)
        XCTAssertEqual(note.status, .created, "\(note.json)")
        let noteID = try XCTUnwrap(note.json["id"] as? String)
        let links = try await page(s, kinds: "link")
        XCTAssertEqual(links.items.count, 1); XCTAssertEqual(links.items.first?["kind"] as? String, "link")
        let data = try XCTUnwrap(links.items.first?["data"] as? [String: Any])
        XCTAssertEqual(data["from_document_id"] as? String, inv); XCTAssertEqual(data["to_document_id"] as? String, noteID); XCTAssertEqual(data["kind"] as? String, "credit_note")
        XCTAssertEqual(data["id"] as? String, links.items.first?["id"] as? String)
        let linkID = try XCTUnwrap(links.items.first?["id"] as? String)
        // Der Entwurf der Gutschrift wird gelöscht: Beleg und Verknüpfung bekommen je einen Löschmarker.
        let del = try await call(app1, .DELETE, s.docs + "/\(noteID)", token: s.token)
        XCTAssertEqual(del.status, .noContent, "\(del.json)")
        let after = try await page(s, kinds: "link,document", cursor: links.next)
        XCTAssertEqual(Set(ids(after)), Set([noteID, linkID])); XCTAssertEqual(Set(ops(after)), Set(["delete"]))
        // `kinds` ist geprüft.
        let bad = try await call(app1, .GET, s.base + "/sync/changes?kinds=document,nothing", token: s.token)
        XCTAssertEqual(bad.status, .badRequest, "\(bad.json)"); XCTAssertEqual(bad.problemCode, "invalid_kinds")
    }

    /// AK-R4c-1: Gleichzeitige Schreiber verschiedener Arten über zwei Instanzen; ein fortlaufender Leser sieht am Ende jedes Objekt.
    func testAKR4c1_MixedWritersLeaveNoGap() async throws {
        let s = try await setup()
        var made: [String] = [s.contact]
        var cursor: String? = nil, seen = Set<String>()
        func drain() async throws {
            while true {
                let p = try await page(s, cursor: cursor, limit: 3, via: app2)
                seen.formUnion(ids(p)); cursor = p.next
                if !p.more { break }
            }
        }
        try await withThrowingTaskGroup(of: String.self) { group in
            for i in 0..<6 {
                group.addTask {
                    let r = try await self.call(i % 2 == 0 ? self.app1 : self.app2, .POST, self.contactURL(s), json: ["kind": "person", "display_name": "Kontakt \(i)"], token: s.token)
                    return r.json["id"] as? String ?? ""
                }
                group.addTask { try await self.draft(s, "\(10 + i)") }
            }
            for try await id in group { made.append(id); try await drain() }
        }
        try await drain()
        XCTAssertEqual(made.count, 13); XCTAssertEqual(seen, Set(made))
    }

    // MARK: Cursor-Ablauf und Aufräumen

    private func age(_ days: Int) async throws {
        _ = try await scalar("""
            WITH u AS (UPDATE invoice_changes SET changed_at = now() - make_interval(days => \(days)) WHERE op = 'delete' RETURNING 1) SELECT count(*)::bigint AS v FROM u
            """, as: Int64.self)
    }

    /// AK-R4c-4: Löschmarker, die älter als die Aufbewahrungsfrist sind, werden entfernt; ein älterer Cursor läuft mit 410 `cursor_expired` ab, ein neuer Start und ein aktueller Cursor nicht.
    func testAKR4c4_OldDeleteMarkersAreRemovedAndOldCursorsExpire() async throws {
        let s = try await setup()
        let keep = try await draft(s, "10"), gone = try await draft(s, "20")
        let before = try await page(s)
        XCTAssertEqual(before.items.count, 3)
        let del = try await call(app1, .DELETE, s.docs + "/\(gone)", token: s.token)
        XCTAssertEqual(del.status, .noContent)
        let contactGone = try await call(app1, .POST, contactURL(s), json: ["kind": "person", "display_name": "Weg"], token: s.token)
        let cid = try XCTUnwrap(contactGone.json["id"] as? String)
        let delContact = try await call(app1, .DELETE, contactURL(s, cid), token: s.token)
        XCTAssertEqual(delContact.status, .noContent)
        let mid = try await page(s, cursor: before.next)
        XCTAssertEqual(Set(ids(mid)), Set([gone, cid]))
        // Zu junge Marker bleiben, auch nach dem Aufräumen; der alte Cursor gilt weiter.
        try await InvoiceChangeFeed.feed.purgeDeleteMarkers(retentionDays: 90, on: app1.db(.psql) as! any SQLDatabase)
        try await aEq(try await count("invoice_changes", where: "op = 'delete'"), 2)
        let still = try await call(app1, .GET, s.base + "/sync/changes?cursor=\(before.next)", token: s.token)
        XCTAssertEqual(still.status, .ok)
        // Alte Marker verschwinden; Upserts bleiben unberührt.
        try await age(100)
        let removed = try await InvoiceChangeFeed.feed.purgeDeleteMarkers(retentionDays: 90, on: app1.db(.psql) as! any SQLDatabase)
        XCTAssertEqual(removed, 2)
        try await aEq(try await count("invoice_changes", where: "op = 'delete'"), 0)
        try await aEq(try await count("invoice_changes", where: "op = 'upsert'"), 2)
        // Der Cursor vor den gelöschten Markern könnte Löschungen verpassen: 410, der Client beginnt neu.
        let expired = try await call(app1, .GET, s.base + "/sync/changes?cursor=\(before.next)", token: s.token)
        XCTAssertEqual(expired.status, .gone, "\(expired.json)"); XCTAssertEqual(expired.problemCode, "cursor_expired")
        let restart = try await page(s)
        XCTAssertEqual(Set(ids(restart)), Set([s.contact, keep]))
        // Wer nach dem Aufräumen am Ende steht, setzt ohne Fehler fort; neue Änderungen kommen an.
        let more = try await draft(s, "30")
        let resumed = try await page(s, cursor: restart.next)
        XCTAssertEqual(ids(resumed), [more])
        // Ein Cursor am Anfang (kein Stand) gilt immer als Neubeginn.
        let zero = try await call(app1, .GET, s.base + "/sync/changes?cursor=\(InvoiceChangeFeed.encode(tenant: UUID(uuidString: s.w.tenantA)!, seq: 0))", token: s.token)
        XCTAssertEqual(zero.status, .ok)
    }

    /// AK-R4c-4: Das Aufräumen läuft im Worker-Sweep des Rechnungsmoduls, je Mandant getrennt.
    func testAKR4c4_WorkerSweepPurgesAndKeepsTenantsApart() async throws {
        let s = try await setup()
        let gone = try await draft(s, "10")
        let before = try await page(s)
        _ = try await call(app1, .DELETE, s.docs + "/\(gone)", token: s.token)
        let second = try await call(app1, .POST, "api/v1/tenants", json: ["name": "Zweiter Mandant"], token: s.token)
        let tenantB = try XCTUnwrap(second.json["id"] as? String)
        try await setModule(tenantB, true, by: s.w.alice)
        let other = Setup(w: World(alice: s.w.alice, tenantA: tenantB), contact: "", types: [:])
        try await age(200)
        let sweep = try XCTUnwrap(InvoiceModule().jobSweeps(environment: [:])["invoice.render"])
        try await sweep(app1.db(.psql) as! any SQLDatabase)
        try await aEq(try await count("invoice_changes", where: "op = 'delete'"), 0)
        let expired = try await call(app1, .GET, s.base + "/sync/changes?cursor=\(before.next)", token: s.token)
        XCTAssertEqual(expired.status, .gone)
        // Mandant B hat nichts verloren; sein Cursor bleibt gültig.
        let b = try await page(other)
        let bAgain = try await call(app1, .GET, other.base + "/sync/changes?cursor=\(b.next)", token: s.token)
        XCTAssertEqual(bAgain.status, .ok)
    }

    /// Die Migration `invoice_037_change_feed_kinds` trägt den Bestand nach und ist rückbaubar.
    func testAKR4c1_MigrationBackfillsAndReverts() async throws {
        let s = try await setup()
        _ = try await payment(s, "50")
        let m = try XCTUnwrap(InvoiceModule().migrations.first { $0.name == "invoice_037_change_feed_kinds" } as? any AsyncMigration)
        let database = app1.db(.psql)
        try await m.revert(on: database)
        try await aEq(try await count("invoice_changes", where: "kind <> 'document'"), 0)
        let contactAfterRevert = try await call(app1, .PATCH, contactURL(s, s.contact), json: ["display_name": "Ohne Trigger"], token: s.token)
        XCTAssertEqual(contactAfterRevert.status, .ok)
        try await aEq(try await count("invoice_changes", where: "kind <> 'document'"), 0)
        try await m.prepare(on: database)
        let all = try await page(s)
        XCTAssertEqual(Set(all.items.compactMap { $0["kind"] as? String }), Set(["contact", "payment"]))
        XCTAssertEqual((all.items.first { $0["kind"] as? String == "contact" }?["data"] as? [String: Any])?["display_name"] as? String, "Ohne Trigger")
    }
}
