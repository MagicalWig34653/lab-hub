import XCTVapor
import Fluent
import SQLKit
@testable import HubCore
@testable import HubKit
@testable import HubModuleDMS
@testable import HubModuleInvoice

/// WP-FA1 (docs/KONZEPT-FREMDAUFTRAEGE.md): Fremdaufträge am Kundenauftrag, Statusfluss mit Verlauf (nur anhängen), Fälligkeits-Ampel, Zusammenfassung.
/// Nur synthetische Daten. Beträge nur als Dezimal-Strings, Zeitpunkte setzt die Datenbank-Uhr.
final class InvoiceForeignOrderTests: InvoicePaymentTestBase, @unchecked Sendable {

    private func path(_ s: Setup, _ rest: String = "") -> String { s.base + "/foreign-orders" + rest }

    /// Kontakt mit Rolle „Lieferant“ (oder ohne).
    private func supplier(_ s: Setup, name: String = "Druckerei Muster", isSupplier: Bool = true) async throws -> String {
        let r = try await call(app1, .POST, "api/v1/tenants/\(s.w.tenantA)/contacts", json: ["kind": "organization", "display_name": name, "is_supplier": isSupplier], token: s.token)
        XCTAssertEqual(r.status, .created, "\(r.json)")
        return r.json["id"] as? String ?? ""
    }

    /// Finaler Kundenauftrag (Auftragsbestätigung).
    private func finalOrder(_ s: Setup) async throws -> String {
        let id = try await draft(s, "300", kind: "order_confirmation")
        let f = try await finalize(s, id)
        XCTAssertEqual(f.status, .ok, "\(f.json)")
        return id
    }

    private func create(_ s: Setup, order: String, supplier: String, extra: [String: Any] = [:], via: Application? = nil, headers: [String: String] = [:], token: String? = nil) async throws -> Resp {
        var body: [String: Any] = ["document_id": order, "supplier_id": supplier, "what": "500 Flyer A5, 4/4-farbig"]
        for (k, v) in extra { body[k] = v }
        return try await call(via ?? app1, .POST, path(s), json: body, token: token ?? s.token, headers: headers)
    }

    private func make(_ s: Setup, extra: [String: Any] = [:]) async throws -> (id: String, order: String, supplier: String) {
        let order = try await finalOrder(s), sup = try await supplier(s)
        let r = try await create(s, order: order, supplier: sup, extra: extra)
        XCTAssertEqual(r.status, .created, "\(r.json)")
        return (r.json["id"] as? String ?? "", order, sup)
    }

    private func move(_ s: Setup, _ id: String, _ status: String, note: String? = nil, ifMatch: Int? = nil, via: Application? = nil, token: String? = nil) async throws -> Resp {
        var body: [String: Any] = ["status": status]
        if let note { body["note"] = note }
        return try await call(via ?? app1, .POST, path(s, "/\(id)/move"), json: body, token: token ?? s.token, headers: ifMatch.map { ["If-Match": "\($0)"] } ?? [:])
    }

    private func day(_ offset: Int) async throws -> String {
        try await scalar("SELECT (current_date + \(offset))::text AS v", as: String.self)
    }

    private func light(_ s: Setup, _ id: String) async throws -> String? {
        let r = try await call(app2, .GET, path(s, "/\(id)"), token: s.token)
        XCTAssertEqual(r.status, .ok, "\(r.json)")
        return r.json["due_light"] as? String
    }

