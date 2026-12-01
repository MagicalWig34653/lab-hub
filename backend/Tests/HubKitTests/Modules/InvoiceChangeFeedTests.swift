import XCTVapor
import Fluent
import SQLKit
@testable import HubCore
@testable import HubKit
@testable import HubModuleDMS
@testable import HubModuleInvoice

/// WP-R4c (Teil 1, AB2 für das Rechnungsmodul): Änderungs-Feed `GET sync/changes` mit opakem Cursor, Revisionen per `If-Match` (412) und Löschmarkern nur für Entwürfe.
/// Nur synthetische Daten.
final class InvoiceChangeFeedTests: InvoicePaymentTestBase, @unchecked Sendable {

    struct Page { let items: [[String: Any]]; let next: String; let more: Bool }

    private func page(_ s: Setup, cursor: String? = nil, limit: Int = 100, via: Application? = nil, token: String? = nil) async throws -> Page {
        var path = s.base + "/sync/changes?kinds=document&limit=\(limit)"
        if let cursor { path += "&cursor=\(cursor)" }
        let r = try await call(via ?? app1, .GET, path, token: token ?? s.token)
        XCTAssertEqual(r.status, .ok, "\(r.json)")
        return Page(items: items(r), next: r.json["next_cursor"] as? String ?? "", more: r.json["has_more"] as? Bool ?? false)
    }

    private func ids(_ p: Page) -> [String] { p.items.compactMap { $0["id"] as? String } }

    private func idsAfter(_ s: Setup, _ cursor: String?) async throws -> [String] { ids(try await page(s, cursor: cursor)) }

    private func patch(_ s: Setup, _ id: String, _ body: [String: Any], ifMatch: Int? = nil, via: Application? = nil) async throws -> Resp {
        try await call(via ?? app1, .PATCH, s.docs + "/\(id)", json: body, token: s.token, headers: ifMatch.map { ["If-Match": "\"\($0)\""] } ?? [:])
    }

    /// AK-R4c-1: Wiederholte und unterbrochene Abrufe führen am gleichen Cursor ohne Lücken oder Doppelanwendung weiter.
    func testAKR4c1_CursorResumesWithoutGapsOrRepeats() async throws {
        let s = try await setup()
        let a = try await draft(s, "10"), b = try await draft(s, "20"), c = try await draft(s, "30")
        let first = try await page(s, limit: 2)
        XCTAssertEqual(ids(first), [a, b]); XCTAssertTrue(first.more)
        XCTAssertEqual(first.items.first?["op"] as? String, "upsert"); XCTAssertEqual(first.items.first?["kind"] as? String, "document")
        let data = try XCTUnwrap(first.items.first?["data"] as? [String: Any])
        XCTAssertEqual(data["id"] as? String, a); XCTAssertEqual(first.items.first?["rev"] as? Int, data["rev"] as? Int)
        // Wiederholter Abruf mit demselben Cursor liefert dasselbe, Abruf über die zweite Instanz auch.
        let second = try await page(s, cursor: first.next, limit: 2)
        let again = try await page(s, cursor: first.next, limit: 2, via: app2)
        XCTAssertEqual(ids(second), [c]); XCTAssertEqual(ids(again), [c]); XCTAssertFalse(second.more)
        XCTAssertEqual(second.next, again.next)
        // Am Ende bleibt der Cursor stehen; eine Änderung erscheint genau einmal mit höherer Revision.
        let idle = try await page(s, cursor: second.next)
        XCTAssertEqual(ids(idle), []); XCTAssertEqual(idle.next, second.next)
        let changed = try await patch(s, b, ["note": "geändert"])
        XCTAssertEqual(changed.status, .ok, "\(changed.json)")
        let delta = try await page(s, cursor: second.next)
        XCTAssertEqual(ids(delta), [b]); XCTAssertEqual(delta.items.first?["rev"] as? Int, changed.json["rev"] as? Int)
        let afterDelta = try await idsAfter(s, delta.next)
        XCTAssertEqual(afterDelta, [])
        // Ein Neubeginn ohne Cursor liefert den Gesamtstand: jedes Objekt einmal, mit der aktuellen Revision.
        let all = try await page(s)
        XCTAssertEqual(Set(ids(all)), Set([a, b, c])); XCTAssertEqual(ids(all).count, 3)
    }

