import XCTVapor
@testable import HubKit
@testable import HubModuleInvoice

/// Card 87A186A3 "write an invoice": due date, payments on the invoice, credit note of a part, first number of a series, and the same through MCP. Synthetic data only.
final class InvoiceWriteTests: InvoicePaymentTestBase, @unchecked Sendable {

    private func document(_ s: Setup, _ id: String) async throws -> [String: Any] { (try await call(app2, .GET, s.docs + "/\(id)", token: s.token)).json }
    private func pay(_ s: Setup, _ id: String, _ body: [String: Any], token: String? = nil, headers: [String: String] = [:]) async throws -> Resp {
        try await call(app1, .POST, s.docs + "/\(id)/payments", json: body, token: token ?? s.token, headers: headers)
    }

    /// A new invoice is due after the term of the company, also when it comes from an order; a given date or an explicit "no date" wins.
    func testInvoiceIsDueAfterTheTermOfTheCompany() async throws {
        let s = try await setup()
        try await aEq(try await document(s, try await draft(s))["due_date"] as? String, "2026-12-07", "14 days without a setting")
        let set = try await call(app1, .PATCH, base(s.w.tenantA) + "/settings", json: ["payment_term_days": 30], token: s.token)
        XCTAssertEqual(set.status, .ok, "\(set.json)")
        try await aEq(try await document(s, try await draft(s))["due_date"] as? String, "2026-12-23")
        try await aEq(try await document(s, try await draft(s, extra: ["due_date": "2026-11-23"]))["due_date"] as? String, "2026-11-23")
        let none = try await document(s, try await draft(s, extra: ["due_date": NSNull()]))
        XCTAssertTrue(none["due_date"] is NSNull)
        let quoteID = try await draft(s, kind: "quote")
        let quote = try await document(s, quoteID)
        XCTAssertTrue(quote["due_date"] is NSNull, "a quote is not due")

        try await finalize(s, quoteID)
        let order = try await convert(s, quoteID, to: "order_confirmation")
        XCTAssertTrue(order.json["due_date"] is NSNull)
        let orderID = try XCTUnwrap(order.json["id"] as? String)
        try await finalize(s, orderID)
        let fromOrder = try await convert(s, orderID, to: "invoice")
        XCTAssertEqual(fromOrder.json["due_date"] as? String, "2026-12-24")
        // A credit note is due at once: its e-invoice needs a date.
        let note = try await creditNote(s, try await invoice(s))
        XCTAssertEqual(note.json["due_date"] as? String, "2026-11-24")
    }

    /// The new form shows totals before anything is stored; nothing is written.
    func testTotalsOfANewDocument() async throws {
        let s = try await setup()
        let line: [String: Any] = ["kind": "item", "description": "Flyer A5", "quantity": "500", "unit_price": "0.24", "tax_rate": "19"]
        let r = try await call(app1, .POST, s.docs + "/calculate", json: ["lines": [line]], token: s.token)
        XCTAssertEqual(r.status, .ok, "\(r.json)")
        XCTAssertEqual(r.json["gross_total"] as? String, "142.80")
        XCTAssertEqual(r.json["currency"] as? String, "EUR")
        assertField(try await call(app1, .POST, s.docs + "/calculate", json: [String: Any](), token: s.token), "lines", "required")
        let advisor = try await addUser("tax_advisor", handle: "write_advisor", tenant: s.w.tenantA, by: s.w.alice)
        try await aEq((try await call(app1, .POST, s.docs + "/calculate", json: ["lines": [line]], token: advisor.token)).status, .forbidden)
        try await aEq(try await count("invoice_documents"), 0)
    }

