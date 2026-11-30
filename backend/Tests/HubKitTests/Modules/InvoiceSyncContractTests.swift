import Foundation
import XCTest
@testable import HubModuleInvoice

/// AK-R4a-2: Compare the shared contract fixtures with the actual invoice calculator.
final class InvoiceSyncContractTests: XCTestCase {
    private struct Manifest: Decodable {
        let documents: [Document]
    }

    private struct Document: Decodable {
        let origin_ref: String
        let price_mode: String
        let rounding_mode: String
        let discount_percent: String
        let discount_amount: String?
        let lines: [Line]
        let charges: [Charge]
        let totals: Totals
    }

    private struct Line: Decodable {
        let kind: String
        let unit_price: String?
        let quantity: String?
        let second_quantity: String?
        let tax_rate: String?
        let discount: Discount?
    }

    private struct Discount: Decodable {
        let kind: String
        let value: String
    }

    private struct Charge: Decodable {
        let tax_rate: String
        let amount: String
    }

    private struct Totals: Decodable {
        let net: String
        let tax: String
        let gross: String
        let discount: String
        let by_rate: [Rate]
    }

    private struct Rate: Decodable {
        let rate: String
        let net: String
        let tax: String
        let gross: String
    }

    func testAKR4a_2_StoredSumsMatchHubCalculator() throws {
        let documents = try documents(in: "tenant-a.json")
        XCTAssertEqual(documents.count, 2)
        for document in documents {
            let comparison = try compare(document)
            XCTAssertEqual(comparison.stored, comparison.calculated, document.origin_ref)
        }
    }

    func testAKR4a_2_DetectsStoredLegacyDifference() throws {
        let documents = try documents(in: "tenant-b.json")
        XCTAssertEqual(documents.count, 1)
        let comparison = try compare(XCTUnwrap(documents.first))
        // Same tax and rate, but a cent of historical difference in net and gross.
        XCTAssertEqual(comparison.stored, try [
            ["100.01", "7.00", "107.01", "0.00"], ["7", "100.01", "7.00", "107.01"]
        ].map { try $0.map(decimal) })
        XCTAssertEqual(comparison.calculated, try [
            ["100.00", "7.00", "107.00", "0.00"], ["7", "100.00", "7.00", "107.00"]
        ].map { try $0.map(decimal) })
    }

    private func documents(in file: String) throws -> [Document] {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let url = root.appendingPathComponent("contracts/invoice-sync/v1/examples").appendingPathComponent(file)
        return try JSONDecoder().decode(Manifest.self, from: Data(contentsOf: url)).documents
    }

    private func compare(_ document: Document) throws -> (stored: [[Decimal]], calculated: [[Decimal]]) {
        let found = try calculate(document)
        let stored = document.totals
        let storedSums = try [stored.net, stored.tax, stored.gross, stored.discount].map(decimal)
        let storedRates = try stored.by_rate.map { try [$0.rate, $0.net, $0.tax, $0.gross].map(decimal) }
        let calculatedSums = [found.net, found.tax, found.gross, found.documentDiscount]
        let calculatedRates = found.byRate.map { [$0.rate, $0.net, $0.tax, $0.gross] }
        return ([storedSums] + storedRates, [calculatedSums] + calculatedRates)
    }

    private func calculate(_ document: Document) throws -> InvoiceCalculator.Result {
        let lines = try document.lines.filter { $0.kind == "item" }.map { line in
            var discount: InvoiceCalculator.Discount?
            if let value = line.discount {
                let amount = try decimal(value.value)
                discount = value.kind == "percent" ? .percent(amount) : .amount(amount)
            }
            return InvoiceCalculator.Line(
                taxRate: try decimal(line.tax_rate),
                unitPrice: try decimal(line.unit_price),
                quantity: try decimal(line.quantity),
                secondQuantity: try line.second_quantity.map(decimal),
                discount: discount
            )
        }
        let charges = try document.charges.map {
            try InvoiceCalculator.Charge(taxRate: decimal($0.tax_rate), amount: decimal($0.amount))
        }
        return try InvoiceCalculator.calculate(.init(
            priceMode: XCTUnwrap(InvoiceCalculator.PriceMode(rawValue: document.price_mode)),
            lines: lines,
            charges: charges,
            documentDiscountPercent: decimal(document.discount_percent),
            documentDiscountAmount: document.discount_amount.map(decimal),
            rounding: .init(mode: XCTUnwrap(InvoiceRounding.Mode(rawValue: document.rounding_mode)), scale: 2)
        ))
    }

    private func decimal(_ string: String?) throws -> Decimal {
        let string = try XCTUnwrap(string)
        return try XCTUnwrap(InvoiceDecimal.parse(string), "Invalid decimal string: \(string)")
    }
}
