import XCTest
import Foundation
@testable import HubModuleInvoice

/// WP-R7: Rechenkern EÜR/USt gegen die synthetischen Berichtsvektoren (`Tests/Fixtures/report-vectors/reports.json`).
/// Deckt § 19 UStG, Steuersätze und 0 % ohne Fallzuordnung (EINVOICE-STEUERKATEGORIEN.md), Gutschriften, Teilzahlungen und Zeitraumgrenzen ab.
final class InvoiceReportCalculatorTests: XCTestCase {

    private func root() throws -> [String: Any] {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/report-vectors/reports.json")
        return try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
    }

    private func dec(_ v: Any?) -> Decimal { Decimal(string: v as! String, locale: Locale(identifier: "en_US_POSIX"))! }

    private func input(_ v: [String: Any]) -> InvoiceReportInput {
        var i = InvoiceReportInput()
        i.documents = (v["documents"] as! [[String: Any]]).map { d in
            InvoiceReportDocument(id: d["id"] as! String, number: d["number"] as! String, kind: d["kind"] as! String, issueDate: d["issue_date"] as! String,
                                  deliveryDate: d["delivery_date"] as? String, regime: InvoiceTaxRegime(rawValue: d["regime"] as! String)!,
                                  grossTotal: dec(d["gross_total"]),
                                  taxTotals: (d["tax_totals"] as! [[String: Any]]).map { InvoiceReportTaxTotal(rate: dec($0["rate"]), net: dec($0["net"]), tax: dec($0["tax"]), gross: dec($0["gross"])) })
        }
        i.allocations = (v["allocations"] as! [[String: Any]]).map { a in
            InvoiceReportAllocation(id: a["id"] as! String, paymentID: a["payment_id"] as! String, documentID: a["document_id"] as! String, paidOn: a["paid_on"] as! String, amount: dec(a["amount"]),
                                    skonto: dec(a["skonto_amount"] ?? "0.00"), direction: InvoicePaymentDirection(rawValue: a["direction"] as? String ?? "in")!)
        }
        i.taxRefunds = (v["tax_refunds"] as? [[String: Any]] ?? []).map { t in
            InvoiceReportTaxRefund(id: t["id"] as! String, paidOn: t["paid_on"] as! String, amount: dec(t["amount"]))
        }
        i.expenses = (v["expenses"] as! [[String: Any]]).map { e in
            InvoiceReportExpense(id: e["id"] as! String, expenseDate: e["expense_date"] as! String, paidOn: e["paid_on"] as? String,
                                 category: InvoiceExpenseCategory(rawValue: e["category"] as! String)!, regime: InvoiceTaxRegime(rawValue: e["regime"] as! String)!,
                                 net: dec(e["net"]), tax: dec(e["tax"]), gross: dec(e["gross"]), reverseCharge: e["reverse_charge"] as? Bool ?? false,
                                 usefulLifeYears: e["useful_life_years"] as? Int)
        }
        return i
    }

    /// AK-R7-1: Zeiträume `JJJJ`, `JJJJ-Qn`, `JJJJ-MM` mit Grenzen einschließlich (Schaltjahr); ungültige Angaben werden abgelehnt.
    func testAKR7_1_PeriodsAndBoundaries() throws {
        let all = try root()["period_vectors"] as! [[String: Any]]
        XCTAssertEqual(all.count, 13)
        for v in all {
            let s = v["input"] as! String
            let p = InvoiceReportPeriod.parse(s)
            if v["invalid"] as? Bool == true { XCTAssertNil(p, s); continue }
            XCTAssertEqual(p?.from, v["from"] as? String, s)
            XCTAssertEqual(p?.to, v["to"] as? String, s)
        }
        XCTAssertNil(InvoiceReportPeriod.parse("+026"))
        XCTAssertNil(InvoiceReportPeriod.parse("2026-+1"))
        let q1 = try XCTUnwrap(InvoiceReportPeriod.parse("2026-Q1"))
        XCTAssertFalse(q1.contains("2025-12-31"))
        XCTAssertTrue(q1.contains("2026-01-01"))
        XCTAssertTrue(q1.contains("2026-03-31"))
        XCTAssertFalse(q1.contains("2026-04-01"))
    }