    /// AK-FA1-1: Anlegen am finalen Kundenauftrag; Status `requested`, Revision 1, ein Verlaufseintrag; auf der anderen Instanz lesbar; Betrag als String.
    func testAKFA1_1_CreateAtOrderWithHistory() async throws {
        let s = try await setup()
        let order = try await finalOrder(s), sup = try await supplier(s)
        let r = try await create(s, order: order, supplier: sup, extra: ["promised_on": try await day(10), "cost": "123.40", "ordered_on": try await day(0)])
        XCTAssertEqual(r.status, .created, "\(r.json)")
        let id = try XCTUnwrap(r.json["id"] as? String)
        XCTAssertEqual(r.json["status"] as? String, "requested"); XCTAssertEqual(r.json["rev"] as? Int, 1)
        XCTAssertEqual(r.json["cost"] as? String, "123.40"); XCTAssertEqual(r.json["currency"] as? String, "EUR")
        XCTAssertEqual(r.json["document_id"] as? String, order); XCTAssertEqual(r.json["supplier_id"] as? String, sup)
        XCTAssertEqual(r.json["supplier_name"] as? String, "Druckerei Muster"); XCTAssertNotNil(r.json["document_number"])
        let got = try await call(app2, .GET, path(s, "/\(id)"), token: s.token)
        XCTAssertEqual(got.status, .ok, "\(got.json)")
        let events = try XCTUnwrap(got.json["events"] as? [[String: Any]])
        XCTAssertEqual(events.count, 1); XCTAssertEqual(events[0]["kind"] as? String, "created"); XCTAssertEqual(events[0]["to_status"] as? String, "requested")
        XCTAssertEqual(events[0]["source"] as? String, "manual"); XCTAssertNotNil(events[0]["at"]); XCTAssertNotNil(events[0]["actor"])
        let list = try await call(app2, .GET, path(s) + "?document_id=\(order)", token: s.token)
        XCTAssertEqual((list.json["items"] as? [[String: Any]])?.count, 1, "\(list.json)")
    }

    /// AK-FA1-2: Prüfungen: nur finaler Kundenauftrag (Auftragsbestätigung), nur Kontakt mit Lieferantenrolle, unbekannte Felder, ungültige Kosten/Daten. Nichts wird angelegt.
    func testAKFA1_2_Validation() async throws {
        let s = try await setup()
        let order = try await finalOrder(s), sup = try await supplier(s)
        let notSupplier = try await supplier(s, name: "Kunde ohne Rolle", isSupplier: false)
        let draftOrder = try await draft(s, "10", kind: "order_confirmation")
        let invoice = try await invoice(s)
        func code(_ r: Resp) -> String? { ((r.json["errors"] as? [[String: Any]])?.first?["code"]) as? String }
        let draftResult = try await create(s, order: draftOrder, supplier: sup)
        XCTAssertEqual(draftResult.status, .conflict, "\(draftResult.json)")
        let wrongKind = try await create(s, order: invoice, supplier: sup)
        XCTAssertEqual(wrongKind.status, .unprocessableEntity); XCTAssertEqual(code(wrongKind), "not_an_order")
        let noRole = try await create(s, order: order, supplier: notSupplier)
        XCTAssertEqual(noRole.status, .unprocessableEntity); XCTAssertEqual(code(noRole), "not_a_supplier")
        let missing = try await create(s, order: order, supplier: UUID().uuidString)
        XCTAssertEqual(missing.status, .unprocessableEntity); XCTAssertEqual(code(missing), "not_found")
        for (field, value) in [("cost", "-1"), ("cost", "12.345"), ("cost", "abc"), ("promised_on", "2026-02-30"), ("ordered_on", "morgen"), ("what", ""), ("currency", "eur"), ("status", "ordered"), ("extra", "x")] as [(String, String)] {
            let r = try await create(s, order: order, supplier: sup, extra: [field: value])
            XCTAssertEqual(r.status, .unprocessableEntity, "\(field)=\(value): \(r.json)")
        }
        let none = try await scalar("SELECT count(*)::int AS v FROM invoice_foreign_orders", as: Int.self)
        XCTAssertEqual(none, 0, "abgelehnte Anfragen legen nichts an")
    }

