import XCTVapor
import Fluent
import SQLKit
@testable import HubCore
@testable import HubKit
@testable import HubModuleDMS
@testable import HubModuleInvoice

/// WP-R2b: Auftrag (Auftragsbestätigung) ohne vorheriges Angebot. Der Beleg wird direkt angelegt, hat eine eigene Nummernserie und einen abgeleiteten
/// Statusfluss (`order_state`: offen, geliefert, abgerechnet) samt Herkunft (`order_origin`: direct oder quote). Der Weg über das Angebot bleibt. Nur synthetische Daten.
final class InvoiceOrderTests: InvoicePaymentTestBase, @unchecked Sendable {

    private func order(_ s: Setup, _ id: String, via: Application? = nil) async throws -> (state: String?, origin: String?) {
        let r = try await call(via ?? app2, .GET, s.docs + "/\(id)", token: s.token)
        XCTAssertEqual(r.status, .ok, "\(r.json)")
        return (r.json["order_state"] as? String, r.json["order_origin"] as? String)
    }

    /// AK-R2b-1: Direkter Auftrag: Entwurf ohne Angebot, eigene Nummer (AB-0001, unabhängig vom Angebotszähler), Herkunft `direct`, Zustand `open`.
    func testAKR2b_1_DirectOrderHasOwnSeriesAndState() async throws {
        let s = try await setup()
        let id = try await draft(s, "300", kind: "order_confirmation", extra: ["delivery_date": "2026-12-15"])
        let draftState = try await order(s, id)
        XCTAssertEqual(draftState.origin, "direct"); XCTAssertNil(draftState.state, "Entwurf hat noch keinen Zustand")
        let f = try await finalize(s, id)
        XCTAssertEqual(f.status, .ok, "\(f.json)"); XCTAssertEqual(f.json["number"] as? String, "AB-0001")
        XCTAssertEqual(f.json["order_state"] as? String, "open"); XCTAssertEqual(f.json["order_origin"] as? String, "direct")
        let q = try await draft(s, "10", kind: "quote")
        let fq = try await finalize(s, q)
        XCTAssertEqual(fq.json["number"] as? String, "AN-0001", "Angebotsserie unabhängig vom Auftrag")
        let second = try await draft(s, "20", kind: "order_confirmation")
        let f2 = try await finalize(s, second, via: app2)
        XCTAssertEqual(f2.json["number"] as? String, "AB-0002")
        let o = try await order(s, id, via: app1)
        XCTAssertEqual(o.state, "open"); XCTAssertEqual(o.origin, "direct")
    }

    /// AK-R2b-2: Lieferschein und Rechnung entstehen aus dem direkten Auftrag; der Zustand folgt den FINALEN Folgebelegen.
    func testAKR2b_2_StateFollowsFinalDocuments() async throws {
        let s = try await setup()
        let id = try await draft(s, "300", kind: "order_confirmation")
        try await finalize(s, id)
        let note = try await convert(s, id, to: "delivery_note")
        XCTAssertEqual(note.status, .created, "\(note.json)")
        let noteID = note.json["id"] as? String ?? ""
        try await aEq(try await order(s, id).state, "open", "Entwurf eines Lieferscheins ändert nichts")
        try await finalize(s, noteID)
        try await aEq(try await order(s, id).state, "delivered")
        let inv = try await convert(s, id, to: "invoice")
        XCTAssertEqual(inv.status, .created, "\(inv.json)")
        let invID = inv.json["id"] as? String ?? ""
        try await aEq(try await order(s, id).state, "delivered", "Rechnungsentwurf ändert nichts")
        try await finalize(s, invID)
        try await aEq(try await order(s, id).state, "invoiced")
        // Liste trägt dieselben Felder
        let list = items(try await call(app2, .GET, s.docs + "?kind=order_confirmation", token: s.token))
        XCTAssertEqual(list.count, 1); XCTAssertEqual(list.first?["order_state"] as? String, "invoiced"); XCTAssertEqual(list.first?["order_origin"] as? String, "direct")
        // andere Belegarten tragen keinen Auftragszustand
        let invoiceDoc = try await call(app1, .GET, s.docs + "/\(invID)", token: s.token)
        XCTAssertTrue(invoiceDoc.json["order_state"] == nil || invoiceDoc.json["order_state"] is NSNull)
        XCTAssertTrue(invoiceDoc.json["order_origin"] == nil || invoiceDoc.json["order_origin"] is NSNull)
    }

    /// AK-R2b-3: Der Weg über das Angebot bleibt: Auftrag aus Angebot hat Herkunft `quote`, dieselbe Nummernserie und denselben Zustandsfluss.
    func testAKR2b_3_QuotePathStillWorks() async throws {
        let s = try await setup()
        let quote = try await draft(s, "250", kind: "quote")
        try await finalize(s, quote)
        let ab = (try await convert(s, quote, to: "order_confirmation")).json["id"] as? String ?? ""
        try await aEq(try await order(s, ab).origin, "quote")
        let f = try await finalize(s, ab)
        XCTAssertEqual(f.json["number"] as? String, "AB-0001"); XCTAssertEqual(f.json["order_state"] as? String, "open")
        let direct = try await draft(s, "5", kind: "order_confirmation")
        try await aEq(try await order(s, direct).origin, "direct")
        let inv = (try await convert(s, ab, to: "invoice")).json["id"] as? String ?? ""
        try await finalize(s, inv)
        try await aEq(try await order(s, ab).state, "invoiced")
        // Rechnung direkt aus einem Auftrag ohne Lieferschein ist erlaubt; Rückwärts nicht
        assertField(try await convert(s, ab, to: "quote"), "document_type_id", "conversion_not_allowed")
    }

    /// AK-R2b-4: Auch der Weg Auftrag → Lieferschein → Rechnung führt zu `invoiced`, sobald die Rechnung final ist; fremde Aufträge bleiben unberührt.
    func testAKR2b_4_InvoiceViaDeliveryNote() async throws {
        let s = try await setup()
        let id = try await draft(s, "80", kind: "order_confirmation"), other = try await draft(s, "90", kind: "order_confirmation")
        try await finalize(s, id); try await finalize(s, other)
        let note = (try await convert(s, id, to: "delivery_note")).json["id"] as? String ?? ""
        try await finalize(s, note)
        let inv = (try await convert(s, note, to: "invoice")).json["id"] as? String ?? ""
        try await aEq(try await order(s, id).state, "delivered")
        try await finalize(s, inv)
        try await aEq(try await order(s, id).state, "invoiced")
        try await aEq(try await order(s, other).state, "open")
    }
}
