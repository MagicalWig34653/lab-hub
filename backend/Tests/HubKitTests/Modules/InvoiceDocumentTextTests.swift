import XCTVapor
@testable import HubKit
@testable import HubModuleInvoice

/// Card 694E14F5: opening and closing text suggested by the company, unit, headings, service date as a day or a month (mandatory to finalize an invoice), and the same
/// through MCP. Synthetic data only.
final class InvoiceDocumentTextTests: InvoicePaymentTestBase, @unchecked Sendable {

    private func document(_ s: Setup, _ id: String) async throws -> [String: Any] { (try await call(app2, .GET, s.docs + "/\(id)", token: s.token)).json }
    private func settings(_ s: Setup, _ fields: [String: Any]) async throws {
        let r = try await call(app1, .PATCH, base(s.w.tenantA) + "/settings", json: fields, token: s.token)
        XCTAssertEqual(r.status, .ok, "\(r.json)")
    }

    /// § 14 Abs. 4 Nr. 6 UStG: without the date of supply an invoice gets no number; the answer names the field. Other kinds do not need it.
    func testAnInvoiceWithoutServiceDateIsNotFinalized() async throws {
        let s = try await setup()
        let id = try await draft(s, extra: ["delivery_date": NSNull()])
        assertField(try await finalize(s, id), "delivery_date", "required")
        try await aEq(try await document(s, id)["status"] as? String, "draft")
        let patched = try await call(app1, .PATCH, s.docs + "/\(id)", json: ["delivery_date": "2026-11-20"], token: s.token)
        XCTAssertEqual(patched.status, .ok, "\(patched.json)")
        try await aEq(try await finalize(s, id).json["number"] as? String, "RE-0001", "the refused attempt used no number")
        let quote = try await draft(s, kind: "quote", extra: ["delivery_date": NSNull()])
        try await aEq(try await finalize(s, quote).status, .ok)
    }

    /// § 31 Abs. 4 UStDV: the month is enough. Stored is its last day, so that every report counts the invoice in that month.
    func testServiceDateMayBeAMonth() async throws {
        let s = try await setup()
        let id = try await draft(s, extra: ["delivery_date": "2027-02-03", "delivery_period": "month"])
        var doc = try await document(s, id)
        XCTAssertEqual(doc["delivery_date"] as? String, "2027-02-28")
        XCTAssertEqual(doc["delivery_period"] as? String, "month")
        // a new date alone keeps the month, the day has to be asked for
        for (body, date, period) in [(["delivery_date": "2027-03-01"], "2027-03-31", "month"), (["delivery_date": "2027-03-05", "delivery_period": "day"], "2027-03-05", "day")] {
            let r = try await call(app1, .PATCH, s.docs + "/\(id)", json: body, token: s.token)
            XCTAssertEqual(r.json["delivery_date"] as? String, date, "\(r.json)")
            XCTAssertEqual(r.json["delivery_period"] as? String, period)
        }
        assertField(try await call(app1, .PATCH, s.docs + "/\(id)", json: ["delivery_period": "week"], token: s.token), "delivery_period", "invalid")
        // the credit note and the invoice from an order take the month over
        _ = try await call(app1, .PATCH, s.docs + "/\(id)", json: ["delivery_period": "month"], token: s.token)
        try await finalize(s, id)
        doc = (try await creditNote(s, id)).json
        XCTAssertEqual(doc["delivery_period"] as? String, "month")
        XCTAssertEqual(doc["delivery_date"] as? String, "2027-03-31")
    }

    /// Headings carry a text only, count in no total and go along when a document is continued.
    func testHeadingsAndUnits() async throws {
        let s = try await setup()
        let lines: [[String: Any]] = [["kind": "heading", "description": "Werkstatt"],
                                      ["kind": "item", "description": "Schild\nEiche, geölt", "quantity": "2", "unit": "Stk.", "unit_price": "100", "tax_rate": "19"],
                                      ["kind": "heading", "description": "Montage"],
                                      ["kind": "item", "description": "Aufbau", "quantity": "3", "unit": "Std.", "unit_price": "50", "tax_rate": "19"]]
        let id = try await draft(s, kind: "order_confirmation", extra: ["lines": lines])
        let doc = try await document(s, id)
        XCTAssertEqual(doc["net_total"] as? String, "350.00")
        let stored = try XCTUnwrap(doc["lines"] as? [[String: Any]])
        XCTAssertEqual(stored.compactMap { $0["kind"] as? String }, ["heading", "item", "heading", "item"])
        XCTAssertEqual(stored[1]["unit"] as? String, "Stk.")
        XCTAssertEqual(stored[1]["description"] as? String, "Schild\nEiche, geölt")
        assertField(try await call(app1, .POST, s.docs, json: ["document_type_id": s.types["invoice"]!, "lines": [["kind": "heading", "description": "X", "quantity": "1"]]], token: s.token),
                    "lines.0.quantity", "not_allowed")
        try await finalize(s, id)
        let invoice = try await convert(s, id, to: "invoice")
        XCTAssertEqual((invoice.json["lines"] as? [[String: Any]])?.compactMap { $0["kind"] as? String }, ["heading", "item", "heading", "item"], "\(invoice.json)")
        // headings alone are no invoice
        let empty = try await draft(s, extra: ["lines": [["kind": "heading", "description": "Nur Text"]]])
        assertField(try await finalize(s, empty), "lines", "required")
    }

