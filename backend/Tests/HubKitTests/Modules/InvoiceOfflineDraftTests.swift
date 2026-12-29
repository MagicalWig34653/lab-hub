import XCTVapor
import Fluent
import SQLKit
@testable import HubCore
@testable import HubKit
@testable import HubModuleDMS
@testable import HubModuleInvoice

/// WP-R4c (Teil 2), AK-R4c-3: Offline vorgemerkte Entwürfe der App werden später abgeglichen. Die App vergibt eine `client_ref` je Entwurf; der Hub legt ihn genau einmal an
/// (auch bei Wiederholung mit neuem Idempotenzschlüssel, nach Verbindungsabbruch oder über beide Instanzen). Die Nummer kommt erst beim Online-Finalisieren vom Hub.
/// Nur synthetische Daten.
final class InvoiceOfflineDraftTests: InvoicePaymentTestBase, @unchecked Sendable {

    private func create(_ s: Setup, ref: String?, gross: String = "100", via: Application? = nil, key: String? = nil, token: String? = nil, base: String? = nil) async throws -> Resp {
        var body: [String: Any] = ["document_type_id": s.types["invoice"]!, "contact_id": s.contact, "issue_date": "2026-11-23", "delivery_date": "2026-11-23", "currency": "EUR",
                                   "lines": [["kind": "item", "description": "Offline erfasst", "quantity": "1", "unit_price": gross, "tax_rate": "0"]]]
        if let ref { body["client_ref"] = ref }
        return try await call(via ?? app1, .POST, base ?? s.docs, json: body, token: token ?? s.token, headers: key.map { ["Idempotency-Key": $0] } ?? [:])
    }

    private func documents(_ ref: String) async throws -> Int64 { try await count("invoice_documents", where: "client_ref = '\(ref)'") }

    /// Ein Entwurf mit `client_ref` entsteht genau einmal: Wiederholung mit gleichem oder neuem Schlüssel, nach Abbruch und gleichzeitig über zwei Instanzen.
    func testAKR4c3_OfflineDraftIsCreatedExactlyOnce() async throws {
        let s = try await setup()
        let first = try await create(s, ref: "ofl-1", key: "k-1")
        XCTAssertEqual(first.status, .created, "\(first.json)")
        let id = try XCTUnwrap(first.json["id"] as? String)
        XCTAssertEqual(first.json["client_ref"] as? String, "ofl-1"); XCTAssertEqual(first.json["status"] as? String, "draft"); XCTAssertTrue(first.json["number"] is NSNull)
        // gleiche Wiederholung, neuer Schlüssel, ohne Schlüssel, andere Instanz, geänderter Inhalt: immer derselbe Entwurf
        for (via, key, gross) in [(app1, "k-1", "100"), (app1, "k-2", "100"), (app2, nil, "100"), (app2, "k-3", "999")] as [(Application, String?, String)] {
            let again = try await create(s, ref: "ofl-1", gross: gross, via: via, key: key)
            XCTAssertTrue([.ok, .created].contains(again.status), "\(again.json)")
            XCTAssertEqual(again.json["id"] as? String, id)
        }
        try await aEq(try await documents("ofl-1"), 1)
        // gleichzeitige Wiederholungen
        let rs = try await parallel(8) { i in try await self.create(s, ref: "ofl-2", via: i % 2 == 0 ? self.app1 : self.app2) }
        XCTAssertEqual(Set(rs.compactMap { $0.json["id"] as? String }).count, 1, "\(rs.map(\.json))")
        XCTAssertTrue(rs.allSatisfy { [.ok, .created].contains($0.status) }, "\(rs.map(\.status))")
        try await aEq(try await documents("ofl-2"), 1)
        // ohne `client_ref` bleibt jeder Aufruf ein neuer Entwurf
        let a = try await create(s, ref: nil), b = try await create(s, ref: nil)
        XCTAssertNotEqual(a.json["id"] as? String, b.json["id"] as? String); XCTAssertTrue(a.json["client_ref"] is NSNull)
    }

