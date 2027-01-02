import Vapor
import Fluent
import SQLKit
import HubCore

// Card 87A186A3: documents and payments for agents, with the rights of the pages. Pure adapters: `InvoiceDocuments`, `InvoiceLinks` and `InvoicePayments`
// hold the rules. A document is always written as a draft; only finalizing gives it a number, and that has its own scope.

private struct DocumentRow: Encodable {
    let id: UUID, kind: String, status: String, number: String?, customer: String?, issue_date: String, due_date: String?, gross_total: String, open_amount: String?, currency: String
}
private struct DraftRemoval: Encodable { let result: String }
private struct XRechnungFile: Encodable { let file_name: String, xml: String }

extension InvoiceMCP {
    static let readDocuments = "invoice.documents.read", writeDocuments = "invoice.documents.write", finalizeDocuments = "invoice.documents.finalize"
    static let readPayments = "invoice.payments.read", writePayments = "invoice.payments.write"
    static let documentScopes = [readDocuments, writeDocuments, finalizeDocuments, readPayments, writePayments]

    private static let kinds = ["quote", "order_confirmation", "delivery_note", "invoice", "credit_note"]
    /// Document fields an agent may write, as in the form; `customer_id` stands for `contact_id`.
    private static let documentFields: Set<String> = ["customer_id", "issue_date", "due_date", "delivery_date", "delivery_period", "buyer_reference", "header_text", "footer_text", "note", "lines"]
    private static let documentProperties = """
        "customer_id":{"type":"string","format":"uuid"},"issue_date":{"type":"string","description":"YYYY-MM-DD; default today."},
        "due_date":{"type":["string","null"],"description":"YYYY-MM-DD. For an invoice the payment is due then (default: the payment term of the company), for a quote it is valid until then."},
        "delivery_date":{"type":["string","null"],"description":"Date of delivery or service, YYYY-MM-DD. An invoice cannot be finalized without it."},
        "delivery_period":{"type":"string","enum":["day","month"],"default":"day","description":"month: only the month of delivery_date counts and is printed."},
        "buyer_reference":{"type":["string","null"],"maxLength":200,"description":"Routing ID (Leitweg-ID) or order reference of the customer; without it there is no XRechnung."},
        "header_text":{"type":["string","null"],"maxLength":5000,"description":"Text above the lines. A new invoice without it starts with the text of the company (invoice_update_sender)."},
        "footer_text":{"type":["string","null"],"maxLength":5000,"description":"Text below the totals; default as for header_text."},
        "note":{"type":["string","null"],"maxLength":5000,"description":"Internal note, never printed."},
        "lines":{"type":"array","maxItems":500,"description":"All lines; replaces the stored ones.","items":{"type":"object","additionalProperties":false,"required":["kind","description"],"properties":{
          "kind":{"type":"string","enum":["item","heading","text"],"description":"heading: groups the lines below it. text: a line without an amount."},
          "description":{"type":"string","maxLength":5000,"description":"The first line is printed as the title, further lines below it."},
          "quantity":{"type":"string","description":"Decimal string, e.g. \\"2.5\\"."},"unit":{"type":["string","null"],"maxLength":20,"description":"e.g. Stk., Std., Tage, pauschal, m², kg; the e-invoice carries the matching code."},
          "unit_price":{"type":"string","description":"Net price as a decimal string, e.g. \\"1190.00\\"."},"tax_rate":{"type":"string","description":"Percent as a decimal string, e.g. \\"19\\"."},
          "discount_kind":{"type":["string","null"],"enum":["percent","amount",null]},"discount_value":{"type":["string","null"]}}}}
        """
    private static let documentID = #""document_id":{"type":"string","format":"uuid"}"#
    private static let documentIDSchema = "{\"type\":\"object\",\"additionalProperties\":false,\"required\":[\"document_id\"],\"properties\":{\(documentID)}}"

    private static func text(_ json: String) -> Data { Data(json.utf8) }