    /// AK-FA1-3: Statusregeln: vorwärts frei (auch überspringen), rückwärts und storniert nur mit Notiz, aus storniert nur nach „angefragt“ mit Notiz, kein Wechsel auf denselben Status.
    func testAKFA1_3_TransitionRules() async throws {
        let s = try await setup()
        let f = try await make(s)
        func code(_ r: Resp) -> String? { ((r.json["errors"] as? [[String: Any]])?.first?["code"]) as? String }
        let skip = try await move(s, f.id, "in_progress")
        XCTAssertEqual(skip.status, .ok, "\(skip.json)"); XCTAssertEqual(skip.json["status"] as? String, "in_progress"); XCTAssertEqual(skip.json["rev"] as? Int, 2)
        let same = try await move(s, f.id, "in_progress")
        XCTAssertEqual(same.status, .unprocessableEntity, "\(same.json)"); XCTAssertEqual(code(same), "same_status")
        let backNoNote = try await move(s, f.id, "ordered")
        XCTAssertEqual(backNoNote.status, .unprocessableEntity); XCTAssertEqual(code(backNoNote), "note_required")
        let blank = try await move(s, f.id, "ordered", note: "   ")
        XCTAssertEqual(blank.status, .unprocessableEntity)
        let back = try await move(s, f.id, "ordered", note: "Lieferant hat Datei zurückgewiesen")
        XCTAssertEqual(back.status, .ok, "\(back.json)")
        let cancelNoNote = try await move(s, f.id, "cancelled")
        XCTAssertEqual(cancelNoNote.status, .unprocessableEntity); XCTAssertEqual(code(cancelNoNote), "note_required")
        let cancel = try await move(s, f.id, "cancelled", note: "Kunde hat Auftrag zurückgezogen")
        XCTAssertEqual(cancel.status, .ok, "\(cancel.json)")
        let outOther = try await move(s, f.id, "ordered", note: "wieder aufnehmen")
        XCTAssertEqual(outOther.status, .unprocessableEntity); XCTAssertEqual(code(outOther), "invalid_transition")
        let outNoNote = try await move(s, f.id, "requested")
        XCTAssertEqual(outNoNote.status, .unprocessableEntity); XCTAssertEqual(code(outNoNote), "note_required")
        let reopen = try await move(s, f.id, "requested", note: "Auftrag doch wieder da")
        XCTAssertEqual(reopen.status, .ok, "\(reopen.json)")
        let unknown = try await move(s, f.id, "shipped")
        XCTAssertEqual(unknown.status, .unprocessableEntity)
        for status in ["delivered", "checked"] {
            let r = try await move(s, f.id, status)
            XCTAssertEqual(r.status, .ok, "\(r.json)")
        }
        let detail = try await call(app2, .GET, path(s, "/\(f.id)"), token: s.token)
        let events = try XCTUnwrap(detail.json["events"] as? [[String: Any]])
        XCTAssertEqual(events.compactMap { $0["to_status"] as? String }, ["requested", "in_progress", "ordered", "cancelled", "requested", "delivered", "checked"])
        XCTAssertEqual(events[2]["from_status"] as? String, "in_progress"); XCTAssertEqual(events[2]["note"] as? String, "Lieferant hat Datei zurückgewiesen")
        XCTAssertEqual(events[4]["from_status"] as? String, "cancelled")
    }

    /// AK-FA1-4: Revisionsprüfung: veraltetes `If-Match` ändert nichts (412); zwei gleichzeitige Änderungen mit derselben Revision: genau eine gelingt.
    func testAKFA1_4_RevisionAndConcurrency() async throws {
        let s = try await setup()
        let f = try await make(s)
        let stale = try await move(s, f.id, "ordered", ifMatch: 5)
        XCTAssertEqual(stale.status, .preconditionFailed, "\(stale.json)")
        let same = try await call(app1, .GET, path(s, "/\(f.id)"), token: s.token)
        XCTAssertEqual(same.json["status"] as? String, "requested"); XCTAssertEqual(same.json["rev"] as? Int, 1)
        let a = try await call(app1, .PATCH, path(s, "/\(f.id)"), json: ["what": "A"], token: s.token, headers: ["If-Match": "1"])
        XCTAssertEqual(a.status, .ok, "\(a.json)"); XCTAssertEqual(a.json["rev"] as? Int, 2)
        let race = try await call(app2, .PATCH, path(s, "/\(f.id)"), json: ["what": "B"], token: s.token, headers: ["If-Match": "1"])
        XCTAssertEqual(race.status, .preconditionFailed, "\(race.json)")
        async let x = move(s, f.id, "ordered", ifMatch: 2, via: app1)
        async let y = move(s, f.id, "in_progress", ifMatch: 2, via: app2)
        let results = try await [x, y].map(\.status.code).sorted()
        XCTAssertEqual(results, [200, 412], "genau eine der gleichzeitigen Änderungen gewinnt")
    }