    /// AK-R7-2: Netto und Vorsteuer einer Ausgabe aus Brutto und Satz (kaufmännisch gerundet), abweichende Belegsteuer erlaubt, Unsinn abgelehnt.
    func testAKR7_2_ExpenseAmounts() throws {
        let all = try root()["expense_vectors"] as! [[String: Any]]
        XCTAssertEqual(all.count, 10)
        for v in all {
            let id = v["id"] as! String
            let r = InvoiceExpenseAmounts.derive(gross: dec(v["gross"]), rate: dec(v["rate"]), tax: (v["given_tax"] as? String).map { dec($0) },
                                                 reverseCharge: v["reverse_charge"] as? Bool ?? false)
            switch (r, v["invalid"] as? String) {
            case (.success(let ok), nil):
                XCTAssertEqual(ok.tax, dec(v["tax"]), id)
                XCTAssertEqual(ok.net, dec(v["net"]), id)
                XCTAssertEqual(ok.gross, dec(v["gross"]), id)
            case (.failure(let f), let field?):
                XCTAssertEqual(f, ["tax_amount": .taxAmount, "tax_rate": .taxRate][field] ?? .grossAmount, id)
            default:
                XCTFail("\(id): \(r)")
            }
        }
    }

    /// AK-R7-3: EÜR nach Zahlung (Zufluss/Abfluss) und AK-R7-4: USt nach Soll und Ist stimmen mit allen Berichtsvektoren überein; jede Summe nennt ihre Herkunftsposten.
    func testAKR7_3_4_ReportsMatchVectors() throws {
        let all = try root()["vectors"] as! [[String: Any]]
        XCTAssertEqual(all.count, 22)
        for v in all {
            let id = v["id"] as! String, e = v["expected"] as! [String: Any]
            let period = try XCTUnwrap(InvoiceReportPeriod.parse(v["period"] as! String), id)
            let sources: [String]
            if v["report"] as! String == "euer" {
                let r = InvoiceReportCalculator.euer(input(v), period: period)
                XCTAssertEqual(r.incomeNet, dec(e["income_net"]), "\(id) income_net")
                XCTAssertEqual(r.incomeVat, dec(e["income_vat"]), "\(id) income_vat")
                XCTAssertEqual(r.incomeTaxRefunds, dec(e["income_tax_refunds"] ?? "0.00"), "\(id) income_tax_refunds")
                XCTAssertEqual(r.incomeTotal, dec(e["income_total"]), "\(id) income_total")
                XCTAssertEqual(r.expenseNet, dec(e["expense_net"]), "\(id) expense_net")
                XCTAssertEqual(r.expenseInputVat, dec(e["expense_input_vat"]), "\(id) expense_input_vat")
                XCTAssertEqual(r.expenseVatPayments, dec(e["expense_vat_payments"]), "\(id) expense_vat_payments")
                XCTAssertEqual(r.expenseDepreciation, dec(e["expense_depreciation"] ?? "0.00"), "\(id) expense_depreciation")
                XCTAssertEqual(r.expenseTotal, dec(e["expense_total"]), "\(id) expense_total")
                XCTAssertEqual(r.profit, dec(e["profit"]), "\(id) profit")
                // Rechenweg: die Posten ergeben genau die Summen.
                XCTAssertEqual(r.sources.filter { $0.kind != .expense }.reduce(0) { $0 + $1.amount }, r.incomeTotal, "\(id) Zuflüsse")
                XCTAssertEqual(r.sources.filter { $0.kind == .expense }.reduce(0) { $0 + $1.amount }, r.expenseTotal, "\(id) Abflüsse")
                sources = r.sources.map(\.id)
            } else {
                let r = InvoiceReportCalculator.vat(input(v), period: period, basis: InvoiceVatReport.Basis(rawValue: v["basis"] as! String)!)
                let outputs = (e["outputs"] as! [[String: Any]]).map { InvoiceVatReport.Output(rate: dec($0["rate"]), net: dec($0["net"]), tax: dec($0["tax"])) }
                XCTAssertEqual(r.outputs, outputs, "\(id) outputs")
                XCTAssertEqual(r.outputTax, dec(e["output_tax"]), "\(id) output_tax")
                XCTAssertEqual(r.inputTax, dec(e["input_tax"]), "\(id) input_tax")
                XCTAssertEqual(r.reverseChargeNet, dec(e["reverse_charge_net"] ?? "0.00"), "\(id) reverse_charge_net")
                XCTAssertEqual(r.reverseChargeTax, dec(e["reverse_charge_tax"] ?? "0.00"), "\(id) reverse_charge_tax")
                XCTAssertEqual(r.sources.filter { $0.bucket == "reverse_charge" }.reduce(0) { $0 + $1.tax }, r.reverseChargeTax, "\(id) § 13b aus Posten")
                XCTAssertEqual(r.payable, dec(e["payable"]), "\(id) payable")
                XCTAssertEqual(r.smallBusinessRevenue, dec(e["small_business_revenue"]), "\(id) small_business_revenue")
                XCTAssertEqual(r.zeroRateUndecided, dec(e["zero_rate_undecided"]), "\(id) zero_rate_undecided")
                XCTAssertEqual(r.sources.filter { $0.bucket == "output" }.reduce(0) { $0 + $1.tax }, r.outputTax, "\(id) Umsatzsteuer aus Posten")
                XCTAssertEqual(r.sources.filter { $0.bucket == "input" }.reduce(0) { $0 + $1.tax }, r.inputTax, "\(id) Vorsteuer aus Posten")
                sources = r.sources.map(\.id)
            }
            XCTAssertEqual(Set(sources), Set(e["sources"] as! [String]), "\(id) Herkunftsposten")
            XCTAssertTrue(sources.allSatisfy { !$0.isEmpty }, id)
        }
    }

