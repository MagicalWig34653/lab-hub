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
            InvoiceReportAllocation(id: a["id"] as! String, paymentID: a["payment_id"] as! String, documentID: a["document_id"] as! String, paidOn: a["paid_on"] as! String, amount: dec(a["amount"]))
        }
        i.expenses = (v["expenses"] as! [[String: Any]]).map { e in
            InvoiceReportExpense(id: e["id"] as! String, expenseDate: e["expense_date"] as! String, paidOn: e["paid_on"] as? String,
                                 category: InvoiceExpenseCategory(rawValue: e["category"] as! String)!, regime: InvoiceTaxRegime(rawValue: e["regime"] as! String)!,
                                 net: dec(e["net"]), tax: dec(e["tax"]), gross: dec(e["gross"]))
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
        let q1 = try XCTUnwrap(InvoiceReportPeriod.parse("2026-Q1"))
        XCTAssertFalse(q1.contains("2025-12-31"))
        XCTAssertTrue(q1.contains("2026-01-01"))
        XCTAssertTrue(q1.contains("2026-03-31"))
        XCTAssertFalse(q1.contains("2026-04-01"))
    }

    /// AK-R7-2: Netto und Vorsteuer einer Ausgabe aus Brutto und Satz (kaufmännisch gerundet), abweichende Belegsteuer erlaubt, Unsinn abgelehnt.
    func testAKR7_2_ExpenseAmounts() throws {
        let all = try root()["expense_vectors"] as! [[String: Any]]
        XCTAssertEqual(all.count, 7)
        for v in all {
            let id = v["id"] as! String
            let r = InvoiceExpenseAmounts.derive(gross: dec(v["gross"]), rate: dec(v["rate"]), tax: (v["given_tax"] as? String).map { dec($0) })
            switch (r, v["invalid"] as? String) {
            case (.success(let ok), nil):
                XCTAssertEqual(ok.tax, dec(v["tax"]), id)
                XCTAssertEqual(ok.net, dec(v["net"]), id)
                XCTAssertEqual(ok.gross, dec(v["gross"]), id)
            case (.failure(let f), let field?):
                XCTAssertEqual(f, field == "tax_amount" ? .taxAmount : .grossAmount, id)
            default:
                XCTFail("\(id): \(r)")
            }
        }
    }

    /// AK-R7-3: EÜR nach Zahlung (Zufluss/Abfluss) und AK-R7-4: USt nach Soll und Ist stimmen mit allen Berichtsvektoren überein; jede Summe nennt ihre Herkunftsposten.
    func testAKR7_3_4_ReportsMatchVectors() throws {
        let all = try root()["vectors"] as! [[String: Any]]
        XCTAssertEqual(all.count, 6)
        for v in all {
            let id = v["id"] as! String, e = v["expected"] as! [String: Any]
            let period = try XCTUnwrap(InvoiceReportPeriod.parse(v["period"] as! String), id)
            let sources: [String]
            if v["report"] as! String == "euer" {
                let r = InvoiceReportCalculator.euer(input(v), period: period)
                XCTAssertEqual(r.incomeNet, dec(e["income_net"]), "\(id) income_net")
                XCTAssertEqual(r.incomeVat, dec(e["income_vat"]), "\(id) income_vat")
                XCTAssertEqual(r.incomeTotal, dec(e["income_total"]), "\(id) income_total")
                XCTAssertEqual(r.expenseNet, dec(e["expense_net"]), "\(id) expense_net")
                XCTAssertEqual(r.expenseInputVat, dec(e["expense_input_vat"]), "\(id) expense_input_vat")
                XCTAssertEqual(r.expenseVatPayments, dec(e["expense_vat_payments"]), "\(id) expense_vat_payments")
                XCTAssertEqual(r.expenseTotal, dec(e["expense_total"]), "\(id) expense_total")
                XCTAssertEqual(r.profit, dec(e["profit"]), "\(id) profit")
                // Rechenweg: die Posten ergeben genau die Summen.
                XCTAssertEqual(r.sources.filter { $0.kind == .allocation }.reduce(0) { $0 + $1.amount }, r.incomeTotal, "\(id) Zuflüsse")
                XCTAssertEqual(r.sources.filter { $0.kind == .expense }.reduce(0) { $0 + $1.amount }, r.expenseTotal, "\(id) Abflüsse")
                sources = r.sources.map(\.id)
            } else {
                let r = InvoiceReportCalculator.vat(input(v), period: period, basis: InvoiceVatReport.Basis(rawValue: v["basis"] as! String)!)
                let outputs = (e["outputs"] as! [[String: Any]]).map { InvoiceVatReport.Output(rate: dec($0["rate"]), net: dec($0["net"]), tax: dec($0["tax"])) }
                XCTAssertEqual(r.outputs, outputs, "\(id) outputs")
                XCTAssertEqual(r.outputTax, dec(e["output_tax"]), "\(id) output_tax")
                XCTAssertEqual(r.inputTax, dec(e["input_tax"]), "\(id) input_tax")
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
}