    /// AK-FA1-5: Ändern (PATCH) von Beschreibung, Zusage, Kosten, Lieferant; schreibt einen Verlaufseintrag `updated` mit den geänderten Feldern; kein Status über PATCH.
    func testAKFA1_5_PatchWritesHistory() async throws {
        let s = try await setup()
        let f = try await make(s)
        let other = try await supplier(s, name: "Weberei Beispiel")
        let r = try await call(app1, .PATCH, path(s, "/\(f.id)"), json: ["promised_on": try await day(7), "cost": "99.90", "supplier_id": other], token: s.token)
        XCTAssertEqual(r.status, .ok, "\(r.json)"); XCTAssertEqual(r.json["cost"] as? String, "99.90"); XCTAssertEqual(r.json["supplier_name"] as? String, "Weberei Beispiel")
        XCTAssertEqual(r.json["rev"] as? Int, 2)
        let bad = try await call(app1, .PATCH, path(s, "/\(f.id)"), json: ["status": "ordered"], token: s.token)
        XCTAssertEqual(bad.status, .unprocessableEntity, "\(bad.json)")
        let clear = try await call(app1, .PATCH, path(s, "/\(f.id)"), json: ["promised_on": NSNull()], token: s.token)
        XCTAssertEqual(clear.status, .ok, "\(clear.json)"); XCTAssertTrue(clear.json["promised_on"] is NSNull)
        let detail = try await call(app2, .GET, path(s, "/\(f.id)"), token: s.token)
        let events = try XCTUnwrap(detail.json["events"] as? [[String: Any]])
        XCTAssertEqual(events.map { $0["kind"] as? String }, ["created", "updated", "updated"])
        XCTAssertEqual((events[1]["fields"] as? [String])?.sorted(), ["cost", "promised_on", "supplier_id"])
    }

    /// AK-FA1-6: Ampel: grün (mehr als 3 Tage), gelb (höchstens 3 Tage, auch heute), rot (überschritten), „Zusage fehlt“, keine Ampel bei erledigt/storniert; Schwelle je Mandant einstellbar.
    func testAKFA1_6_TrafficLight() async throws {
        let s = try await setup()
        let order = try await finalOrder(s), sup = try await supplier(s)
        func fo(_ promised: Int?) async throws -> String {
            var extra: [String: Any] = [:]
            if let promised { extra["promised_on"] = try await day(promised) }
            let r = try await create(s, order: order, supplier: sup, extra: extra)
            XCTAssertEqual(r.status, .created, "\(r.json)")
            return r.json["id"] as? String ?? ""
        }
        let green = try await fo(10), edge = try await fo(3), today = try await fo(0), late = try await fo(-1), none = try await fo(nil)
        let g = try await light(s, green), e = try await light(s, edge), t = try await light(s, today), l = try await light(s, late), n = try await light(s, none)
        XCTAssertEqual([g, e, t, l, n], ["green", "yellow", "yellow", "red", "missing"])
        let detail = try await call(app2, .GET, path(s, "/\(late)"), token: s.token)
        XCTAssertEqual(detail.json["days_left"] as? Int, -1)
        for status in ["delivered", "checked"] {
            let r = try await move(s, late, status)
            XCTAssertEqual(r.status, .ok, "\(r.json)")
            let lightDone = try await light(s, late)
            XCTAssertEqual(lightDone, "none", "erledigte Karten haben keine Ampel")
        }
        let cancelled = try await move(s, none, "cancelled", note: "storniert")
        XCTAssertEqual(cancelled.status, .ok); let lightCancelled = try await light(s, none)
        XCTAssertEqual(lightCancelled, "none")
        let settings = try await call(app1, .PUT, s.base + "/settings", json: ["sender_name": "Muster GmbH", "currency": "EUR", "foreign_order_warn_days": 12], token: s.token)
        XCTAssertEqual(settings.status, .ok, "\(settings.json)"); XCTAssertEqual(settings.json["foreign_order_warn_days"] as? Int, 12)
        let greenNow = try await light(s, green)
        XCTAssertEqual(greenNow, "yellow", "Schwelle 12 Tage: Zusage in 10 Tagen ist gelb")
        let tooLarge = try await call(app1, .PUT, s.base + "/settings", json: ["sender_name": "Muster GmbH", "foreign_order_warn_days": 61], token: s.token)
        XCTAssertEqual(tooLarge.status, .unprocessableEntity, "\(tooLarge.json)")
    }