    /// AK-R7-3: Ein Beleg ohne Bruttosumme (0) teilt eine Zahlung nicht durch null; alles ist netto.
    func testAKR7_3_ZeroGrossDocumentDoesNotDivide() throws {
        let period = try XCTUnwrap(InvoiceReportPeriod.parse("2026"))
        var i = InvoiceReportInput()
        i.documents = [InvoiceReportDocument(id: "D", number: "RE-1", kind: "invoice", issueDate: "2026-01-01", deliveryDate: nil, regime: .standard, grossTotal: 0,
                                             taxTotals: [InvoiceReportTaxTotal(rate: 19, net: 0, tax: 0, gross: 0)])]
        i.allocations = [InvoiceReportAllocation(id: "A", paymentID: "P", documentID: "D", paidOn: "2026-01-02", amount: 10)]
        let r = InvoiceReportCalculator.euer(i, period: period)
        XCTAssertEqual(r.incomeNet, 10)
        XCTAssertEqual(r.incomeVat, 0)
    }

    /// Nachforderung 1: Skonto mindert im Soll Entgelt und USt im Zeitraum der Zahlung (§ 17 UStG); der Rechenweg nennt es.
    func testAKR7_10_SkontoCorrectionNamesItsMethod() throws {
        let v = try XCTUnwrap((try root()["vectors"] as! [[String: Any]]).first { $0["id"] as? String == "vat-accrual-skonto-next-quarter" })
        let r = InvoiceReportCalculator.vat(input(v), period: try XCTUnwrap(InvoiceReportPeriod.parse("2026-Q2")), basis: .accrual)
        XCTAssertEqual(r.sources.count, 2)
        for s in r.sources {
            XCTAssertEqual(s.bucket, "output"); XCTAssertEqual(s.documentID, "D1"); XCTAssertEqual(s.number, "RE-0030")
            XCTAssertTrue(s.method.contains("Skonto"), s.method); XCTAssertTrue(s.method.contains("§ 17 UStG"), s.method)
            XCTAssertLessThan(s.tax, 0)
        }
    }

    /// Nachforderung 3: Ausgabeposten nennen Lieferant, Belegnummer und Revision der Ausgabe (nachvollziehbar ohne Folgeaufruf).
    func testAKR7_11_ExpenseSourcesNameSupplierReferenceRevision() throws {
        var i = InvoiceReportInput()
        i.expenses = [InvoiceReportExpense(id: "X1", expenseDate: "2026-03-15", paidOn: "2026-03-20", category: .office, regime: .standard,
                                           net: 50, tax: Decimal(string: "9.50")!, gross: Decimal(string: "59.50")!, supplier: "Bürobedarf Muster", reference: "R-77", rev: 3)]
        let p = try XCTUnwrap(InvoiceReportPeriod.parse("2026-03"))
        for s in InvoiceReportCalculator.euer(i, period: p).sources + InvoiceReportCalculator.vat(i, period: p, basis: .accrual).sources {
            XCTAssertEqual(s.supplier, "Bürobedarf Muster"); XCTAssertEqual(s.number, "R-77"); XCTAssertEqual(s.rev, 3)
        }
    }

    /// Nachforderung 2 und Nit: Die Annahmen nennen Skonto und alles, was der Bericht nicht enthält; ein leerer Zeitraum ergibt Nullsummen ohne Posten.
    func testAKR7_12_NotesNameGapsAndEmptyPeriodIsZero() throws {
        let notes = InvoiceReportCalculator.notes.joined(separator: "\n")
        for word in ["Skonto", "Nicht enthalten", "AfA", "GWG"] { XCTAssertTrue(notes.contains(word), word) }
        XCTAssertFalse(notes.contains("Abschnitt 19"))
        let p = try XCTUnwrap(InvoiceReportPeriod.parse("2026"))
        let e = InvoiceReportCalculator.euer(InvoiceReportInput(), period: p)
        XCTAssertEqual(e.incomeTotal, 0); XCTAssertEqual(e.expenseTotal, 0); XCTAssertEqual(e.profit, 0); XCTAssertTrue(e.sources.isEmpty)
        let v = InvoiceReportCalculator.vat(InvoiceReportInput(), period: p, basis: .accrual)
        XCTAssertTrue(v.outputs.isEmpty); XCTAssertEqual(v.payable, 0); XCTAssertTrue(v.sources.isEmpty)
    }