    /// Partial payment, rest, taking back: one call each, and the balance follows.
    func testPaymentsOnTheInvoice() async throws {
        let s = try await setup()
        let id = try await invoice(s, "1190")
        let first = try await pay(s, id, ["amount": "500", "paid_on": "2026-12-01", "method": "bank_transfer"])
        XCTAssertEqual(first.status, .created, "\(first.json)")
        XCTAssertEqual(first.json["total_balance"] as? String, "690.00")
        XCTAssertEqual(first.json["payment_status"] as? String, "partial")
        let allocation = try XCTUnwrap((first.json["allocations"] as? [[String: Any]])?.first)
        XCTAssertEqual(allocation["method"] as? String, "bank_transfer")
        XCTAssertEqual(allocation["paid_on"] as? String, "2026-12-01")

        // More than is open is refused and leaves no payment behind; with the flag it is an overpayment.
        assertField(try await pay(s, id, ["amount": "700", "paid_on": "2026-12-02"]), "amount", "exceeds_open_amount")
        try await aEq(try await count("invoice_payments"), 1)
        // The same request twice is one payment.
        for _ in 0..<2 {
            let rest = try await pay(s, id, ["amount": "690", "paid_on": "2026-12-02", "method": "cash"], headers: ["Idempotency-Key": "pay-rest"])
            XCTAssertEqual(rest.json["payment_status"] as? String, "settled", "\(rest.json)")
        }
        try await aEq(try await count("invoice_payments"), 2)
        let contact = try await scalar("SELECT count(*) AS v FROM invoice_payments WHERE contact_id = '\(s.contact)'", as: Int64.self)
        XCTAssertEqual(contact, 2, "the payment knows the customer")

        let payment = try XCTUnwrap(allocation["payment_id"] as? String)
        let back = try await call(app2, .DELETE, s.docs + "/\(id)/payments/\(payment)", token: s.token)
        XCTAssertEqual(back.status, .ok, "\(back.json)")
        XCTAssertEqual(back.json["total_balance"] as? String, "500.00")
        XCTAssertEqual((back.json["allocations"] as? [[String: Any]])?.count, 1)
        try await aEq(try await count("invoice_payments", where: "voided_at IS NOT NULL"), 1)
        try await aEq((try await call(app1, .DELETE, s.docs + "/\(id)/payments/\(payment)", token: s.token)).status, .notFound, "only once")
        let over = try await pay(s, id, ["amount": "600", "paid_on": "2026-12-03", "overpayment": true])
        XCTAssertEqual(over.json["payment_status"] as? String, "overpaid", "\(over.json)")
        XCTAssertEqual(over.json["total_balance"] as? String, "-100.00")
    }

    /// A bank payment that covers more than this invoice stays when it is taken off the invoice.
    func testTakingBackKeepsAPaymentThatCoversMore() async throws {
        let s = try await setup()
        let a = try await invoice(s), b = try await invoice(s)
        let shared = try await payment(s, "238")
        for id in [a, b] { try await aEq((try await allocate(s, shared, id, "119")).status, .created) }
        let back = try await call(app1, .DELETE, s.docs + "/\(a)/payments/\(shared)", token: s.token)
        XCTAssertEqual(back.json["payment_status"] as? String, "open", "\(back.json)")
        try await aEq(try await count("invoice_payments", where: "voided_at IS NOT NULL"), 0)
        try await aEq(try await balance(s, b)["payment_status"] as? String, "settled")
    }

    func testPaymentRightsAndStates() async throws {
        let s = try await setup()
        let id = try await invoice(s)
        let member = try await addUser("member", handle: "write_member", tenant: s.w.tenantA, by: s.w.alice)
        try await aEq((try await pay(s, id, ["amount": "1", "paid_on": "2026-12-01"], token: member.token)).status, .forbidden)
        try await aEq((try await call(app1, .DELETE, s.docs + "/\(id)/payments/\(UUID().uuidString)", token: member.token)).status, .forbidden)
        assertConflict(try await pay(s, try await draft(s), ["amount": "1", "paid_on": "2026-12-01"]), "document_not_final")
        try await aEq((try await pay(s, UUID().uuidString, ["amount": "1", "paid_on": "2026-12-01"])).status, .notFound)
        assertField(try await pay(s, id, ["paid_on": "2026-12-01"]), "amount", "required")
        assertField(try await pay(s, id, ["amount": "1", "paid_on": "2026-12-01", "direction": "out"]), "direction", "unknown_field")
        try await aEq(try await count("invoice_payments"), 0)
    }

