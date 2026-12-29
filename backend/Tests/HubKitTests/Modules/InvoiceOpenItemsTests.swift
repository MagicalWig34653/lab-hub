import XCTVapor
@testable import HubKit

/// Card 3388EE4C: open, overdue and soon due invoices for the start page. Synthetic data only.
final class InvoiceOpenItemsTests: InvoicePaymentTestBase, @unchecked Sendable {

    private func day(_ offset: Int) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withFullDate]
        return formatter.string(from: Date().addingTimeInterval(Double(offset) * 86_400))
    }

    func testSummaryAndListCountOnlyUnpaidFinalInvoices() async throws {
        let s = try await setup()
        let overdue = try await invoice(s, extra: ["due_date": day(-10)])
        let soon = try await invoice(s, extra: ["due_date": day(3)])
        let later = try await invoice(s, extra: ["due_date": day(30)])
        let noDate = try await invoice(s, extra: ["due_date": NSNull()])
        // Not counted: paid in full, a draft, a final quote.
        let paid = try await invoice(s, extra: ["due_date": day(-10)])
        let payment = try await payment(s, "119")
        let allocated = try await allocate(s, payment, paid, "119")
        XCTAssertEqual(allocated.status, .created, "\(allocated.json)")
        _ = try await draft(s, extra: ["due_date": day(-10)])
        let quote = try await draft(s, kind: "quote", extra: ["due_date": day(-10)])
        let finalQuote = try await finalize(s, quote)
        XCTAssertEqual(finalQuote.status, .ok, "\(finalQuote.json)")

        let summary = try await call(app2, .GET, s.base + "/open-items/summary", token: s.token)
        XCTAssertEqual(summary.status, .ok, "\(summary.json)")
        XCTAssertEqual(summary.json["open"] as? Int, 4)
        XCTAssertEqual(summary.json["overdue"] as? Int, 1)
        XCTAssertEqual(summary.json["due_soon"] as? Int, 1)
        XCTAssertEqual(summary.json["warn_days"] as? Int, 7)

        for (filter, expected) in [("open", [overdue, soon, later, noDate]), ("overdue", [overdue]), ("due_soon", [soon])] {
            let list = try await call(app2, .GET, s.base + "/open-items?filter=\(filter)", token: s.token)
            XCTAssertEqual(list.status, .ok, "\(list.json)")
            XCTAssertEqual(Set(items(list).map { $0["id"] as? String ?? "" }), Set(expected), filter)
        }
        let invalid = try await call(app1, .GET, s.base + "/open-items?filter=paid", token: s.token)
        assertField(invalid, "filter", "invalid")
    }

    func testTenantsStayApartAndAnonymousIsRejected() async throws {
        let s = try await setup()
        _ = try await invoice(s, extra: ["due_date": day(-1)])
        let second = try await call(app1, .POST, "api/v1/tenants", json: ["name": "Zweiter Mandant"], token: s.token)
        let tenantB = try XCTUnwrap(second.json["id"] as? String)
        try await setModule(tenantB, true, by: s.w.alice)
        let other = try await call(app2, .GET, "api/v1/tenants/\(tenantB)/invoice/open-items/summary", token: s.token)
        XCTAssertEqual(other.status, .ok, "\(other.json)")
        XCTAssertEqual(other.json["open"] as? Int, 0)
        let list = try await call(app2, .GET, "api/v1/tenants/\(tenantB)/invoice/open-items?filter=open", token: s.token)
        XCTAssertEqual(items(list).count, 0)
        let anonymous = try await call(app1, .GET, s.base + "/open-items/summary")
        XCTAssertEqual(anonymous.status, .unauthorized)
    }
}