    // MARK: WP-R7b (1) Rückzahlungen und Erstattungen

    /// AK-R7b-1: Rückzahlungen an Kunden (Zahlungsrichtung „aus“) mindern Einnahmen und Ist-USt im Abflusszeitraum, je Satz nach Bruttoanteil der Gutschrift;
    /// Erstattungen des Finanzamts sind Betriebseinnahme ohne USt. Beide stehen mit Rechenweg in den Posten und nicht mehr unter „Nicht enthalten“.
    func testAKR7b_1_RefundsAndTaxRefundsNameTheirMethod() throws {
        let v = try XCTUnwrap((try root()["vectors"] as! [[String: Any]]).first { $0["id"] as? String == "euer-refund-and-tax-refund" })
        let year = try XCTUnwrap(InvoiceReportPeriod.parse("2026"))
        let e = InvoiceReportCalculator.euer(input(v), period: year)
        let refunds = e.sources.filter { $0.id == "A2" }
        XCTAssertEqual(refunds.count, 2)
        for s in refunds {
            XCTAssertEqual(s.kind, .allocation); XCTAssertEqual(s.bucket, "refund"); XCTAssertEqual(s.documentID, "D2"); XCTAssertEqual(s.number, "GS-0040")
            XCTAssertLessThan(s.amount, 0); XCTAssertLessThan(s.tax, 0)
            XCTAssertTrue(s.method.contains("Rückzahlung an den Kunden"), s.method)
        }
        let refund = try XCTUnwrap(e.sources.first { $0.id == "T1" })
        XCTAssertEqual(refund.kind, .payment); XCTAssertEqual(refund.bucket, "tax_refund"); XCTAssertEqual(refund.amount, 120); XCTAssertEqual(refund.tax, 0)
        XCTAssertTrue(refund.method.contains("Erstattung des Finanzamts"), refund.method)
        let q1 = InvoiceReportCalculator.vat(input(v), period: try XCTUnwrap(InvoiceReportPeriod.parse("2026-Q1")), basis: .cash)
        XCTAssertFalse(q1.sources.contains { $0.id == "T1" }, "Erstattung ist keine Umsatzsteuer")
        XCTAssertTrue(q1.sources.filter { $0.id == "A2" }.allSatisfy { $0.method.contains("Rückzahlung") && $0.tax < 0 })
        let gaps = try XCTUnwrap(InvoiceReportCalculator.notes.first { $0.hasPrefix("Nicht enthalten") })
        XCTAssertFalse(gaps.contains("Rückzahlung"), gaps); XCTAssertFalse(gaps.contains("Erstattung"), gaps)
        XCTAssertTrue(InvoiceReportCalculator.notes.contains { $0.contains("Rückzahlungen an Kunden") && $0.contains("Erstattungen des Finanzamts") })
    }

    // MARK: WP-R7b (2) § 13b UStG

