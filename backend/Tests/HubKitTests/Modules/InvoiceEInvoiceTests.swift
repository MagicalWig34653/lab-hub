import XCTest
import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif
@testable import HubCore
@testable import HubKit
@testable import HubModuleInvoice

// WP-R5: E-Rechnung (CII) aus dem finalen Beleg. Ohne Datenbank und ohne Werkzeuge; nur synthetische Daten (erfundene Parteien, Muster-IBAN).
// `LH_EINVOICE_OUT` schreibt die erzeugten Beispiele für den KoSIT-Validator (`scripts/einvoice-validate.sh`, F-26: nur CI-/Testwerkzeug).

/// Kleiner Baum über `XMLParser`: Namen mit Präfix, wie im Dokument.
final class XMLTree: NSObject, XMLParserDelegate {
    final class Node {
        let name: String
        let attributes: [String: String]
        var text = ""
        var children: [Node] = []
        init(_ name: String, _ attributes: [String: String]) { self.name = name; self.attributes = attributes }
        /// Pfad aus lokalen Namen (ohne Präfix), z. B. `SellerTradeParty/Name`.
        func all(_ path: String) -> [Node] {
            path.split(separator: "/").reduce([self]) { nodes, part in nodes.flatMap { $0.children.filter { $0.local == part } } }
        }
        var local: Substring { name.split(separator: ":").last ?? "" }
        func first(_ path: String) -> Node? { all(path).first }
        func value(_ path: String) -> String? { first(path)?.text }
    }

    private var stack: [Node] = [Node("#document", [:])]

    static func parse(_ data: Data, file: StaticString = #filePath, line: UInt = #line) throws -> Node {
        let tree = XMLTree(), parser = XMLParser(data: data)
        parser.delegate = tree
        let ok = parser.parse()
        XCTAssertTrue(ok, "XML nicht wohlgeformt: \(String(describing: parser.parserError))", file: file, line: line)
        return try XCTUnwrap(tree.stack.first?.children.first, file: file, line: line)
    }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String] = [:]) {
        let node = Node(name, attributes)
        stack.last?.children.append(node)
        stack.append(node)
    }
    func parser(_ parser: XMLParser, foundCharacters string: String) { stack.last?.text += string }
    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        if let node = stack.popLast(), !node.children.isEmpty { node.text = "" }
    }
}

/// Erfundene, vollständige Belege (Form wie `InvoiceDocuments.fetch`).
enum EInvoiceFixtures {
    static var sender: [String: Any] { [
        "sender_name": "Beispiel Werkstatt GmbH", "street": "Musterweg 1", "postal_code": "00000", "city": "Musterstadt", "country": "DE",
        "tax_number": "000/000/00000", "vat_id": "DE000000000", "email": "rechnung@example.org", "phone": "+49 000 0000000", "website": "www.example.org",
        "bank_name": "Musterbank", "iban": "DE89370400440532013000", "bic": "COBADEFFXXX"] }

    static var recipient: [String: Any] { [
        "contact_id": "00000000-0000-0000-0000-000000000001", "kind": "organization", "display_name": "Kunde Beispiel AG", "first_name": NSNull(), "last_name": NSNull(),
        "company_name": "Kunde Beispiel AG", "vat_id": "DE111111111", "email": "eingang@example.net",
        "address": ["street": "Beispielstraße 7", "postal_code": "11111", "city": "Beispielhausen", "country": "DE"]] }

    static func decimal(_ s: String) -> Decimal { Decimal(string: s, locale: Locale(identifier: "en_US_POSIX"))! }
    static func money(_ d: Decimal) -> String { InvoiceDecimal.string(d, scale: 2) }

    static func vectors() throws -> [[String: Any]] {
        let url = RenderFixtures.repo.appendingPathComponent("backend/Tests/Fixtures/invoice-vectors/document-totals.json")
        let root = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        return try XCTUnwrap(root["vectors"] as? [[String: Any]])
    }

    static func item(_ description: String, quantity: String, price: String, rate: String, unit: String? = "Std.", second: String? = nil, discount: (String, String)? = nil) -> [String: Any] {
        ["kind": "item", "description": description, "unit": unit as Any? ?? NSNull(), "quantity": quantity, "second_quantity": second as Any? ?? NSNull(), "unit_price": price,
         "tax_rate": rate, "discount_kind": discount?.0 as Any? ?? NSNull(), "discount_value": discount?.1 as Any? ?? NSNull()]
    }