    /// AK-FA1-7: Zusammenfassung (Dashboard) und Filter: offene, überfällige, bald fällige; erledigte zählen nicht; Filter nach Status, Lieferant, überfällig.
    func testAKFA1_7_SummaryAndFilters() async throws {
        let s = try await setup()
        let order = try await finalOrder(s), sup = try await supplier(s), sup2 = try await supplier(s, name: "Zweite Firma")
        func fo(_ promised: Int?, supplier: String) async throws -> String {
            var extra: [String: Any] = [:]
            if let promised { extra["promised_on"] = try await day(promised) }
            let r = try await create(s, order: order, supplier: supplier, extra: extra)
            XCTAssertEqual(r.status, .created, "\(r.json)")
            return r.json["id"] as? String ?? ""
        }
        let late = try await fo(-2, supplier: sup), soon = try await fo(2, supplier: sup), later = try await fo(20, supplier: sup2), done = try await fo(-5, supplier: sup2)
        _ = try await move(s, done, "delivered")
        _ = try await move(s, later, "ordered")
        let summary = try await call(app2, .GET, path(s, "/summary"), token: s.token)
        XCTAssertEqual(summary.status, .ok, "\(summary.json)")
        XCTAssertEqual(summary.json["open"] as? Int, 3); XCTAssertEqual(summary.json["overdue"] as? Int, 1); XCTAssertEqual(summary.json["due_soon"] as? Int, 1)
        let by = try XCTUnwrap(summary.json["by_status"] as? [String: Int])
        XCTAssertEqual(by["requested"], 2); XCTAssertEqual(by["ordered"], 1); XCTAssertEqual(by["delivered"], 1); XCTAssertEqual(by["in_progress"], 0)
        func ids(_ query: String) async throws -> Set<String> {
            let r = try await call(app2, .GET, path(s) + query, token: s.token)
            XCTAssertEqual(r.status, .ok, "\(query): \(r.json)")
            return Set((r.json["items"] as? [[String: Any]] ?? []).compactMap { $0["id"] as? String })
        }
        let overdue = try await ids("?overdue=true"), bySupplier = try await ids("?supplier_id=\(sup2)"), byStatus = try await ids("?status=ordered")
        XCTAssertEqual(overdue, [late]); XCTAssertEqual(bySupplier, [later, done]); XCTAssertEqual(byStatus, [later]); _ = soon
        let bad = try await call(app2, .GET, path(s) + "?status=shipped", token: s.token)
        XCTAssertEqual(bad.status, .unprocessableEntity)
    }

    /// AK-FA1-8: Mandantentrennung: ein anderer Mandant sieht, ändert und verschiebt nichts (404) und kann weder fremden Auftrag noch fremden Lieferanten verwenden.
    func testAKFA1_8_TenantIsolation() async throws {
        let s = try await setup()
        let f = try await make(s)
        let tenantB = (try await call(app1, .POST, "api/v1/tenants", json: ["name": "Zweiter Mandant"], token: s.w.alice.token)).json["id"] as! String
        let carol = try await addUser("owner", handle: "carol", tenant: tenantB, by: s.w.alice)
        try await setModule(tenantB, true, by: carol)
        let b = "api/v1/tenants/\(tenantB)/invoice/foreign-orders"
        let list = try await call(app2, .GET, b, token: carol.token)
        XCTAssertEqual(list.status, .ok); XCTAssertEqual((list.json["items"] as? [Any])?.count, 0)
        for (method, suffix, body) in [(HTTPMethod.GET, "/\(f.id)", nil), (.PATCH, "/\(f.id)", ["what": "x"]), (.POST, "/\(f.id)/move", ["status": "ordered"])] as [(HTTPMethod, String, [String: Any]?)] {
            let r = try await call(app2, method, b + suffix, json: body, token: carol.token)
            XCTAssertEqual(r.status, .notFound, "\(method) \(suffix): \(r.json)")
        }
        let summary = try await call(app2, .GET, b + "/summary", token: carol.token)
        XCTAssertEqual(summary.json["open"] as? Int, 0)
        let crossOrder = try await call(app1, .POST, b, json: ["document_id": f.order, "supplier_id": f.supplier, "what": "x"], token: carol.token)
        XCTAssertEqual(crossOrder.status, .unprocessableEntity, "fremder Auftrag/Lieferant: \(crossOrder.json)")
        let unchanged = try await call(app1, .GET, path(s, "/\(f.id)"), token: s.token)
        XCTAssertEqual(unchanged.json["status"] as? String, "requested"); XCTAssertEqual(unchanged.json["rev"] as? Int, 1)
    }