    /// AK-R7b-5: § 13b UStG an der Ausgabe: Steuer nach § 13b und Vorsteuer in gleicher Höhe im Zeitraum des Rechnungsdatums (Regelbesteuerung),
    /// unter § 19 UStG nur die Steuer; beide Posten nennen § 13b. Der Fall steht nicht mehr unter „Nicht enthalten“.
    func testAKR7b_5_ReverseChargeNamesItsMethod() throws {
        let all = try root()["vectors"] as! [[String: Any]]
        let v = try XCTUnwrap(all.first { $0["id"] as? String == "vat-reverse-charge-standard" })
        let r = InvoiceReportCalculator.vat(input(v), period: try XCTUnwrap(InvoiceReportPeriod.parse("2026-Q1")), basis: .accrual)
        let e1 = r.sources.filter { $0.id == "E1" }
        XCTAssertEqual(Set(e1.map(\.bucket)), ["reverse_charge", "input"])
        for s in e1 { XCTAssertEqual(s.tax, 190); XCTAssertEqual(s.net, 1000); XCTAssertTrue(s.method.contains("§ 13b"), s.method) }
        let small = try XCTUnwrap(all.first { $0["id"] as? String == "vat-reverse-charge-small-business" })
        let rs = InvoiceReportCalculator.vat(input(small), period: try XCTUnwrap(InvoiceReportPeriod.parse("2026-Q1")), basis: .cash)
        XCTAssertEqual(rs.sources.map(\.bucket), ["reverse_charge"])
        XCTAssertTrue(rs.sources[0].method.contains("§ 19"), rs.sources[0].method)
        let euer = try XCTUnwrap(all.first { $0["id"] as? String == "euer-reverse-charge" })
        let re = InvoiceReportCalculator.euer(input(euer), period: try XCTUnwrap(InvoiceReportPeriod.parse("2026")))
        let ex = try XCTUnwrap(re.sources.first { $0.id == "E1" })
        XCTAssertEqual(ex.tax, 0); XCTAssertEqual(ex.amount, 1000); XCTAssertTrue(ex.method.contains("§ 13b"), ex.method)
        let gaps = try XCTUnwrap(InvoiceReportCalculator.notes.first { $0.hasPrefix("Nicht enthalten") })
        XCTAssertFalse(gaps.contains("13b"), gaps)
        XCTAssertTrue(InvoiceReportCalculator.notes.contains { $0.contains("§ 13b UStG") && $0.contains("Vorsteuer in gleicher Höhe") })
    }

    // MARK: WP-R7b (3) AfA/GWG

    /// AK-R7b-8: Anlagegüter: lineare AfA monatsgenau über die Nutzungsdauer (Posten `depreciation` mit Rechenweg), GWG bis 800 EUR netto voll im Anschaffungsjahr,
    /// Vorsteuer bleibt im Zahljahr. Über alle Jahre ergibt die AfA genau die Anschaffungskosten. AfA/GWG stehen nicht mehr unter „Nicht enthalten“.
    func testAKR7b_8_DepreciationAndGwgNameTheirMethod() throws {
        let all = try root()["vectors"] as! [[String: Any]]
        let v = try XCTUnwrap(all.first { $0["id"] as? String == "euer-depreciation-2026" })
        let r = InvoiceReportCalculator.euer(input(v), period: try XCTUnwrap(InvoiceReportPeriod.parse("2026")))
        let e1 = r.sources.filter { $0.id == "E1" }
        XCTAssertEqual(Set(e1.map(\.bucket)), ["expense", "depreciation"])
        let afa = try XCTUnwrap(e1.first { $0.bucket == "depreciation" })
        XCTAssertEqual(afa.amount, 375); XCTAssertEqual(afa.tax, 0)
        for word in ["AfA linear", "3 Jahre", "1500.00", "9 / 36"] { XCTAssertTrue(afa.method.contains(word), "\(word): \(afa.method)") }
        let vat = try XCTUnwrap(e1.first { $0.bucket == "expense" })
        XCTAssertEqual(vat.tax, 285); XCTAssertEqual(vat.net, 0)
        let gwg = try XCTUnwrap(r.sources.first { $0.id == "E2" })
        XCTAssertEqual(gwg.bucket, "expense"); XCTAssertEqual(gwg.net, 800)
        XCTAssertTrue(gwg.method.contains("GWG") && gwg.method.contains("800.00"), gwg.method)
        let e4 = try XCTUnwrap(r.sources.first { $0.id == "E4" })
        XCTAssertEqual(e4.amount, Decimal(string: "297.50")); XCTAssertTrue(e4.method.contains("1190.00"), e4.method)
        XCTAssertFalse(r.sources.contains { $0.id == "E5" && $0.bucket != "depreciation" })
        // Summe über die ganze Nutzungsdauer = Anschaffungskosten
        var e3: Decimal = 0
        for year in 2025...2029 {
            let y = InvoiceReportCalculator.euer(input(v), period: try XCTUnwrap(InvoiceReportPeriod.parse("\(year)")))
            e3 += y.sources.filter { $0.id == "E3" && $0.bucket == "depreciation" }.reduce(0) { $0 + $1.amount }
            XCTAssertTrue(y.sources.allSatisfy { y.period.contains($0.date) }, "\(year): Posten im Zeitraum")
        }
        XCTAssertEqual(e3, 1000)
        let gaps = try XCTUnwrap(InvoiceReportCalculator.notes.first { $0.hasPrefix("Nicht enthalten") })
        XCTAssertFalse(gaps.contains("GWG-Regeln") || gaps.contains("jede Ausgabe zählt voll"), gaps)
        XCTAssertTrue(InvoiceReportCalculator.notes.contains { $0.contains("§ 6 Abs. 2 EStG") && $0.contains("800") })
    }
}