    /// Beleg mit Summen aus dem Rechenkern (wie der Server beim Speichern).
    static func document(kind: String = "invoice", number: String = "RE-2026-0001", priceMode: String = "net", lines: [[String: Any]],
                         charges: [[String: Any]] = [], discountPercent: String = "0", discountAmount: String? = nil, mode: String = "halfAwayFromZero",
                         _ change: (inout [String: Any]) -> Void = { _ in }) -> [String: Any] {
        func dec(_ v: Any?) -> Decimal? { (v as? String).map(decimal) }
        let calculated = InvoiceCalculator.calculate(.init(
            priceMode: priceMode == "gross" ? .gross : .net,
            lines: lines.filter { $0["kind"] as? String == "item" }.map { l in
                var discount: InvoiceCalculator.Discount?
                if let k = l["discount_kind"] as? String, let v = dec(l["discount_value"]) { discount = k == "percent" ? .percent(v) : .amount(v) }
                return .init(taxRate: dec(l["tax_rate"])!, unitPrice: dec(l["unit_price"])!, quantity: dec(l["quantity"])!, secondQuantity: dec(l["second_quantity"]), discount: discount)
            },
            charges: charges.map { .init(taxRate: dec($0["tax_rate"])!, amount: dec($0["amount"])!) },
            documentDiscountPercent: decimal(discountPercent), documentDiscountAmount: discountAmount.map(decimal),
            rounding: InvoiceRounding(mode: InvoiceRounding.Mode(rawValue: mode)!, scale: 2)))
        var doc: [String: Any] = [
            "kind": kind, "status": "final", "number": number, "issue_date": "2026-11-23", "due_date": "2026-12-07", "delivery_date": "2026-11-20", "currency": "EUR",
            "price_mode": priceMode, "discount_percent": discountPercent, "discount_amount": discountAmount as Any? ?? NSNull(), "rounding_mode": mode,
            "header_text": NSNull(), "footer_text": NSNull(), "note": "interne Notiz, nie ausgeben", "tax_regime": "standard", "sender": sender, "recipient": recipient,
            "finalized_at": "2026-11-23T10:15:30.123456+00:00", "skonto_percent": NSNull(), "skonto_days": NSNull(), "buyer_reference": "04011000-12345-03",
            "lines": lines, "charges": charges,
            "net_total": money(calculated.net), "tax_total": money(calculated.tax), "gross_total": money(calculated.gross), "discount_total": money(calculated.documentDiscount),
            "tax_totals": calculated.byRate.map { ["rate": InvoiceDecimal.string($0.rate, scale: 4), "net": money($0.net), "tax": money($0.tax), "gross": money($0.gross)] }]
        change(&doc)
        return doc
    }

    /// Beleg aus einem Vektor; die gespeicherten Summen sind die ERWARTETEN Werte des Vektors.
    static func document(vector: [String: Any]) throws -> [String: Any] {
        let input = try XCTUnwrap(vector["input"] as? [String: Any]), expected = try XCTUnwrap(vector["expected"] as? [String: Any])
        let lines = (input["lines"] as! [[String: Any]]).enumerated().map { i, l in
            let d = l["discount"] as? [String: Any]
            return item("Position \(i + 1)", quantity: l["quantity"] as! String, price: l["unitPrice"] as! String, rate: l["taxRate"] as! String,
                        second: l["secondQuantity"] as? String, discount: d.map { ($0["kind"] as! String, $0["value"] as! String) })
        }
        let charges = (input["charges"] as! [[String: Any]]).map { ["description": "Versand", "tax_rate": $0["taxRate"] as! String, "amount": $0["amount"] as! String] }
        var doc = document(priceMode: input["priceMode"] as! String, lines: lines, charges: charges, discountPercent: input["documentDiscountPercent"] as! String,
                           discountAmount: input["documentDiscountAmount"] as? String, mode: (input["rounding"] as! [String: Any])["mode"] as! String)
        func m(_ v: Any?) -> String { money(decimal(v as! String)) }
        doc["net_total"] = m(expected["net"]); doc["tax_total"] = m(expected["tax"]); doc["gross_total"] = m(expected["gross"])
        doc["discount_total"] = m(expected["documentDiscount"])
        doc["tax_totals"] = (expected["byRate"] as! [[String: Any]]).map { ["rate": $0["rate"] as! String, "net": m($0["net"]), "tax": m($0["tax"]), "gross": m($0["gross"])] }
        return doc
    }

    /// Für die Vektoren und Beispiele: die offenen Steuerentscheidungen ausdrücklich gesetzt (Produktstandard: nicht entschieden).
    static let samplePolicy = InvoiceEInvoiceTaxPolicy(smallBusiness: .exempt(reason: InvoiceRenderData.smallBusinessNote), zeroRate: .zeroRated)

    static func json(_ object: [String: Any]) throws -> Data { try JSONSerialization.data(withJSONObject: object) }

    /// The units of the form (`UNITS` in `pwa/src/lib/modules-impl/invoice/documents.ts`) with their code of UN/ECE recommendation 20.
    static let units: [(name: String, code: String)] = [
        ("Stk.", "H87"), ("Std.", "HUR"), ("Min.", "MIN"), ("Tag", "DAY"), ("Tage", "DAY"), ("Woche", "WEE"), ("Wochen", "WEE"), ("Monat", "MON"), ("Monate", "MON"), ("pauschal", "LS"), ("Set", "SET"),
        ("Paar", "PR"), ("m", "MTR"), ("m²", "MTK"), ("m³", "MTQ"), ("km", "KMT"), ("g", "GRM"), ("kg", "KGM"), ("l", "LTR")]

