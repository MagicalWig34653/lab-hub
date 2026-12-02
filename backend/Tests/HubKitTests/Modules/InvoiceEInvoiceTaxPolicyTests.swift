import XCTest
@testable import HubModuleInvoice

/// F-40 (WP-R5, Einschätzung „Opus als Steuerberater“ vom 02.12.2026, docs/EINVOICE-STEUERKATEGORIEN.md): Die Standardrichtlinie setzt Belege nach § 19 UStG auf Kategorie E mit Hinweistext
/// (kein O, kein Befreiungscode); 0-%-Positionen der Regelbesteuerung bleiben ohne E-Rechnung, bis es eine Fallauswahl je Position gibt. Die Einschätzung ist keine Steuerberatung im Rechtssinn und
/// vor dem Produktivbetrieb zu bestätigen. Nur erfundene Daten.
final class InvoiceEInvoiceTaxPolicyTests: XCTestCase {
    typealias F = EInvoiceFixtures
    private let reason = "Steuerfrei nach § 19 Abs. 1 UStG (Kleinunternehmerregelung)"

    private func small(rate: String = "0") -> [String: Any] {
        F.document(lines: [F.item("Beratung", quantity: "2", price: "40", rate: rate)]) { $0["tax_regime"] = "small_business" }
    }

    /// Ohne ausdrückliche Richtlinie (Produktstandard) entsteht für § 19 eine E-Rechnung mit Kategorie E, Satz 0 und dem Hinweistext in BT-120, ohne BT-121.
    func testF40_1_smallBusinessIsCategoryEWithTheNoteByDefault() throws {
        for profile in InvoiceEInvoiceProfile.allCases {
            let out = InvoiceEInvoice.build(try F.json(small()), profile: profile)
            let data = try XCTUnwrap(out.data, "keine E-Rechnung: \(out.issues)")
            let text = String(decoding: data, as: UTF8.self)
            XCTAssertTrue(text.contains("<ram:CategoryCode>E</ram:CategoryCode>"), "\(profile)")
            XCTAssertTrue(text.contains("<ram:ExemptionReason>\(reason)</ram:ExemptionReason>"), "\(profile)")
            XCTAssertFalse(text.contains("<ram:CategoryCode>O</ram:CategoryCode>"), "\(profile)")
            XCTAssertFalse(text.contains("ExemptionReasonCode"), "es gibt keinen passenden VATEX-Code")
            XCTAssertTrue(text.contains("<ram:RateApplicablePercent>0</ram:RateApplicablePercent>"), "\(profile)")
        }
    }

    /// Ein Beleg mit Steuerausweis bleibt für Kleinunternehmer abgelehnt (§ 14c UStG).
    func testF40_2_smallBusinessWithTaxIsStillRefused() throws {
        let doc = F.document(lines: [F.item("A", quantity: "1", price: "100", rate: "19")]) { $0["tax_regime"] = "small_business" }
        XCTAssertEqual(InvoiceEInvoice.build(try F.json(doc), profile: .en16931).issues, [.init(field: "tax_regime", code: "small_business_with_tax")])
    }

    /// 0 % in der Regelbesteuerung ist kein Fall, sondern Folge eines Falls: ohne Fallauswahl keine E-Rechnung, und die gesperrten Fälle (K, G, O, Z) werden nie geraten.
    func testF40_3_zeroRateWithoutACaseStaysWithoutXML() throws {
        let zero = F.document(lines: [F.item("Durchlaufend", quantity: "1", price: "10", rate: "0")])
        XCTAssertEqual(InvoiceEInvoice.build(try F.json(zero), profile: .en16931).issues, [.init(field: "tax_rate", code: "tax_category_undecided")])
        XCTAssertNotNil(InvoiceEInvoice.build(try F.json(F.document(lines: [F.item("A", quantity: "1", price: "100", rate: "19")])), profile: .en16931).data)
    }
}