    /// First number of every year and the next number of the running year are two things: a change from another program continues there and starts over next year.
    func testNextNumberContinuesTheRunningYearOnly() async throws {
        let s = try await setup()
        let year = try await scalar("SELECT extract(year FROM (now() AT TIME ZONE 'UTC'))::int AS v", as: Int.self)
        let created = try await series(s.w, code: "yearly", format: "{YYYY}-{N:3}", extra: ["start_number": 100, "next_number": 157])
        XCTAssertEqual(created.status, .created, "\(created.json)")
        XCTAssertEqual(created.json["start_number"] as? Int, 100)
        XCTAssertEqual(created.json["next_number_preview"] as? String, "\(year)-157")
        let id = try XCTUnwrap(created.json["id"] as? String)
        func number(_ date: String) async throws -> String? {
            (try await finalize(s, try await draft(s, extra: ["series_id": id, "issue_date": date]))).json["number"] as? String
        }
        try await aEq(try await number("\(year)-12-31"), "\(year)-157")
        try await aEq(try await number("\(year + 1)-01-01"), "\(year + 1)-100")
        // Changing the first number applies to new years; a year that already counts keeps counting without a gap.
        let changed = try await call(app1, .PATCH, base(s.w.tenantA) + "/series/\(id)", json: ["start_number": 500], token: s.token)
        XCTAssertEqual(changed.status, .ok, "\(changed.json)")
        try await aEq(try await number("\(year + 1)-01-02"), "\(year + 1)-101")
        try await aEq(try await number("\(year + 2)-01-01"), "\(year + 2)-500")
        for bad: Any in [0, "5", NSNull()] {
            try await aEq((try await call(app1, .PATCH, base(s.w.tenantA) + "/series/\(id)", json: ["start_number": bad], token: s.token)).status, .unprocessableEntity, "\(bad)")
        }
        // A series without numbers follows the first number at once.
        let fresh = try await series(s.w, code: "fresh", format: "{YYYY}-{N:3}")
        XCTAssertEqual(fresh.json["next_number"] as? Int, 1)
        let later = try await call(app1, .PATCH, base(s.w.tenantA) + "/series/\(fresh.json["id"] as! String)", json: ["start_number": 100], token: s.token)
        XCTAssertEqual(later.json["next_number_preview"] as? String, "\(year)-100", "\(later.json)")
    }

    /// Series created before the column existed get their first number back from the audit entry.
    func testMigrationKeepsTheFirstNumberOfExistingSeries() async throws {
        let s = try await setup()
        let id = (try await series(s.w, code: "old", format: "{YYYY}-{N:3}", extra: ["start_number": 100])).json["id"] as! String
        let database = app1.db(.psql)
        try await CreateInvoiceSeriesStart().revert(on: database)
        try await CreateInvoiceSeriesStart().prepare(on: database)
        try await aEq(try await scalar("SELECT start_number AS v FROM invoice_series WHERE id = '\(id)'", as: Int64.self), 100)
        try await aEq(try await count("invoice_series", where: "start_number <> 1"), 1)
    }

    // MARK: MCP

    private func tool(_ token: String, _ name: String, _ arguments: [String: Any] = [:]) async throws -> [String: Any] {
        let r = try await call(app1, .POST, "mcp", json: ["jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": ["name": name, "arguments": arguments] as [String: Any]], token: token)
        XCTAssertEqual(r.status, .ok, "\(r.json)")
        return (r.json["result"] as? [String: Any])?["structuredContent"] as? [String: Any] ?? [:]
    }