    /// The arguments as the body of the route.
    private static func body(_ a: MCPArguments, excluding: Set<String>, type: UUID? = nil) throws -> (fields: [String: InvoiceJSON], children: InvoiceDocuments.Children) {
        let data = try a.json(excluding: excluding)
        guard var fields = try? JSONDecoder().decode([String: InvoiceJSON].self, from: data) else { throw InvoiceError.invalid("body") }
        fields["contact_id"] = fields.removeValue(forKey: "customer_id")
        if let type { fields["document_type_id"] = .string(type.uuidString) }
        return (fields, try InvoiceDocuments.children(data, fields))
    }

    /// The first active document type of a kind, as the pages choose it.
    private static func type(_ kind: String, tenant: UUID, on s: any SQLDatabase) async throws -> UUID {
        guard let row = try await s.raw("""
            SELECT id FROM invoice_document_types WHERE tenant_id = \(bind: tenant) AND kind = \(bind: kind) AND active ORDER BY lower(name), id LIMIT 1
            """).first() else { throw InvoiceError.invalid("kind", "no_document_type") }
        return try row.decode(column: "id", as: UUID.self)
    }

    /// One row of `invoice_list_documents`, with the same fields as `DocumentRow`.
    private static var documentRowJSON: SQLQueryString {
        """
        jsonb_strip_nulls(jsonb_build_object('id', upper(r.id::text), 'kind', r.kind, 'status', r.status, 'number', r.number,
          'customer', coalesce(r.recipient->>'display_name', (SELECT c.display_name FROM contacts c WHERE c.tenant_id = r.tenant_id AND c.id = r.contact_id AND c.deleted_at IS NULL)),
          'issue_date', r.issue_date::text, 'due_date', r.due_date::text, 'gross_total', round(r.gross_total, 2)::text,
          'open_amount', (SELECT round(b.remaining, 2)::text FROM (\(unsafeRaw: InvoicePayments.balances)) b
                          WHERE b.tenant_id = r.tenant_id AND b.id = r.id AND b.kind = 'invoice' AND b.status = 'final'),
          'currency', r.currency))::text
        """
    }

    private static func rows(_ condition: SQLQueryString, limit: Int, tenant: UUID, on s: any SQLDatabase) async throws -> LimitedList<DocumentRow> {
        var q: SQLQueryString = """
            SELECT r.id, r.kind, r.status, r.number, r.issue_date::text AS issue, r.due_date::text AS due, round(r.gross_total, 2)::text AS gross, r.currency,
              coalesce(r.recipient->>'display_name', (SELECT c.display_name FROM contacts c WHERE c.tenant_id = r.tenant_id AND c.id = r.contact_id AND c.deleted_at IS NULL)) AS customer,
              round(b.remaining, 2)::text AS remaining
            FROM invoice_documents r LEFT JOIN (\(unsafeRaw: InvoicePayments.balances)) b ON b.id = r.id AND b.kind = 'invoice' AND b.status = 'final'
            WHERE r.tenant_id = \(bind: tenant)
            """
        q += condition
        return try await LimitedList(q, on: s, limit: limit) { rows in
            try rows.map { r in
                DocumentRow(id: try r.decode(column: "id", as: UUID.self), kind: try r.decode(column: "kind", as: String.self), status: try r.decode(column: "status", as: String.self),
                            number: try r.decode(column: "number", as: String?.self), customer: try r.decode(column: "customer", as: String?.self),
                            issue_date: try r.decode(column: "issue", as: String.self), due_date: try r.decode(column: "due", as: String?.self),
                            gross_total: try r.decode(column: "gross", as: String.self), open_amount: try r.decode(column: "remaining", as: String?.self),
                            currency: try r.decode(column: "currency", as: String.self))
            }
        }
    }