    /// Beispielfälle für die Validierung (Name → Beleg, Bezug). Mischung aus Netto/Brutto, Rabatt, Zusatzkosten, Skonto, Gutschrift, Kleinunternehmer.
    static func samples() throws -> [(name: String, doc: [String: Any], preceding: InvoiceEInvoiceReference?)] {
        var out: [(String, [String: Any], InvoiceEInvoiceReference?)] = []
        for v in try vectors() where !(v["input"] as! [String: Any]).isEmpty {
            let id = v["id"] as! String
            if id == "empty" { continue }
            out.append(("vector-" + id, try document(vector: v), nil))
        }
        let mixed = [item("Beratung vor Ort\nTermin nach Absprache", quantity: "3", price: "49.99", rate: "19"),
                     item("Material Eiche, gehobelt", quantity: "2.5", price: "12.5", rate: "7", unit: "m", second: "4"),
                     ["kind": "text", "description": "Die folgenden Leistungen wurden pauschal vereinbart."],
                     item("Montagepauschale", quantity: "1", price: "1180", rate: "19", unit: nil, discount: ("percent", "10"))]
        let shipping = [["description": "Versand", "tax_rate": "19", "amount": "25"]]
        out.append(("skonto", document(lines: mixed, charges: shipping, discountPercent: "5") {
            $0["skonto_percent"] = "2.0000"; $0["skonto_days"] = 7; $0["header_text"] = "Vielen Dank für Ihren Auftrag."; $0["footer_text"] = "Zahlbar bis zum Fälligkeitsdatum."
        }, nil))
        out.append(("gross-discount", document(priceMode: "gross", lines: mixed, charges: shipping, discountAmount: "33.33"), nil))
        out.append(("negative-price-line", document(lines: [item("Leistung", quantity: "1", price: "100", rate: "19"), item("Gutschrift Anzahlung", quantity: "1", price: "-20", rate: "19")]), nil))
        out.append(("credit-note", document(kind: "credit_note", number: "GS-2026-0001", lines: [item("Beratung", quantity: "-3", price: "49.99", rate: "19"),
                                            item("Rabattierte Pauschale", quantity: "-1", price: "100", rate: "7", discount: ("amount", "-10"))],
                                            charges: [["description": "Versand", "tax_rate": "19", "amount": "-5.9"]]),
                    InvoiceEInvoiceReference(number: "RE-2026-0001", issueDate: "2026-11-01")))
        // Card 694E14F5: a month as the service date, headings, a description of several lines, every unit the form offers
        out.append(("service-month", document(lines: [["kind": "heading", "description": "Werkstatt"]] + units.enumerated().map { i, u in
            item("Leistung \(i + 1)\nin mehreren Zeilen beschrieben", quantity: "2", price: "10", rate: "19", unit: u.name)
        }) { $0["delivery_date"] = "2026-11-30"; $0["delivery_period"] = "month"; $0["header_text"] = "Guten Tag,\nwir berechnen wie folgt:" }, nil))
        out.append(("small-business", document(lines: [item("Beratung", quantity: "2", price: "40", rate: "0")]) { $0["tax_regime"] = "small_business" }, nil))
        return out
    }
}

final class InvoiceEInvoiceTests: XCTestCase {
    typealias F = EInvoiceFixtures

    private func build(_ doc: [String: Any], _ profile: InvoiceEInvoiceProfile = .en16931, preceding: InvoiceEInvoiceReference? = nil,
                       policy: InvoiceEInvoiceTaxPolicy = EInvoiceFixtures.samplePolicy) throws -> InvoiceEInvoiceOutcome {
        InvoiceEInvoice.build(try F.json(doc), profile: profile, preceding: preceding, policy: policy)
    }

    private func xml(_ doc: [String: Any], _ profile: InvoiceEInvoiceProfile = .en16931, preceding: InvoiceEInvoiceReference? = nil,
                     file: StaticString = #filePath, line: UInt = #line) throws -> XMLTree.Node {
        let out = try build(doc, profile, preceding: preceding)
        let data = try XCTUnwrap(out.data, "keine E-Rechnung: \(out.issues)", file: file, line: line)
        return try XMLTree.parse(data, file: file, line: line)
    }

    private func dec(_ s: String?, file: StaticString = #filePath, line: UInt = #line) -> Decimal {
        guard let s else { XCTFail("Wert fehlt", file: file, line: line); return 0 }
        return F.decimal(s)
    }

    private struct Parts {
        let context, document, transaction, agreement, delivery, settlement, summation: XMLTree.Node
        let lines: [XMLTree.Node]
    }

    private func parts(_ root: XMLTree.Node) throws -> Parts {
        let t = try XCTUnwrap(root.first("SupplyChainTradeTransaction"))
        let s = try XCTUnwrap(t.first("ApplicableHeaderTradeSettlement"))
        return Parts(context: try XCTUnwrap(root.first("ExchangedDocumentContext")), document: try XCTUnwrap(root.first("ExchangedDocument")), transaction: t,
                     agreement: try XCTUnwrap(t.first("ApplicableHeaderTradeAgreement")), delivery: try XCTUnwrap(t.first("ApplicableHeaderTradeDelivery")), settlement: s,
                     summation: try XCTUnwrap(s.first("SpecifiedTradeSettlementHeaderMonetarySummation")), lines: t.all("IncludedSupplyChainTradeLineItem"))
    }

