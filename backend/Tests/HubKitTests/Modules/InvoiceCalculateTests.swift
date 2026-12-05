import XCTVapor
@testable import HubCore
@testable import HubKit
@testable import HubModuleInvoice

/// WP-F6b: Live-Summenvorschau des Belegeditors. `POST documents/{id}/calculate` rechnet den Entwurf mit den noch nicht gespeicherten Positionen
/// genau so wie Speichern und Finalisieren, schreibt aber nichts. Nur synthetische Daten.
final class InvoiceCalculateTests: InvoicePaymentTestBase, @unchecked Sendable {

    private let lines: [[String: Any]] = [
        ["kind": "item", "description": "Beratung", "quantity": "3", "unit_price": "49.99", "tax_rate": "19", "discount_kind": "percent", "discount_value": "5"],
        ["kind": "text", "description": "Hinweis"],
        ["kind": "item", "description": "Material", "quantity": "2.5", "unit_price": "12.5", "tax_rate": "7"]]

    private func totals(_ json: [String: Any]) -> String {
        let keys = ["net_total", "tax_total", "gross_total", "discount_total"].map { "\($0)=\(json[$0] as? String ?? "-")" }
        let rates = ((json["tax_totals"] as? [[String: Any]]) ?? []).map { r in ["rate", "net", "tax", "gross"].map { r[$0] as? String ?? "-" }.joined(separator: "/") }
        return (keys + rates).joined(separator: " ")
    }

    /// AK-F6b-1: Die Vorschau liefert genau die Summen, die Speichern und Finalisieren danach liefern (Belegrabatt und Zusatzkosten aus dem
    /// gespeicherten Entwurf), und ändert den Entwurf nicht.
    func testAKF6b_1_CalculateMatchesSaveAndFinalizeWithoutWriting() async throws {
        let s = try await setup()
        let id = try await draft(s, "100", kind: "invoice", extra: ["discount_percent": "10", "charges": [["description": "Versand", "tax_rate": "19", "amount": "5.90"]]])
        let before = try await call(app1, .GET, s.docs + "/\(id)", token: s.token)

        let preview = try await call(app2, .POST, s.docs + "/\(id)/calculate", json: ["lines": lines], token: s.token)
        XCTAssertEqual(preview.status, .ok, "\(preview.json)")
        XCTAssertEqual(preview.json["currency"] as? String, "EUR")
        XCTAssertEqual((preview.json["tax_totals"] as? [[String: Any]])?.count, 2)

        let after = try await call(app1, .GET, s.docs + "/\(id)", token: s.token)
        XCTAssertEqual(totals(after.json), totals(before.json), "Vorschau schreibt nichts")
        XCTAssertEqual(after.json["rev"] as? Int, before.json["rev"] as? Int)
        XCTAssertEqual((after.json["lines"] as? [[String: Any]])?.count, 1)

        // ohne `lines` gelten die gespeicherten Positionen
        let stored = try await call(app1, .POST, s.docs + "/\(id)/calculate", json: [String: Any](), token: s.token)
        XCTAssertEqual(totals(stored.json), totals(before.json))

        let saved = try await call(app1, .PATCH, s.docs + "/\(id)", json: ["lines": lines], token: s.token)
        XCTAssertEqual(saved.status, .ok, "\(saved.json)")
        XCTAssertEqual(totals(preview.json), totals(saved.json))
        let final = try await finalize(s, id)
        XCTAssertEqual(final.status, .ok, "\(final.json)")
        XCTAssertEqual(totals(preview.json), totals(final.json))
    }

    /// AK-F6b-2: Gleiche Prüfung wie beim Speichern (422 mit Feld), nur Entwürfe (409), fremder Beleg 404, nur Positionen als Eingabe.
    func testAKF6b_2_CalculateValidatesAndOnlyForDrafts() async throws {
        let s = try await setup()
        let id = try await draft(s, "100", kind: "invoice")
        let bad = try await call(app1, .POST, s.docs + "/\(id)/calculate", json: ["lines": [["kind": "item", "description": "x", "quantity": "1", "tax_rate": "19"]]], token: s.token)
        XCTAssertEqual(bad.status, .unprocessableEntity, "\(bad.json)")
        XCTAssertTrue("\(bad.json)".contains("lines.0.unit_price"), "\(bad.json)")
        let unknown = try await call(app1, .POST, s.docs + "/\(id)/calculate", json: ["net_total": "1"], token: s.token)
        XCTAssertEqual(unknown.status, .unprocessableEntity)
        let missing = try await call(app1, .POST, s.docs + "/\(UUID().uuidString)/calculate", json: [String: Any](), token: s.token)
        XCTAssertEqual(missing.status, .notFound)
        let anonymous = try await call(app1, .POST, s.docs + "/\(id)/calculate", json: [String: Any]())
        XCTAssertEqual(anonymous.status, .unauthorized)
        try await finalize(s, id)
        let final = try await call(app1, .POST, s.docs + "/\(id)/calculate", json: [String: Any](), token: s.token)
        XCTAssertEqual(final.status, .conflict); XCTAssertEqual(final.problemCode, "document_final_immutable")
    }
}