    static func documentTools(store: @escaping @Sendable (any SQLDatabase) throws -> any ObjectStore) -> [MCPTool] { [
        MCPTool(name: "invoice_list_documents", title: "List documents",
                description: "Quotes, orders, delivery notes, invoices and credit notes, newest first unless sort says otherwise. Filtering and sorting run over all documents; total counts the matches. "
                    + "state: draft, open (unpaid, partly paid included), overdue, paid, cancelled (cancelled or fully credited), final (finished quote, order, delivery note or credit note). "
                    + "has_more is true if more documents match; pass next_offset as offset.",
                scope: readDocuments, permission: "invoice.document.read", readOnly: true, inputSchema: """
                {"type":"object","additionalProperties":false,"properties":{"kind":{"type":"string","enum":["quote","order_confirmation","delivery_note","invoice","credit_note"]},
                "status":{"type":"string","enum":["draft","final"]},"state":{"type":"array","items":{"type":"string","enum":["draft","open","overdue","paid","cancelled","final"]}},
                "customer_id":{"type":"string","format":"uuid"},"number":{"type":"string","maxLength":100,"description":"Exact document number."},
                "query":{"type":"string","maxLength":200,"description":"Part of the number, customer name or text."},
                "unpaid":{"type":"string","enum":["open","overdue","due_soon"],"description":"Only finished invoices with an open amount."},
                "from":{"type":"string","description":"Document date from, YYYY-MM-DD."},"to":{"type":"string","description":"Document date to, YYYY-MM-DD."},
                "min":{"type":"string","description":"Smallest gross total, decimal string."},"max":{"type":"string","description":"Largest gross total, decimal string."},
                "sort":{"type":"string","enum":["created","date","number","kind","customer","total","state","due"]},"order":{"type":"string","enum":["asc","desc"]},
                "limit":{"type":"integer","minimum":1,"maximum":200,"default":50},"offset":{"type":"integer","minimum":0}}}
                """) { ctx, a in
            try a.only(["kind", "status", "state", "customer_id", "number", "query", "unpaid", "from", "to", "min", "max", "sort", "order", "limit", "offset"])
            var filter = DocumentFilter()
            if let kind = try a.string("kind") { filter.kinds = [kind] }
            filter.status = try a.string("status")
            if let status = filter.status, !["draft", "final"].contains(status) { throw InvoiceError.invalid("status") }
            filter.states = try a.stringList("state")
            if let customer = try a.uuid("customer_id") { filter.contacts = [customer] }
            filter.number = try a.string("number", max: 100)
            filter.q = try a.string("query", max: 200, min: 0)
            filter.unpaid = try a.string("unpaid")
            filter.from = try a.string("from"); filter.to = try a.string("to")
            filter.min = try a.string("min"); filter.max = try a.string("max")
            let json = try await InvoiceTables.documents(filter, page: try tablePage(a, defaultLimit: 50, maxLimit: 200), tenant: ctx.tenant,
                                                         canSeePayments: ctx.permissions.contains("invoice.payment.read"), item: documentRowJSON, on: try sql(ctx.db))
            return Data(json.utf8)
        },
        MCPTool(name: "invoice_get_document", title: "Get a document", description: "One document with its lines, totals and texts. filed_document_id: the document it is filed as in docs.",
                scope: readDocuments, permission: "invoice.document.read", readOnly: true, inputSchema: documentIDSchema) { ctx, a in
            try a.only(["document_id"])
            let id = try a.requiredUUID("document_id")
            let json = try await InvoiceDocuments.fetch(id, tenant: ctx.tenant, on: try sql(ctx.db))
            let filing = try await sql(ctx.db).raw("SELECT document_id FROM document_filings WHERE tenant_id = \(bind: ctx.tenant) AND record_type = 'invoice.document' AND record_id = \(bind: id)")
                .first()?.decode(column: "document_id", as: UUID?.self)
            guard let filing, let filed = try await ctx.links("invoice.document", id).first(where: { $0.to_id == filing }),
                  var object = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any] else { return text(json) }
            object["filed_document_id"] = filed.to_id.uuidString.lowercased()
            return try JSONSerialization.data(withJSONObject: object)
        },
        MCPTool(name: "invoice_create_document", title: "Write a document",
                description: "Writes a draft: an invoice, a quote, an order or a delivery note. The server calculates the totals. The draft has no number until invoice_finalize_document. "
                    + "To invoice an order or to write a credit note use invoice_convert_document.",
                scope: writeDocuments, permission: "invoice.document.create", readOnly: false, inputSchema: """
                {"type":"object","additionalProperties":false,"required":["kind","customer_id","lines"],"properties":{"kind":{"type":"string","enum":["quote","order_confirmation","delivery_note","invoice"]},
                \(documentProperties)}}
                """) { ctx, a in
            try a.only(documentFields.union(["kind"]))
            let kind = try a.requiredString("kind")
            guard kinds.contains(kind), kind != "credit_note" else { throw InvoiceError.invalid("kind") }
            _ = try a.requiredUUID("customer_id")
            return text(try await invoiceTransaction(ctx.db) { s in
                let (fields, children) = try body(a, excluding: ["kind"], type: try await type(kind, tenant: ctx.tenant, on: s))
                return try await InvoiceDocuments.insert(fields, children, InvoiceCaller(ctx), on: s)
            })
        },
        MCPTool(name: "invoice_update_document", title: "Change a draft",
                description: "Changes only the given fields of a draft; lines replaces all lines. A finished document cannot be changed. Pass rev from the last read so that no other change is overwritten.",
                scope: writeDocuments, permission: "invoice.document.update", readOnly: false, inputSchema: """
                {"type":"object","additionalProperties":false,"required":["document_id"],"properties":{\(documentID),"rev":{"type":"integer","minimum":1},\(documentProperties)}}
                """) { ctx, a in
            try a.only(documentFields.union(["document_id", "rev"]))
            let id = try a.requiredUUID("document_id"), rev = try a.int("rev", in: 1...Int(Int32.max))
            let (fields, children) = try body(a, excluding: ["document_id", "rev"])
            return text(try await invoiceTransaction(ctx.db) { s in try await InvoiceDocuments.modify(id, fields, children, ifMatch: rev, InvoiceCaller(ctx), on: s) })
        },
        MCPTool(name: "invoice_convert_document", title: "Continue with a document",
                description: "Writes the next draft from a finished document: quote to order_confirmation, delivery_note or invoice; order to delivery_note or invoice; delivery note to invoice; "
                    + "invoice to credit_note. The credit note takes over all lines with negative quantities; for a part, change the quantities with invoice_update_document before finalizing. "
                    + "Before a credit_note, tell the person the number of the invoice and ask whether to credit it, then pass confirmed: true; without it nothing is written.",
                scope: writeDocuments, permission: "invoice.document.create", readOnly: false, inputSchema: """
                {"type":"object","additionalProperties":false,"required":["document_id","kind"],"properties":{\(documentID),
                "kind":{"type":"string","enum":["order_confirmation","delivery_note","invoice","credit_note"]},"issue_date":{"type":"string","description":"YYYY-MM-DD; default today."},
                "confirmed":{"type":"boolean","default":false,"description":"Required for credit_note: the person agreed to credit this invoice."}}}
                """) { ctx, a in
            try a.only(["document_id", "kind", "issue_date", "confirmed"])
            let id = try a.requiredUUID("document_id"), kind = try a.requiredString("kind"), issue = try a.string("issue_date", max: 10)
            guard kinds.contains(kind) else { throw InvoiceError.invalid("kind") }
            guard try a.bool("confirmed") == true || kind != "credit_note" else { throw InvoiceError.invalid("confirmed", "required") }
            return text(try await invoiceTransaction(ctx.db) { s in
                var fields: [String: InvoiceJSON] = ["document_type_id": .string(try await type(kind, tenant: ctx.tenant, on: s).uuidString)]
                if let issue { fields["issue_date"] = .string(issue) }
                return try await InvoiceLinks.derive(id, fields, creditNote: kind == "credit_note", InvoiceCaller(ctx), on: s)
            })
        },
        MCPTool(name: "invoice_delete_draft", title: "Delete a draft",
                description: "Deletes a draft of any kind for good (invoice, quote, order, delivery note, credit note); ask the person first. A finished document cannot be deleted. "
                    + "Pass rev from the last read so that no change made in the meantime is lost.",
                scope: writeDocuments, permission: "invoice.document.update", readOnly: false, destructive: true, inputSchema: """
                {"type":"object","additionalProperties":false,"required":["document_id"],"properties":{\(documentID),"rev":{"type":"integer","minimum":1}}}
                """) { ctx, a in
            try a.only(["document_id", "rev"])
            let id = try a.requiredUUID("document_id"), rev = try a.int("rev", in: 1...Int(Int32.max))
            try await invoiceTransaction(ctx.db) { s in try await InvoiceDocuments.delete(id, ifMatch: rev, InvoiceCaller(ctx), on: s) }
            return try mcpResult(DraftRemoval(result: "deleted"))
        },
        MCPTool(name: "invoice_finalize_document", title: "Finalize a document",
                description: "Gives the draft its number and makes the PDF. Afterwards nobody can change or delete it; an invoice can only be corrected with a credit note. Ask the person first. "
                    + "Pass rev from the last read: if the draft was changed since, precondition_failed leaves it a draft; read it again and ask the person about the new version. "
                    + "If no e-invoice would be embedded in the PDF, finalization_confirmation_required names the reasons and leaves the draft unchanged. "
                    + "For example, sender.vat_id required means the sender VAT ID is missing in Absenderdaten (invoice_update_sender). Explain the reasons and ask the person before retrying with allow_without_einvoice: true.",
                scope: finalizeDocuments, permission: "invoice.document.finalize", readOnly: false, destructive: true, inputSchema: """
                {"type":"object","additionalProperties":false,"required":["document_id"],"properties":{\(documentID),"rev":{"type":"integer","minimum":1},
                "allow_without_einvoice":{"type":"boolean","default":false,"description":"Allow finalizing even when the PDF would have no e-invoice. Only after the person confirms the reasons given for this draft. The company e-invoice requirement still applies."}}}
                """) { ctx, a in
            try a.only(["document_id", "rev", "allow_without_einvoice"])
            let id = try a.requiredUUID("document_id"), rev = try a.int("rev", in: 1...Int(Int32.max))
            let allowed = try a.bool("allow_without_einvoice") ?? false
            return text(try await invoiceTransaction(ctx.db) { s in
                try await InvoiceDocuments.finalize(id, InvoiceCaller(ctx), ifMatch: rev, allowWithoutEInvoice: allowed, on: s)
            })
        },
        MCPTool(name: "invoice_get_xrechnung", title: "Get the XRechnung", description: "The XRechnung (XML) of a finished invoice or credit note. When available, the embedded e-invoice is already in the PDF; the XRechnung is for "
                    + "customers who ask for it, such as public authorities.",
                scope: readDocuments, permission: "invoice.document.read", readOnly: true, inputSchema: documentIDSchema) { ctx, a in
            try a.only(["document_id"])
            let s = try sql(ctx.db)
            let file = try await InvoiceEInvoiceRoutes.stored(try a.requiredUUID("document_id"), format: "xrechnung", tenant: ctx.tenant, on: s)
            var data = Data()
            for try await chunk in try await store(s).get(try ObjectKey(tenantID: ctx.tenant, sha256: file.sha)) { data.append(contentsOf: chunk.readableBytesView) }
            return try mcpResult(XRechnungFile(file_name: file.name, xml: String(decoding: data, as: UTF8.self)))
        },
        MCPTool(name: "invoice_list_open_invoices", title: "List unpaid invoices", description: "Finished invoices that are not fully paid, with the open amount, the earliest due date first. has_more is true if more invoices match.",
                scope: readPayments, permission: "invoice.payment.read", readOnly: true, inputSchema: """
                {"type":"object","additionalProperties":false,"properties":{"overdue":{"type":"boolean","default":false,"description":"Only invoices past their due date."},
                "limit":{"type":"integer","minimum":1,"maximum":200,"default":50}}}
                """) { ctx, a in
            try a.only(["overdue", "limit"])
            let overdue: SQLQueryString = try a.bool("overdue") == true ? " AND r.due_date < current_date" : ""
            var condition: SQLQueryString = " AND b.remaining > 0"
            condition += overdue; condition += " ORDER BY r.due_date NULLS LAST, r.created_at, r.id"
            return try mcpResult(try await rows(condition, limit: try a.int("limit", in: 1...200) ?? 50, tenant: ctx.tenant, on: try sql(ctx.db)))
        },
        MCPTool(name: "invoice_get_balance", title: "Get the balance of an invoice or credit note",
                description: "Paid, credited, refunded and open amount (total_balance) of a finished invoice with its payments, credit notes and refunds. A negative total_balance is a credit of the customer. "
                    + "On a finished credit note total_balance is what can still be paid back to the customer, as a negative amount.",
                scope: readPayments, permission: "invoice.payment.read", readOnly: true, inputSchema: documentIDSchema) { ctx, a in
            try a.only(["document_id"])
            return text(try await InvoicePayments.balance(try a.requiredUUID("document_id"), tenant: ctx.tenant, on: try sql(ctx.db)))
        },
        MCPTool(name: "invoice_record_payment", title: "Enter a payment or a refund",
                description: "On a finished invoice: enters a full or partial payment of the customer and answers with the new balance. More than the open amount is refused unless overpayment is true. "
                    + "On a finished credit note: enters money paid back to the customer (a refund), at most the credit shown by invoice_get_balance. It only records the refund, it does not transfer money.",
                scope: writePayments, permission: "invoice.payment.write", readOnly: false, inputSchema: """
                {"type":"object","additionalProperties":false,"required":["document_id","amount","paid_on"],"properties":{\(documentID),
                "amount":{"type":"string","description":"Decimal string, e.g. \\"500.00\\"."},"paid_on":{"type":"string","description":"YYYY-MM-DD"},
                "method":{"type":"string","enum":["bank_transfer","cash","card","direct_debit","other"],"default":"bank_transfer"},"note":{"type":"string","maxLength":5000},"overpayment":{"type":"boolean","default":false}}}
                """) { ctx, a in
            try a.only(["document_id", "amount", "paid_on", "method", "note", "overpayment"])
            let id = try a.requiredUUID("document_id")
            let (fields, _) = try body(a, excluding: ["document_id"])
            return text(try await invoiceTransaction(ctx.db) { s in try await InvoicePayments.record(id, fields, InvoiceCaller(ctx), on: s) })
        },
        MCPTool(name: "invoice_take_back_payment", title: "Take a payment or a refund back",
                description: "Takes a payment off an invoice, for example after a wrong entry; the invoice is open again by that amount. With the document_id of a credit note it takes back a refund, "
                    + "and the customer has that credit again. payment_id comes from invoice_get_balance (allocations or refunds).",
                scope: writePayments, permission: "invoice.payment.write", readOnly: false, inputSchema: """
                {"type":"object","additionalProperties":false,"required":["document_id","payment_id"],"properties":{\(documentID),"payment_id":{"type":"string","format":"uuid"}}}
                """) { ctx, a in
            try a.only(["document_id", "payment_id"])
            let id = try a.requiredUUID("document_id"), payment = try a.requiredUUID("payment_id")
            return text(try await invoiceTransaction(ctx.db) { s in try await InvoicePayments.takeBack(payment, from: id, InvoiceCaller(ctx), on: s) })
        }
    ] }
}