    /// Die Rechenregeln der Norm (BR-CO-10, -13, -15, -16, BR-S-08), auf das XML selbst angewandt.
    private func assertArithmetic(_ p: Parts, _ id: String, file: StaticString = #filePath, line: UInt = #line) {
        let lineNets = p.lines.map { (rate: dec($0.value("SpecifiedLineTradeSettlement/ApplicableTradeTax/RateApplicablePercent")),
                                      net: dec($0.value("SpecifiedLineTradeSettlement/SpecifiedTradeSettlementLineMonetarySummation/LineTotalAmount"))) }
        let adjustments = p.settlement.all("SpecifiedTradeAllowanceCharge").map {
            (charge: $0.value("ChargeIndicator/Indicator") == "true", amount: dec($0.value("ActualAmount")), rate: dec($0.value("CategoryTradeTax/RateApplicablePercent")))
        }
        XCTAssertTrue(adjustments.allSatisfy { $0.amount >= 0 }, "\(id): Zu-/Abschläge sind nie negativ", file: file, line: line)
        let m = p.summation
        let lineTotal = dec(m.value("LineTotalAmount")), charges = dec(m.value("ChargeTotalAmount")), allowances = dec(m.value("AllowanceTotalAmount"))
        XCTAssertEqual(lineTotal, lineNets.reduce(0) { $0 + $1.net }, "\(id) BR-CO-10", file: file, line: line)
        XCTAssertEqual(charges, adjustments.filter(\.charge).reduce(0) { $0 + $1.amount }, "\(id) BR-CO-12", file: file, line: line)
        XCTAssertEqual(allowances, adjustments.filter { !$0.charge }.reduce(0) { $0 + $1.amount }, "\(id) BR-CO-11", file: file, line: line)
        XCTAssertEqual(dec(m.value("TaxBasisTotalAmount")), lineTotal - allowances + charges, "\(id) BR-CO-13", file: file, line: line)
        XCTAssertEqual(dec(m.value("GrandTotalAmount")), dec(m.value("TaxBasisTotalAmount")) + dec(m.value("TaxTotalAmount")), "\(id) BR-CO-15", file: file, line: line)
        XCTAssertEqual(dec(m.value("DuePayableAmount")), dec(m.value("GrandTotalAmount")), "\(id) BR-CO-16", file: file, line: line)
        var taxSum = Decimal(0)
        for tax in p.settlement.all("ApplicableTradeTax") {
            let rate = dec(tax.value("RateApplicablePercent"))
            taxSum += dec(tax.value("CalculatedAmount"))
            let expected = lineNets.filter { $0.rate == rate }.reduce(0) { $0 + $1.net } + adjustments.filter { $0.rate == rate }.reduce(0) { $0 + ($1.charge ? $1.amount : -$1.amount) }
            XCTAssertEqual(dec(tax.value("BasisAmount")), expected, "\(id) BR-S-08 Satz \(rate)", file: file, line: line)
        }
        XCTAssertEqual(dec(m.value("TaxTotalAmount")), taxSum, "\(id) BR-CO-14", file: file, line: line)
        for l in p.lines {
            XCTAssertGreaterThanOrEqual(dec(l.value("SpecifiedLineTradeAgreement/NetPriceProductTradePrice/ChargeAmount")), 0, "\(id) BR-27", file: file, line: line)
        }
    }

    // MARK: AK-R5-1 Testvektoren

    /// AK-R5-1: Jeder Summenvektor mit Positionen ergibt ein XML, dessen Steuersätze und Summen genau die erwarteten Werte des Vektors sind.
    func testAKR5_1_xmlMatchesDocumentTotalVectors() throws {
        var checked = 0
        for v in try F.vectors() {
            let id = v["id"] as! String, expected = v["expected"] as! [String: Any]
            if id == "empty" { continue }
            let p = try parts(try xml(try F.document(vector: v)))
            checked += 1
            XCTAssertEqual(dec(p.summation.value("TaxBasisTotalAmount")), F.decimal(expected["net"] as! String), "\(id) net")
            XCTAssertEqual(dec(p.summation.value("TaxTotalAmount")), F.decimal(expected["tax"] as! String), "\(id) tax")
            XCTAssertEqual(dec(p.summation.value("GrandTotalAmount")), F.decimal(expected["gross"] as! String), "\(id) gross")
            XCTAssertEqual(p.summation.first("TaxTotalAmount")?.attributes["currencyID"], "EUR", id)
            let taxes = p.settlement.all("ApplicableTradeTax")
            let want = expected["byRate"] as! [[String: Any]]
            XCTAssertEqual(taxes.count, want.count, "\(id) Anzahl Sätze")
            for w in want {
                let rate = F.decimal(w["rate"] as! String)
                let tax = try XCTUnwrap(taxes.first { dec($0.value("RateApplicablePercent")) == rate }, "\(id) Satz \(rate)")
                XCTAssertEqual(dec(tax.value("BasisAmount")), F.decimal(w["net"] as! String), "\(id) Basis \(rate)")
                XCTAssertEqual(dec(tax.value("CalculatedAmount")), F.decimal(w["tax"] as! String), "\(id) Steuer \(rate)")
                XCTAssertEqual(tax.value("CategoryCode"), rate == 0 ? "Z" : "S", id)
            }
            XCTAssertEqual(p.lines.count, ((v["input"] as! [String: Any])["lines"] as! [Any]).count, id)
            assertArithmetic(p, id)
        }
        XCTAssertEqual(checked, 15, "alle Vektoren außer dem leeren Beleg")
    }