    /// AK-FA1-9: Rechte: Lesen für Buchhaltung, Mitglied, Steuerberater; Schreiben nur Buchhaltung, Mitglied und Owner; Steuerberater bekommt 403 ohne Nebenwirkung.
    func testAKFA1_9_Permissions() async throws {
        let s = try await setup()
        let f = try await make(s)
        let advisor = try await addUser("tax_advisor", handle: "berta", tenant: s.w.tenantA, by: s.w.alice)
        let member = try await addUser("member", handle: "max", tenant: s.w.tenantA, by: s.w.alice)
        let read = try await call(app2, .GET, path(s), token: advisor.token)
        XCTAssertEqual(read.status, .ok)
        let write = try await create(s, order: f.order, supplier: f.supplier, token: advisor.token)
        XCTAssertEqual(write.status, .forbidden, "\(write.json)")
        let moved = try await move(s, f.id, "ordered", token: advisor.token)
        XCTAssertEqual(moved.status, .forbidden, "\(moved.json)")
        let patched = try await call(app1, .PATCH, path(s, "/\(f.id)"), json: ["what": "x"], token: advisor.token)
        XCTAssertEqual(patched.status, .forbidden)
        let memberMove = try await move(s, f.id, "ordered", token: member.token)
        XCTAssertEqual(memberMove.status, .ok, "\(memberMove.json)")
        let after = try await call(app1, .GET, path(s, "/\(f.id)"), token: s.token)
        XCTAssertEqual(after.json["rev"] as? Int, 2); XCTAssertEqual((after.json["events"] as? [Any])?.count, 2)
    }

    /// AK-FA1-10: Verlauf ist nur anhängend (Datenbank verweigert Ändern und Löschen); Idempotency-Key beim Anlegen liefert dieselbe Antwort über beide Instanzen.
    func testAKFA1_10_AppendOnlyAndIdempotency() async throws {
        let s = try await setup()
        let order = try await finalOrder(s), sup = try await supplier(s)
        let key = ["Idempotency-Key": "fa1-\(UUID().uuidString)"]
        let first = try await create(s, order: order, supplier: sup, via: app1, headers: key)
        let again = try await create(s, order: order, supplier: sup, via: app2, headers: key)
        XCTAssertEqual(first.status, .created); XCTAssertEqual(again.status, .created)
        XCTAssertEqual(first.json["id"] as? String, again.json["id"] as? String)
        let n = try await scalar("SELECT count(*)::int AS v FROM invoice_foreign_orders", as: Int.self)
        XCTAssertEqual(n, 1)
        let id = try XCTUnwrap(first.json["id"] as? String)
        do { try await db.raw(SQLQueryString("UPDATE invoice_foreign_order_events SET note = 'x' WHERE foreign_order_id = '\(id)'")).run(); XCTFail("Verlauf änderbar") } catch {}
        do { try await db.raw(SQLQueryString("DELETE FROM invoice_foreign_order_events WHERE foreign_order_id = '\(id)'")).run(); XCTFail("Verlauf löschbar") } catch {}
        do { try await db.raw(SQLQueryString("DELETE FROM invoice_documents WHERE id = '\(order)'")).run(); XCTFail("Auftrag mit Fremdauftrag löschbar") } catch {}
        let events = try await scalar("SELECT count(*)::int AS v FROM invoice_foreign_order_events", as: Int.self)
        XCTAssertEqual(events, 1)
    }
}
