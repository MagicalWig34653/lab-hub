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
            for item in items(list) {
                XCTAssertEqual(item["payment_state"] as? String, (item["id"] as? String) == overdue ? "overdue" : "open")
            }
        }
        let invalid = try await call(app1, .GET, s.base + "/open-items?filter=paid", token: s.token)
        assertField(invalid, "filter", "invalid")
    }

    func testAKF6FF6C6457_DocumentListReflectsPaymentAndCreditAcrossInstances() async throws {
        let s = try await setup()
        let paid = try await invoice(s, extra: ["due_date": day(-10)])
        let credited = try await invoice(s, extra: ["due_date": day(-10)])
        let draftID = try await draft(s)
        let quote = try await draft(s, kind: "quote")
        let finalQuote = try await finalize(s, quote)
        XCTAssertEqual(finalQuote.status, .ok)

        let note = try await creditNote(s, credited)
        XCTAssertEqual(note.status, .created)
        let noteID = try XCTUnwrap(note.json["id"] as? String)
        let finalNote = try await finalize(s, noteID)
        XCTAssertEqual(finalNote.status, .ok)

        let receipt = try await call(app1, .POST, s.docs + "/\(paid)/payments", json: ["amount": "119", "paid_on": day(0)], token: s.token)
        XCTAssertEqual(receipt.status, .created)
        let allocations = try XCTUnwrap(receipt.json["allocations"] as? [[String: Any]])
        let paymentID = try XCTUnwrap(allocations.first?["payment_id"] as? String)
        let reader = try await addUser("member", handle: "list-reader", tenant: s.w.tenantA, by: s.w.alice)
        let list = try await call(app2, .GET, s.docs, token: reader.token)
        XCTAssertEqual(list.status, .ok)
        let states = Dictionary(uniqueKeysWithValues: items(list).compactMap { item -> (String, String)? in
            guard let id = item["id"] as? String, let state = item["payment_state"] as? String else { return nil }
            return (id, state)
        })
        XCTAssertEqual(states, [paid: "settled", credited: "credited"])
        XCTAssertEqual(Set(items(list).compactMap { $0["id"] as? String }), Set([paid, credited, draftID, quote, noteID]))

        let removed = try await call(app1, .DELETE, s.docs + "/\(paid)/payments/\(paymentID)", token: s.token)
        XCTAssertEqual(removed.status, .ok)
        let refreshed = try await call(app2, .GET, s.docs + "?kind=invoice&status=final", token: reader.token)
        XCTAssertEqual(refreshed.status, .ok)
        XCTAssertEqual(items(refreshed).first { $0["id"] as? String == paid }?["payment_state"] as? String, "overdue")

        let denied = try await addUser("customer_viewer", handle: "list-viewer", tenant: s.w.tenantA, by: s.w.alice)
        let forbidden = try await call(app2, .GET, s.docs, token: denied.token)
        XCTAssertEqual(forbidden.status, .forbidden)
    }

    /// AK-F6-FF6C6457: the balance of an opened invoice names the same state as the list; `payment_status` keeps its values.
    func testAKF6FF6C6457_BalanceNamesTheSameStateAsTheList() async throws {
        let s = try await setup()
        let unpaid = try await invoice(s, extra: ["due_date": day(-10)])
        let partlyPaid = try await invoice(s, extra: ["due_date": day(-10)])
        let paid = try await invoice(s, extra: ["due_date": day(-10)])
        let credited = try await invoice(s, extra: ["due_date": day(-10)])
        let notDue = try await invoice(s, extra: ["due_date": day(30)])
        for (id, amount) in [(partlyPaid, "20"), (paid, "119")] {
            let receipt = try await call(app1, .POST, s.docs + "/\(id)/payments", json: ["amount": amount, "paid_on": day(0)], token: s.token)
            XCTAssertEqual(receipt.status, .created, "\(receipt.json)")
            XCTAssertEqual(receipt.json["payment_state"] as? String, id == paid ? "settled" : "overdue")
        }
        let note = try await creditNote(s, credited)
        XCTAssertEqual(note.status, .created, "\(note.json)")
        let finalNote = try await finalize(s, try XCTUnwrap(note.json["id"] as? String))
        XCTAssertEqual(finalNote.status, .ok, "\(finalNote.json)")

        let list = try await call(app2, .GET, s.docs + "?kind=invoice", token: s.token)
        XCTAssertEqual(list.status, .ok, "\(list.json)")
        for (id, state, status) in [(unpaid, "overdue", "open"), (partlyPaid, "overdue", "partial"), (paid, "settled", "settled"),
                                    (credited, "credited", "settled"), (notDue, "open", "open")] {
            let balance = try await balance(s, id)
            XCTAssertEqual(balance["payment_state"] as? String, state)
            XCTAssertEqual(balance["payment_status"] as? String, status)
            XCTAssertEqual(items(list).first { $0["id"] as? String == id }?["payment_state"] as? String, state)
        }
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
        let documents = try await call(app2, .GET, "api/v1/tenants/\(tenantB)/invoice/documents", token: s.token)
        XCTAssertEqual(documents.status, .ok)
        XCTAssertTrue(items(documents).isEmpty)
        let anonymous = try await call(app1, .GET, s.base + "/open-items/summary")
        XCTAssertEqual(anonymous.status, .unauthorized)
    }
}