    /// The whole way through MCP: write, change, finalize, partial payment, taking back, credit note of a part.
    func testWholeWayThroughMCP() async throws {
        let s = try await setup()
        let scopes = ["invoice.documents.read", "invoice.documents.write", "invoice.documents.finalize", "invoice.payments.read", "invoice.payments.write"]
        let created = try await call(app1, .POST, "api/v1/auth/api-tokens", json: ["name": "MCP Test", "scopes": scopes, "tenant_id": s.w.tenantA], token: s.token)
        let t = try XCTUnwrap(created.json["token"] as? String, "\(created.json)")
        let line: [String: Any] = ["kind": "item", "description": "Beratung", "quantity": "10", "unit": "Std.", "unit_price": "100", "tax_rate": "19"]
        let draft = try await tool(t, "invoice_create_document", ["kind": "invoice", "customer_id": s.contact, "issue_date": "2026-12-01", "delivery_date": "2026-12-01", "lines": [line]])
        XCTAssertEqual(draft["gross_total"] as? String, "1190.00", "\(draft)")
        XCTAssertEqual(draft["due_date"] as? String, "2026-12-15")
        let id = try XCTUnwrap(draft["id"] as? String), rev = try XCTUnwrap(draft["rev"] as? Int)
        let changed = try await tool(t, "invoice_update_document", ["document_id": id, "rev": rev, "due_date": "2026-12-31", "buyer_reference": "04011000-12345-03"])
        XCTAssertEqual(changed["due_date"] as? String, "2026-12-31", "\(changed)")
        let stale = try await tool(t, "invoice_update_document", ["document_id": id, "rev": rev, "due_date": "2026-12-30"])
        XCTAssertEqual((stale["error"] as? [String: Any])?["code"] as? String, "precondition_failed", "\(stale)")
        let warning = try await tool(t, "invoice_finalize_document", ["document_id": id])["error"] as? [String: Any]
        XCTAssertEqual(warning?["code"] as? String, "finalization_confirmation_required")
        XCTAssertTrue((warning?["errors"] as? [[String: String]] ?? []).contains(["field": "sender.vat_id", "code": "required"]))
        try await aEq(try await document(s, id)["status"] as? String, "draft")
        let final = try await tool(t, "invoice_finalize_document", ["document_id": id, "allow_without_einvoice": true])
        XCTAssertEqual(final["number"] as? String, "RE-0001", "\(final)")

        let paid = try await tool(t, "invoice_record_payment", ["document_id": id, "amount": "500.00", "paid_on": "2026-12-10"])
        XCTAssertEqual(paid["total_balance"] as? String, "690.00", "\(paid)")
        let open = try await tool(t, "invoice_list_open_invoices")
        XCTAssertEqual((open["items"] as? [[String: Any]])?.compactMap { $0["open_amount"] as? String }, ["690.00"], "\(open)")
        let payment = try XCTUnwrap((paid["allocations"] as? [[String: Any]])?.first?["payment_id"] as? String)
        let back = try await tool(t, "invoice_take_back_payment", ["document_id": id, "payment_id": payment])
        XCTAssertEqual(back["payment_status"] as? String, "open", "\(back)")

        let credit = try await tool(t, "invoice_convert_document", ["document_id": id, "kind": "credit_note", "issue_date": "2026-12-11"])
        XCTAssertEqual(credit["gross_total"] as? String, "-1190.00", "\(credit)")
        let creditID = try XCTUnwrap(credit["id"] as? String)
        var part = line
        part["quantity"] = "-4"
        let reduced = try await tool(t, "invoice_update_document", ["document_id": creditID, "lines": [part]])
        XCTAssertEqual(reduced["gross_total"] as? String, "-476.00", "\(reduced)")
        let note = try await tool(t, "invoice_finalize_document", ["document_id": creditID])
        XCTAssertEqual(note["number"] as? String, "GS-0001", "\(note)")
        let balance = try await tool(t, "invoice_get_balance", ["document_id": id])
        XCTAssertEqual(balance["credited"] as? String, "476.00", "\(balance)")
        XCTAssertEqual(balance["total_balance"] as? String, "714.00")
        let list = try await tool(t, "invoice_list_documents", ["kind": "credit_note"])
        XCTAssertEqual((list["items"] as? [[String: Any]])?.compactMap { $0["customer"] as? String }, ["Kunde AG"], "\(list)")
        let pending = try await tool(t, "invoice_get_xrechnung", ["document_id": id])
        XCTAssertEqual((pending["error"] as? [String: Any])?["code"] as? String, "render_pending", "no worker in this test: \(pending)")
        let wrong = try await tool(t, "invoice_create_document", ["kind": "credit_note", "customer_id": s.contact, "lines": [line]])
        XCTAssertEqual((wrong["error"] as? [String: Any])?["code"] as? String, "invalid_arguments", "\(wrong)")
    }
}