    /// Card 694E14F5: unit codes, title and description of a line, the month of supply as a period (BG-14); a day stays the delivery date (BT-72).
    func testUnitsDescriptionAndServiceMonth() throws {
        let sample = try XCTUnwrap(try F.samples().first { $0.name == "service-month" })
        for profile in InvoiceEInvoiceProfile.allCases {
            let p = try parts(try xml(sample.doc, profile))
            XCTAssertEqual(p.lines.compactMap { $0.first("SpecifiedLineTradeDelivery/BilledQuantity")?.attributes["unitCode"] }, F.units.map(\.code))
            XCTAssertEqual(p.lines.first?.value("SpecifiedTradeProduct/Name"), "Leistung 1")
            XCTAssertEqual(p.lines.first?.value("SpecifiedTradeProduct/Description"), "Leistung 1\nin mehreren Zeilen beschrieben")
            XCTAssertNil(p.delivery.first("ActualDeliverySupplyChainEvent"))
            XCTAssertEqual(p.settlement.value("BillingSpecifiedPeriod/StartDateTime/DateTimeString"), "20261101")
            XCTAssertEqual(p.settlement.value("BillingSpecifiedPeriod/EndDateTime/DateTimeString"), "20261130")
            let day = try parts(try xml(F.document(lines: [F.item("Beratung", quantity: "1", price: "10", rate: "19")]), profile))
            XCTAssertEqual(day.delivery.value("ActualDeliverySupplyChainEvent/OccurrenceDateTime/DateTimeString"), "20261120")
            XCTAssertNil(day.settlement.first("BillingSpecifiedPeriod"))
        }
    }

    /// AK-R5-1: Der leere Beleg hat keine Position und ergibt keine E-Rechnung (BR-16).
    func testAKR5_1_emptyDocumentIsUnavailable() throws {
        let empty = try XCTUnwrap(try F.vectors().first { $0["id"] as? String == "empty" })
        XCTAssertTrue(try build(try F.document(vector: empty)).issues.contains(.init(field: "lines", code: "required")))
    }