    /// Die Nummer vergibt allein der Hub beim Finalisieren, in der Reihenfolge des Finalisierens; Entwürfe tragen keine Nummer und reservieren keine.
    func testAKR4c3_NumberComesFromTheHubWhenFinalizingOnline() async throws {
        let s = try await setup()
        let one = try await create(s, ref: "ofl-a"), two = try await create(s, ref: "ofl-b"), three = try await create(s, ref: "ofl-c")
        for r in [one, two, three] { XCTAssertTrue(r.json["number"] is NSNull); XCTAssertTrue(r.json["counter_value"] is NSNull) }
        let c = try XCTUnwrap(three.json["id"] as? String), a = try XCTUnwrap(one.json["id"] as? String), b = try XCTUnwrap(two.json["id"] as? String)
        let f3 = try await finalize(s, c)
        XCTAssertEqual(f3.status, .ok, "\(f3.json)"); XCTAssertEqual(f3.json["number"] as? String, "RE-0001")
        let f1 = try await finalize(s, a, via: app2)
        XCTAssertEqual(f1.json["number"] as? String, "RE-0002")
        let still = try await call(app1, .GET, s.docs + "/\(b)", token: s.token)
        XCTAssertTrue(still.json["number"] is NSNull); XCTAssertEqual(still.json["status"] as? String, "draft")
        // Eine spätere Wiederholung der Anlage liefert den finalen Beleg samt Hub-Nummer und legt keinen zweiten an.
        let replay = try await create(s, ref: "ofl-c", via: app2)
        XCTAssertEqual(replay.json["id"] as? String, c); XCTAssertEqual(replay.json["number"] as? String, "RE-0001"); XCTAssertEqual(replay.json["status"] as? String, "final")
        try await aEq(try await documents("ofl-c"), 1)
        // Der Feed liefert `client_ref` zusammen mit der Hub-ID und der Nummer, damit die App den Entwurf zuordnen kann.
        let feed = try await call(app1, .GET, s.base + "/sync/changes?kinds=document", token: s.token)
        let byRef = Dictionary(uniqueKeysWithValues: items(feed).compactMap { i -> (String, [String: Any])? in
            guard let d = i["data"] as? [String: Any], let ref = d["client_ref"] as? String else { return nil }
            return (ref, d)
        })
        XCTAssertEqual(Set(byRef.keys), Set(["ofl-a", "ofl-b", "ofl-c"]))
        XCTAssertEqual(byRef["ofl-c"]?["number"] as? String, "RE-0001"); XCTAssertEqual(byRef["ofl-a"]?["number"] as? String, "RE-0002"); XCTAssertTrue(byRef["ofl-b"]?["number"] is NSNull)
    }

    /// `client_ref` ist je Mandant eindeutig und nachträglich nicht änderbar; ungültige Werte werden abgelehnt.
    func testAKR4c3_ClientRefRulesAndTenantSeparation() async throws {
        let s = try await setup()
        let made = try await create(s, ref: "ofl-x")
        let id = try XCTUnwrap(made.json["id"] as? String)
        let change = try await call(app1, .PATCH, s.docs + "/\(id)", json: ["client_ref": "other"], token: s.token)
        XCTAssertEqual(change.status, .unprocessableEntity, "\(change.json)")
        for bad in ["", String(repeating: "x", count: 101)] {
            let r = try await create(s, ref: bad)
            XCTAssertEqual(r.status, .unprocessableEntity, "\(r.json)")
        }
        // gleicher Wert in einem anderen Mandanten ist ein anderer Beleg
        let second = try await call(app1, .POST, "api/v1/tenants", json: ["name": "Zweiter Mandant"], token: s.token)
        let tenantB = try XCTUnwrap(second.json["id"] as? String)
        try await setModule(tenantB, true, by: s.w.alice)
        let put = try await call(app1, .PUT, base(tenantB) + "/settings", json: ["sender_name": "B GmbH", "city": "Stadt", "currency": "EUR"], token: s.token)
        XCTAssertEqual(put.status, .ok, "\(put.json)")
        let ser = try await series(World(alice: s.w.alice, tenantA: tenantB), code: "re", format: "RE-{N:4}")
        let type = try await call(app1, .POST, base(tenantB) + "/document-types", json: ["code": "invoice", "name": "invoice", "kind": "invoice", "default_series_id": ser.json["id"] as? String ?? ""], token: s.token)
        let typeB = try XCTUnwrap(type.json["id"] as? String)
        let inB = try await call(app1, .POST, base(tenantB) + "/documents", json: ["document_type_id": typeB, "issue_date": "2026-11-23", "client_ref": "ofl-x"], token: s.token)
        XCTAssertEqual(inB.status, .created, "\(inB.json)")
        XCTAssertNotEqual(inB.json["id"] as? String, id)
        try await aEq(try await documents("ofl-x"), 2)
    }

    /// Migration `invoice_038_client_ref` ist rückbaubar und wieder anwendbar.
    func testAKR4c3_MigrationRevertAndReapply() async throws {
        let s = try await setup()
        _ = try await create(s, ref: "ofl-m")
        let m = try XCTUnwrap(InvoiceModule().migrations.first { $0.name == "invoice_038_client_ref" } as? any AsyncMigration), database = app1.db(.psql)
        try await m.revert(on: database)
        try await aEq(try await count("information_schema.columns", where: "table_name = 'invoice_documents' AND column_name = 'client_ref'"), 0)
        try await m.prepare(on: database)
        try await aEq(try await count("information_schema.columns", where: "table_name = 'invoice_documents' AND column_name = 'client_ref'"), 1)
    }
}