    private final class Flag: @unchecked Sendable { var done = false }

    /// AK-R4c-1: Gleichzeitige Schreiber über zwei Instanzen, während ein Leser fortlaufend mit seinem Cursor abruft: am Ende hat der Leser jedes Objekt gesehen.
    func testAKR4c1_ConcurrentWritersLeaveNoGap() async throws {
        let s = try await setup()
        let seed = try await draft(s, "1")
        let flag = Flag()
        let writers = Task { () -> [String] in
            defer { flag.done = true }
            return try await withThrowingTaskGroup(of: [String].self) { group in
                for worker in 0..<4 {
                    group.addTask {
                        var made: [String] = []
                        for i in 0..<5 {
                            made.append(try await self.draft(s, "\(worker * 10 + i + 2)"))
                            _ = try await self.patch(s, seed, ["note": "w\(worker)-\(i)"], via: worker % 2 == 0 ? self.app1 : self.app2)
                        }
                        return made
                    }
                }
                var all: [String] = []
                for try await part in group { all += part }
                return all
            }
        }
        var seen = Set<String>(), cursor: String? = nil, drained = false
        while true {
            let finishedBefore = flag.done
            let p = try await page(s, cursor: cursor, limit: 3, via: app2)
            seen.formUnion(ids(p)); cursor = p.next
            if p.more { continue }
            if finishedBefore { drained = true; break }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        let created = try await writers.value
        XCTAssertTrue(drained); XCTAssertEqual(created.count, 20)
        XCTAssertEqual(seen, Set(created + [seed]))
        // Der Cursor des Lesers steht am Ende; ein späteres Objekt erscheint genau dort.
        let more = try await draft(s, "99")
        let tailIDs = try await idsAfter(s, cursor)
        XCTAssertEqual(tailIDs, [more])
    }

    /// AK-R4c-2: Veraltete Revisionen erzeugen einen sichtbaren Konflikt (412), ohne etwas zu ändern. Löschmarker nur für löschbare Objekte.
    func testAKR4c2_StaleRevisionConflictAndDeleteMarkers() async throws {
        let s = try await setup()
        let id = try await draft(s, "50")
        let current = try await call(app1, .GET, s.docs + "/\(id)", token: s.token)
        let rev = try XCTUnwrap(current.json["rev"] as? Int)
        let ok = try await patch(s, id, ["note": "eins"], ifMatch: rev)
        XCTAssertEqual(ok.status, .ok, "\(ok.json)"); XCTAssertEqual(ok.json["rev"] as? Int, rev + 1)
        let stale = try await patch(s, id, ["note": "zwei"], ifMatch: rev)
        XCTAssertEqual(stale.status, .preconditionFailed, "\(stale.json)")
        let kept = try await call(app2, .GET, s.docs + "/\(id)", token: s.token)
        XCTAssertEqual(kept.json["note"] as? String, "eins"); XCTAssertEqual(kept.json["rev"] as? Int, rev + 1)
        let staleDelete = try await call(app1, .DELETE, s.docs + "/\(id)", token: s.token, headers: ["If-Match": "\(rev)"])
        XCTAssertEqual(staleDelete.status, .preconditionFailed)
        let bad = try await patch(s, id, ["note": "x"], via: app1)
        XCTAssertEqual(bad.status, .ok); XCTAssertEqual(bad.json["rev"] as? Int, rev + 2, "ohne If-Match bleibt die bisherige Schreibweise erlaubt")
        let before = try await page(s)
        // Löschen eines Entwurfs: Marker mit der letzten Revision, danach kein Upsert mehr für dieses Objekt.
        let gone = try await call(app1, .DELETE, s.docs + "/\(id)", token: s.token, headers: ["If-Match": "\"\(rev + 2)\""])
        XCTAssertEqual(gone.status, .noContent)
        let after = try await page(s, cursor: before.next)
        XCTAssertEqual(ids(after), [id]); XCTAssertEqual(after.items.first?["op"] as? String, "delete"); XCTAssertNil(after.items.first?["data"])
        let fresh = try await page(s)
        XCTAssertEqual(fresh.items.filter { ($0["id"] as? String) == id }.map { $0["op"] as? String }, ["delete"])
        // Ein finaler Beleg lässt sich nicht löschen und erzeugt keinen Löschmarker; er erscheint als Upsert mit Status final.
        let finalID = try await invoice(s)
        let refuse = try await call(app1, .DELETE, s.docs + "/\(finalID)", token: s.token)
        XCTAssertNotEqual(refuse.status, .noContent, "\(refuse.json)")
        let last = try await page(s, cursor: fresh.next)
        XCTAssertEqual(last.items.compactMap { $0["op"] as? String }.filter { $0 == "delete" }, [])
        XCTAssertEqual((last.items.last?["data"] as? [String: Any])?["status"] as? String, "final")
        let malformed = try await patch(s, finalID, ["note": "x"], ifMatch: nil)
        XCTAssertNotEqual(malformed.status, .ok)
        let junk = try await call(app1, .PATCH, s.docs + "/\(id)", json: ["note": "x"], token: s.token, headers: ["If-Match": "abc"])
        XCTAssertEqual(junk.status, .unprocessableEntity, "\(junk.json)")
    }

    /// Die App liest den Feed mit ihrem Gerätetoken (AB1); ein widerrufenes Token ist sofort wirkungslos.
    func testAKR4c1_DeviceTokenReadsTheFeed() async throws {
        let s = try await setup()
        let id = try await draft(s, "10")
        let token = try await device(s.w.alice, tenant: s.w.tenantA)
        let viaDevice = try await page(s, via: app2, token: token)
        XCTAssertEqual(ids(viaDevice), [id])
        let revoked = try await call(app1, .DELETE, "api/v1/auth/device-tokens/current", token: token)
        XCTAssertTrue([.noContent, .ok].contains(revoked.status), "\(revoked.status) \(revoked.json)")
        let after = try await call(app2, .GET, s.base + "/sync/changes", token: token)
        XCTAssertEqual(after.status, .unauthorized)
    }

    /// Mandantentrennung, Rechte, ungültiger Cursor.
    func testAKR4c2_TenantsPermissionsAndCursorChecks() async throws {
        let s = try await setup()
        _ = try await draft(s, "10")
        let a = try await page(s)
        XCTAssertEqual(a.items.count, 1)
        let second = try await call(app1, .POST, "api/v1/tenants", json: ["name": "Zweiter Mandant"], token: s.token)
        let tenantB = try XCTUnwrap(second.json["id"] as? String)
        try await setModule(tenantB, true, by: s.w.alice)
        let other = Setup(w: World(alice: s.w.alice, tenantA: tenantB), contact: "", types: [:])
        let foreign = try await call(app1, .GET, other.base + "/sync/changes?cursor=\(a.next)", token: s.token)
        let fresh = try await page(other)
        XCTAssertEqual(foreign.status, .badRequest, "Cursor eines anderen Mandanten wird abgelehnt: \(foreign.json)"); XCTAssertEqual(fresh.items.count, 0)
        // ohne Leserecht
        let viewer = try await addUser("customer_viewer", handle: "viewer", tenant: s.w.tenantA, by: s.w.alice)
        let denied = try await call(app1, .GET, s.base + "/sync/changes", token: viewer.token)
        XCTAssertEqual(denied.status, .forbidden)
        let anonymous = try await call(app1, .GET, s.base + "/sync/changes")
        XCTAssertEqual(anonymous.status, .unauthorized)
        // ungültige Cursor und Grenzen
        for bad in ["%25%25", "bm90LWEtY3Vyc29y"] {
            let r = try await call(app1, .GET, s.base + "/sync/changes?cursor=\(bad)", token: s.token)
            XCTAssertEqual(r.status, .badRequest, "\(bad) \(r.json)")
        }
        let tooMany = try await call(app1, .GET, s.base + "/sync/changes?limit=0", token: s.token)
        XCTAssertEqual(tooMany.status, .badRequest)
        // Modul aus: nicht erreichbar
        try await setModule(s.w.tenantA, false, by: s.w.alice)
        let off = try await call(app1, .GET, s.base + "/sync/changes", token: s.token)
        XCTAssertTrue([.notFound, .forbidden].contains(off.status), "\(off.status)")
    }
}