    /// AK-R5-1: Beispielfälle (Brutto, Rabatte, Zusatzkosten, negative Preise, Gutschrift, Kleinunternehmer) halten die Rechenregeln ein.
    func testAKR5_1_samplesKeepArithmeticRulesAndAreWritten() throws {
        let out = ProcessInfo.processInfo.environment["LH_EINVOICE_OUT"]
        if let out { try FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true) }
        for sample in try F.samples() {
            for profile in InvoiceEInvoiceProfile.allCases {
                var doc = sample.doc
                // XRechnung und BR-CO-25: Fälligkeit liegt in jedem Beispiel vor
                doc["due_date"] = doc["due_date"] ?? "2026-12-07"
                let result = try build(doc, profile, preceding: sample.preceding)
                let data = try XCTUnwrap(result.data, "\(sample.name) \(profile): \(result.issues)")
                assertArithmetic(try parts(try XMLTree.parse(data)), "\(sample.name) \(profile)")
                if let out { try data.write(to: URL(fileURLWithPath: out).appendingPathComponent("\(sample.name).\(profile.rawValue).xml")) }
            }
        }
    }

    // MARK: AK-R5-2 Rabatt, Skonto, Gutschrift

    func testAKR5_2_discountsAppearAsAllowancesAndLineValuesMatchThePDF() throws {
        let doc = F.document(lines: [F.item("A", quantity: "3", price: "49.99", rate: "19"), F.item("B", quantity: "2.5", price: "12.5", rate: "7", unit: "m", second: "4"),
                                     F.item("C", quantity: "1", price: "1180", rate: "19", unit: "Stk", discount: ("percent", "10"))],
                             charges: [["description": "Versand", "tax_rate": "19", "amount": "25"]], discountPercent: "5")
        let p = try parts(try xml(doc))
        let totals = p.lines.compactMap { $0.value("SpecifiedLineTradeSettlement/SpecifiedTradeSettlementLineMonetarySummation/LineTotalAmount") }
        XCTAssertEqual(totals, ["149.97", "125.00", "1062.00"])
        XCTAssertEqual(p.lines[2].value("SpecifiedLineTradeSettlement/SpecifiedTradeAllowanceCharge/ActualAmount"), "118.00")
        XCTAssertEqual(p.lines[2].value("SpecifiedLineTradeSettlement/SpecifiedTradeAllowanceCharge/Reason"), "Rabatt")
        XCTAssertEqual(p.lines.compactMap { $0.first("SpecifiedLineTradeDelivery/BilledQuantity")?.attributes["unitCode"] }, ["HUR", "MTR", "H87"])
        XCTAssertEqual(p.lines[1].value("SpecifiedLineTradeDelivery/BilledQuantity"), "10")
        let adjustments = p.settlement.all("SpecifiedTradeAllowanceCharge")
        XCTAssertEqual(adjustments.map { "\($0.value("ChargeIndicator/Indicator")!) \($0.value("Reason")!) \($0.value("ActualAmount")!) \($0.value("CategoryTradeTax/RateApplicablePercent")!)" },
                       ["false Rabatt 6.25 7", "true Versand 25.00 19", "false Rabatt 60.60 19"])
        XCTAssertEqual(p.summation.value("TaxBasisTotalAmount"), "1295.12"); XCTAssertEqual(p.summation.value("GrandTotalAmount"), "1526.94")
        XCTAssertFalse(String(decoding: try XCTUnwrap(try build(doc).data), as: UTF8.self).contains("interne Notiz"))
    }

    /// AK-R5-2: Rundet der Beleg je Steuersatz anders als die Summe der Positionen, steht die Differenz als Zuschlag/Abschlag da.
    func testAKR5_2_roundingDifferenceIsExplicit() throws {
        let v = try XCTUnwrap(try F.vectors().first { $0["id"] as? String == "net-many-small-lines-round-on-sum" })
        let p = try parts(try xml(try F.document(vector: v)))
        XCTAssertEqual(p.summation.value("LineTotalAmount"), "2.31")
        XCTAssertEqual(p.settlement.value("SpecifiedTradeAllowanceCharge/Reason"), "Rundungsdifferenz")
        XCTAssertEqual(p.settlement.value("SpecifiedTradeAllowanceCharge/ChargeIndicator/Indicator"), "true")
        XCTAssertEqual(p.settlement.value("SpecifiedTradeAllowanceCharge/ActualAmount"), "0.02")
        XCTAssertEqual(p.summation.value("TaxBasisTotalAmount"), "2.33")
    }

    func testAKR5_2_skontoUsesTheXRechnungSyntax() throws {
        let doc = F.document(lines: [F.item("A", quantity: "1", price: "100", rate: "19")]) { $0["skonto_percent"] = "2.5000"; $0["skonto_days"] = 14 }
        for profile in InvoiceEInvoiceProfile.allCases {
            let terms = try XCTUnwrap(try parts(try xml(doc, profile)).settlement.first("SpecifiedTradePaymentTerms"))
            XCTAssertEqual(terms.value("Description"), "#SKONTO#TAGE=14#PROZENT=2.50#\n")
            XCTAssertEqual(terms.value("DueDateDateTime/DateTimeString"), "20261207")
        }
        let tooPrecise = F.document(lines: [F.item("A", quantity: "1", price: "100", rate: "19")]) { $0["skonto_percent"] = "2.1250"; $0["skonto_days"] = 14 }
        XCTAssertEqual(try build(tooPrecise).issues, [.init(field: "skonto_percent", code: "too_many_decimals")])
    }

    /// AK-R5-2: Die Gutschrift (im Hub negativ) wird Typ 381 mit positiven Beträgen und Bezug auf die Rechnung.
    func testAKR5_2_creditNoteIsType381WithPositiveAmounts() throws {
        let sample = try XCTUnwrap(try F.samples().first { $0.name == "credit-note" })
        let p = try parts(try xml(sample.doc, preceding: sample.preceding))
        XCTAssertEqual(p.document.value("TypeCode"), "381"); XCTAssertEqual(p.document.value("ID"), "GS-2026-0001")
        XCTAssertEqual(p.lines.compactMap { $0.value("SpecifiedLineTradeDelivery/BilledQuantity") }, ["3", "1"])
        XCTAssertEqual(p.lines.compactMap { $0.value("SpecifiedLineTradeSettlement/SpecifiedTradeSettlementLineMonetarySummation/LineTotalAmount") }, ["149.97", "90.00"])
        let gross = F.decimal(sample.doc["gross_total"] as! String)
        XCTAssertLessThan(gross, 0)
        XCTAssertEqual(dec(p.summation.value("GrandTotalAmount")), -gross)
        XCTAssertEqual(p.settlement.value("InvoiceReferencedDocument/IssuerAssignedID"), "RE-2026-0001")
        XCTAssertEqual(p.settlement.value("InvoiceReferencedDocument/FormattedIssueDateTime/DateTimeString"), "20261101")
        assertArithmetic(p, "credit note")
    }

    // MARK: AK-R5-3 Inhalt, Profile, Determinismus

    func testAKR5_3_headerPartiesAndPayment() throws {
        let doc = F.document(lines: [F.item("Beratung <\"vor Ort\"> & mehr\nzweite Zeile\u{01}", quantity: "1", price: "100", rate: "19")]) { $0["header_text"] = "Kopf & Text" }
        let p = try parts(try xml(doc, .xrechnung))
        XCTAssertEqual(p.context.value("GuidelineSpecifiedDocumentContextParameter/ID"), "urn:cen.eu:en16931:2017#compliant#urn:xeinkauf.de:kosit:xrechnung_3.0")
        XCTAssertEqual(p.context.value("BusinessProcessSpecifiedDocumentContextParameter/ID"), "urn:fdc:peppol.eu:2017:poacc:billing:01:1.0")
        XCTAssertEqual(try parts(try xml(doc)).context.value("GuidelineSpecifiedDocumentContextParameter/ID"), "urn:cen.eu:en16931:2017")
        XCTAssertEqual(p.document.value("TypeCode"), "380"); XCTAssertEqual(p.document.value("IssueDateTime/DateTimeString"), "20261123")
        XCTAssertEqual(p.document.all("IncludedNote/Content").map(\.text), ["Kopf & Text"])
        XCTAssertEqual(p.lines[0].value("SpecifiedTradeProduct/Name"), "Beratung <\"vor Ort\"> & mehr")
        XCTAssertEqual(p.lines[0].value("SpecifiedTradeProduct/Description"), "Beratung <\"vor Ort\"> & mehr\nzweite Zeile")
        XCTAssertEqual(p.agreement.value("BuyerReference"), "04011000-12345-03")
        let seller = try XCTUnwrap(p.agreement.first("SellerTradeParty")), buyer = try XCTUnwrap(p.agreement.first("BuyerTradeParty"))
        XCTAssertEqual(seller.value("Name"), "Beispiel Werkstatt GmbH"); XCTAssertEqual(seller.value("PostalTradeAddress/CountryID"), "DE")
        XCTAssertEqual(seller.value("DefinedTradeContact/TelephoneUniversalCommunication/CompleteNumber"), "+49 000 0000000")
        XCTAssertEqual(seller.value("URIUniversalCommunication/URIID"), "rechnung@example.org")
        XCTAssertEqual(seller.all("SpecifiedTaxRegistration/ID").map { "\($0.attributes["schemeID"] ?? "") \($0.text)" }, ["VA DE000000000", "FC 000/000/00000"])
        XCTAssertEqual(buyer.value("Name"), "Kunde Beispiel AG"); XCTAssertEqual(buyer.value("PostalTradeAddress/CityName"), "Beispielhausen")
        XCTAssertEqual(buyer.value("URIUniversalCommunication/URIID"), "eingang@example.net")
        XCTAssertEqual(p.delivery.value("ActualDeliverySupplyChainEvent/OccurrenceDateTime/DateTimeString"), "20261120")
        XCTAssertEqual(p.settlement.value("InvoiceCurrencyCode"), "EUR")
        XCTAssertEqual(p.settlement.value("SpecifiedTradeSettlementPaymentMeans/TypeCode"), "58")
        XCTAssertEqual(p.settlement.value("SpecifiedTradeSettlementPaymentMeans/PayeePartyCreditorFinancialAccount/IBANID"), "DE89370400440532013000")
    }

    /// AK-R5-3: gleiche Eingabe ergibt gleiche Bytes, auch bei anderer Schlüsselreihenfolge im JSON.
    func testAKR5_3_sameInputGivesSameBytes() throws {
        let doc = try XCTUnwrap(try F.samples().first { $0.name == "skonto" }).doc
        let sorted = try JSONSerialization.data(withJSONObject: doc, options: [.sortedKeys, .prettyPrinted])
        for profile in InvoiceEInvoiceProfile.allCases {
            let a = try XCTUnwrap(try build(doc, profile).data)
            let b = try XCTUnwrap(InvoiceEInvoice.build(sorted, profile: profile, policy: F.samplePolicy).data)
            XCTAssertEqual(a, b)
            XCTAssertEqual(a, try XCTUnwrap(try build(doc, profile).data))
        }
    }

    /// AK-R5-3: Referenzdatei; eine Änderung an der Erzeugung zeigt sich im Diff (`LH_EINVOICE_UPDATE=1` schreibt sie neu).
    func testAKR5_3_referenceXMLIsStable() throws {
        let doc = try XCTUnwrap(try F.samples().first { $0.name == "skonto" }).doc
        let data = try XCTUnwrap(try build(doc).data)
        let url = RenderFixtures.repo.appendingPathComponent("backend/Tests/Fixtures/invoice-einvoice/skonto.en16931.xml")
        if ProcessInfo.processInfo.environment["LH_EINVOICE_UPDATE"] == "1" { try data.write(to: url) }
        XCTAssertEqual(String(decoding: data, as: UTF8.self), String(decoding: try Data(contentsOf: url), as: UTF8.self))
    }

    // MARK: AK-R5-4 strukturelle Prüfung (F-26), offene Steuerentscheidungen

    private let simple = [EInvoiceFixtures.item("A", quantity: "1", price: "100", rate: "19")]

    private func issues(_ profile: InvoiceEInvoiceProfile = .en16931, _ change: (inout [String: Any]) -> Void) throws -> [InvoiceEInvoiceIssue] {
        try build(F.document(lines: simple, change), profile).issues
    }

    private func without(_ party: String, _ keys: String...) -> (inout [String: Any]) -> Void {
        { doc in var p = doc[party] as! [String: Any]; for k in keys { p[k] = NSNull() }; doc[party] = p }
    }

    func testAKR5_4_missingMandatoryFieldsAreReportedNotInvented() throws {
        XCTAssertEqual(try issues(.en16931, without("sender", "country")), [.init(field: "sender.country", code: "required")])
        XCTAssertEqual(try issues(.en16931, without("sender", "vat_id")), [.init(field: "sender.vat_id", code: "required")])
        XCTAssertEqual(try issues(.en16931, without("recipient", "address")), [.init(field: "recipient.address.country", code: "required")])
        XCTAssertEqual(try issues { $0["due_date"] = NSNull() }, [.init(field: "due_date", code: "required")])
        XCTAssertEqual(try issues { $0["kind"] = "quote" }, [.init(field: "kind", code: "not_supported")])
        XCTAssertEqual(try issues { $0["status"] = "draft" }, [.init(field: "status", code: "not_final")])
        XCTAssertEqual(try issues { $0["gross_total"] = "1.00" }, [.init(field: "totals", code: "inconsistent")])
        XCTAssertEqual(try build(F.document(kind: "credit_note", lines: simple)).issues, [.init(field: "lines", code: "credit_must_be_negative")])
        // EN 16931 verlangt weder Käuferreferenz noch E-Mail-Adressen, XRechnung schon
        let noXR: (inout [String: Any]) -> Void = { doc in
            doc["buyer_reference"] = NSNull()
            self.without("sender", "street", "postal_code", "city", "phone", "email", "iban", "bic")(&doc)
            self.without("recipient", "email")(&doc)
        }
        XCTAssertEqual(try issues(.en16931, noXR), [])
        XCTAssertEqual(Set(try issues(.xrechnung, noXR).map(\.field)),
                       ["buyer_reference", "sender.postal_code", "sender.city", "sender.phone", "sender.email", "sender.iban", "recipient.email"])
        XCTAssertEqual(Set(try issues(.xrechnung) { doc in var r = doc["recipient"] as! [String: Any]; r["address"] = ["country": "DE"]; doc["recipient"] = r }.map(\.field)),
                       ["recipient.address.city", "recipient.address.postal_code"])
    }

    /// AK-R5-4: Regeln der Norm über die Pflichtfelder hinaus: Gutschrift ohne Fälligkeit (dort steht kein Skontotext, BR-CO-25; die CII-Regeln
    /// des Validators prüfen das nicht) und USt-IdNr. ohne Länderpräfix (BR-CO-09, lehnt der Validator ab).
    func testAKR5_4_normRulesBeyondRequiredFields() throws {
        let credit = F.document(kind: "credit_note", lines: [F.item("A", quantity: "-1", price: "100", rate: "19")]) {
            $0["due_date"] = NSNull(); $0["skonto_percent"] = "2.0000"; $0["skonto_days"] = 7
        }
        XCTAssertEqual(try build(credit).issues, [.init(field: "due_date", code: "required")])
        XCTAssertNotNil(try build(F.document(lines: simple) { $0["due_date"] = NSNull(); $0["skonto_percent"] = "2.0000"; $0["skonto_days"] = 7 }).data,
                        "Rechnung: der Skontotext ist die Zahlungsbedingung")
        for (party, field) in [("sender", "sender.vat_id"), ("recipient", "recipient.vat_id")] {
            for bad in ["000000000", "de000000000"] {
                XCTAssertEqual(try issues { doc in var p = doc[party] as! [String: Any]; p["vat_id"] = bad; doc[party] = p }, [.init(field: field, code: "invalid")], bad)
            }
        }
    }

    /// AK-R5-4: Kleinunternehmer und 0-%-Positionen brauchen eine Steuerkategorie; die ist nicht entschieden, also entsteht ohne Entscheidung keine E-Rechnung.
    func testAKR5_4_undecidedTaxCategoriesProduceNoXML() throws {
        let zero = F.document(lines: [F.item("A", quantity: "1", price: "100", rate: "0")])
        XCTAssertEqual(try build(zero, policy: .undecided).issues, [.init(field: "tax_rate", code: "tax_category_undecided")])
        let small = F.document(lines: [F.item("A", quantity: "1", price: "100", rate: "0")]) { $0["tax_regime"] = "small_business" }
        XCTAssertEqual(try build(small, policy: .undecided).issues, [.init(field: "tax_regime", code: "tax_category_undecided")])
        XCTAssertEqual(try build(F.document(lines: simple) { $0["tax_regime"] = "small_business" }).issues, [.init(field: "tax_regime", code: "small_business_with_tax")])
        XCTAssertNotNil(try build(F.document(lines: simple), policy: .undecided).data, "Regelsteuersätze brauchen keine Entscheidung")
        let p = try parts(try xml(small))
        XCTAssertEqual(p.settlement.value("ApplicableTradeTax/CategoryCode"), "E")
        XCTAssertEqual(p.settlement.value("ApplicableTradeTax/ExemptionReason"), InvoiceRenderData.smallBusinessNote)
    }
}