    /// A new invoice starts with the texts of the company, also when it comes from an order; what is given wins, and a credit note starts without texts.
    func testTextsSuggestedByTheCompany() async throws {
        let s = try await setup()
        try await settings(s, ["header_text": "Vielen Dank für Ihren Auftrag.", "footer_text": "Mit freundlichen Grüßen"])
        let id = try await draft(s)
        let doc = try await document(s, id)
        XCTAssertEqual(doc["header_text"] as? String, "Vielen Dank für Ihren Auftrag.")
        XCTAssertEqual(doc["footer_text"] as? String, "Mit freundlichen Grüßen")
        let own = try await document(s, try await draft(s, extra: ["header_text": NSNull(), "footer_text": "Bis bald"]))
        XCTAssertTrue(own["header_text"] is NSNull)
        XCTAssertEqual(own["footer_text"] as? String, "Bis bald")
        let quote = try await document(s, try await draft(s, kind: "quote"))
        XCTAssertTrue(quote["header_text"] is NSNull, "the texts are written for invoices")

        let order = try await draft(s, kind: "order_confirmation", extra: ["header_text": "Wir bestätigen Ihren Auftrag."])
        try await finalize(s, order)
        try await aEq(try await convert(s, order, to: "invoice").json["header_text"] as? String, "Vielen Dank für Ihren Auftrag.")
        try await finalize(s, id)
        let note = try await creditNote(s, id)
        XCTAssertTrue(note.json["header_text"] is NSNull, "\(note.json)")
        XCTAssertTrue(note.json["footer_text"] is NSNull)
        // without a text of the company the invoice keeps what the order says
        try await settings(s, ["header_text": NSNull()])
        try await aEq(try await convert(s, order, to: "invoice").json["header_text"] as? String, "Wir bestätigen Ihren Auftrag.")
    }

    /// The whole way through MCP: texts of the company, an invoice with every field, the refusal without a service date.
    func testThroughMCP() async throws {
        let s = try await setup()
        let token = (try await call(app1, .POST, "api/v1/auth/api-tokens", json: ["name": "MCP Test", "scopes": InvoiceMCP.scopes, "tenant_id": s.w.tenantA], token: s.token)).json["token"] as? String ?? ""
        func tool(_ name: String, _ arguments: [String: Any]) async throws -> (error: Bool, text: String, value: [String: Any]) {
            let r = try await call(app1, .POST, "mcp", json: ["jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": ["name": name, "arguments": arguments]], token: token)
            let result = try XCTUnwrap(r.json["result"] as? [String: Any], "\(r.json)")
            let text = ((result["content"] as? [[String: Any]])?.first?["text"] as? String) ?? ""
            return (result["isError"] as? Bool ?? false, text, (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] ?? [:])
        }
        let sender = try await tool("invoice_update_sender", ["header_text": "Guten Tag,\nwir berechnen:", "footer_text": "Danke", "vat_id": "DE123456789", "country": "DE"])
        XCTAssertEqual(sender.value["header_text"] as? String, "Guten Tag,\nwir berechnen:", sender.text)
        let customer = try await tool("invoice_update_customer", ["customer_id": s.contact, "street": "Musterweg 1", "postal_code": "12345", "city": "Musterstadt", "country": "DE"])
        XCTAssertFalse(customer.error, customer.text)
        let lines: [[String: Any]] = [["kind": "heading", "description": "Montage"], ["kind": "item", "description": "Aufbau\nmit Anfahrt", "quantity": "3", "unit": "Std.", "unit_price": "50", "tax_rate": "19"]]
        let created = try await tool("invoice_create_document", ["kind": "invoice", "customer_id": s.contact, "lines": lines])
        XCTAssertEqual(created.value["header_text"] as? String, "Guten Tag,\nwir berechnen:", created.text)
        let id = try XCTUnwrap(created.value["id"] as? String, created.text)
        let refused = try await tool("invoice_finalize_document", ["document_id": id])
        XCTAssertTrue(refused.error)
        XCTAssertTrue(refused.text.contains("delivery_date"), refused.text)
        let changed = try await tool("invoice_update_document", ["document_id": id, "delivery_date": "2026-12-01", "delivery_period": "month"])
        XCTAssertEqual(changed.value["delivery_date"] as? String, "2026-12-31", changed.text)
        // Card F2804795: the revision read before that change is refused, the draft stays
        let read = try XCTUnwrap(created.value["rev"] as? Int), current = try XCTUnwrap(changed.value["rev"] as? Int)
        let stale = try await tool("invoice_finalize_document", ["document_id": id, "rev": read])
        XCTAssertTrue(stale.error)
        XCTAssertTrue(stale.text.contains("precondition_failed"), stale.text)
        let kept = try await tool("invoice_get_document", ["document_id": id])
        XCTAssertEqual(kept.value["status"] as? String, "draft", kept.text)
        let final = try await tool("invoice_finalize_document", ["document_id": id, "rev": current])
        XCTAssertEqual(final.value["status"] as? String, "final", final.text)
    }
}
