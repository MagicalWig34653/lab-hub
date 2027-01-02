import XCTVapor
import Fluent
import SQLKit
@testable import HubCore
@testable import HubKit
@testable import HubModuleDMS
@testable import HubModuleInvoice

// Card 87B0610A (WP-X1): a finished invoice or credit note lies in "docs" as an outgoing invoice. Synthetic documents only.
// The renderer is the fixed-bytes fake of `InvoiceRenderTestBase`; database, worker loop, object store, sweep and routes are real.

final class InvoiceFilingTests: InvoiceRenderTestBase {
    override var testModules: [any HubModule] { [DMSModule(objectStore: ObjectStoreConfig(kind: .db), maxUploadBytes: 1_000_000), InvoiceModule()] }

    // MARK: Helpers

    func docs(_ s: Setup, _ on: Bool) async throws {
        let r = try await call(app1, .PUT, "api/v1/tenants/\(s.w.tenantA)/modules/dms", json: ["enabled": on], token: s.w.alice.token)
        XCTAssertEqual(r.status, .ok, "\(r.json)")
    }

    func dms(_ s: Setup, _ path: String) -> String { "api/v1/tenants/\(s.w.tenantA)/dms/documents" + path }

    /// Renders everything that is queued.
    func render(_ count: Int64) async throws {
        try await withWorkers([makeWorker(app1, FakeRenderer())]) { try await jobsDone() == count }
    }

    /// One idle step of the worker that reads documents, exactly as the worker command picks it up.
    func sweep(_ app: Application? = nil) async throws {
        let sweep = DMSModule(objectStore: ObjectStoreConfig(kind: .db)).jobSweeps(environment: [:])["dms.ocr"]
        try await sweep?((app ?? app1).db(.psql) as! any SQLDatabase)
    }

    func listed(_ s: Setup, token: String? = nil) async throws -> [[String: Any]] {
        items(try await call(app2, .GET, dms(s, ""), token: token ?? s.w.alice.token))
    }

    func detail(_ s: Setup, _ id: String, token: String? = nil) async throws -> Resp {
        try await call(app2, .GET, dms(s, "/" + id), token: token ?? s.w.alice.token)
    }

    func links(_ s: Setup, _ type: String, _ id: String, token: String? = nil) async throws -> Resp {
        try await call(app2, .GET, "api/v1/tenants/\(s.w.tenantA)/links?type=\(type)&id=\(id)", token: token ?? s.w.alice.token)
    }

    /// A finished invoice that is already filed: (invoice, document in docs).
    func filed(_ s: Setup) async throws -> (invoice: String, document: String) {
        try await docs(s, true)
        let id = try await finalDocument(s)
        try await render(1)
        try await sweep()
        let list = try await listed(s)
        XCTAssertEqual(list.count, 1, "the finished invoice is in docs")
        return (id, try XCTUnwrap(list.first?["id"] as? String))
    }

    func same(_ a: Any?, _ b: String) -> Bool { (a as? String)?.lowercased() == b.lowercased() }

    // MARK: Filing

    func testFinishedInvoiceIsFiledWithCustomerNumberDateAndBothReferences() async throws {
        let s = try await setup()
        let (invoice, document) = try await filed(s)
        let d = try await detail(s, document)
        XCTAssertEqual(d.status, .ok)
        XCTAssertEqual(d.json["title"] as? String, "Rechnung RE-0001")
        XCTAssertEqual(d.json["doc_date"] as? String, "2026-11-23")
        XCTAssertTrue(same(d.json["correspondent_id"], s.contact), "the customer is the correspondent")
        XCTAssertEqual(d.json["status"] as? String, "archived", "nobody has to review an own invoice")
        XCTAssertEqual(d.json["source"] as? String, "record")
        let record = d.json["filed_record"] as? [String: Any]
        XCTAssertEqual(record?["type"] as? String, "invoice.document")
        XCTAssertTrue(same(record?["id"], invoice), "reference back to the invoice")
        try await aEq(try await value("SELECT t.name AS v FROM dms_documents d JOIN dms_document_types t ON t.id = d.document_type_id", as: String.self), "Ausgangsrechnung")

        let onInvoice = items(try await links(s, "invoice.document", invoice)).filter { $0["to_type"] as? String == "dms.document" }
        XCTAssertEqual(onInvoice.count, 1, "reference from the invoice to the document")
        XCTAssertTrue(same(onInvoice.first?["to_id"], document))

        // Exactly the file of the invoice, stored once.
        let pdf = try await pdf(s, invoice)
        let original = try await raw(app2, .GET, dms(s, "/\(document)/file"), token: s.w.alice.token)
        XCTAssertEqual(original.status, .ok)
        XCTAssertEqual(original.body, pdf.body)
        try await aEq(try await count("files"), 1)
        try await aEq(try await value("SELECT count(DISTINCT file_id)::bigint AS v FROM (SELECT file_id FROM invoice_render_states UNION ALL SELECT file_id FROM dms_document_files) f", as: Int64.self), 1)
    }

    func testCreditNoteIsFiledAndOtherKindsAndDraftsAreNot() async throws {
        let s = try await setup()
        try await docs(s, true)
        let invoice = try await finalDocument(s)
        let seriesID = try await value("SELECT id::text AS v FROM invoice_series LIMIT 1", as: String.self)
        var types: [String: String] = [:]
        for kind in ["credit_note", "quote"] {
            let t = try await call(app1, .POST, base(s.w.tenantA) + "/document-types", json: ["code": kind, "name": kind, "kind": kind, "default_series_id": seriesID], token: s.w.alice.token)
            XCTAssertEqual(t.status, .created, "\(t.json)")
            types[kind] = t.json["id"] as? String
        }
        let note = try await call(app1, .POST, s.docs + "/\(invoice)/credit-note", json: ["document_type_id": types["credit_note"]!, "issue_date": "2026-11-24"], token: s.w.alice.token)
        XCTAssertEqual(note.status, .created, "\(note.json)")
        let noteFinal = try await finalize(s, note.json["id"] as! String)
        XCTAssertEqual(noteFinal.status, .ok, "\(noteFinal.json)")
        var quote = draftBody(s)
        quote["document_type_id"] = types["quote"]!
        let q = try await call(app1, .POST, s.docs, json: quote, token: s.w.alice.token)
        XCTAssertEqual(q.status, .created, "\(q.json)")
        try await finalize(s, q.json["id"] as! String)
        _ = try await draft(s)
        try await render(3)
        try await sweep()
        let titles = try await listed(s).compactMap { $0["title"] as? String }.sorted()
        XCTAssertEqual(titles, ["Gutschrift RE-0002", "Rechnung RE-0001"])
        try await aEq(try await value("SELECT sum(amount)::text AS v FROM dms_extractions", as: String.self), "0.00", "a credit note counts against the invoice")
        // Both are outgoing invoices, but each carries its own kind: in the facts, in the list and as a filter.
        let kinds = try await listed(s).map { "\($0["title"] as? String ?? ""): \(($0["extraction"] as? [String: Any])?["kind"] as? String ?? "")" }.sorted()
        XCTAssertEqual(kinds, ["Gutschrift RE-0002: credit_note", "Rechnung RE-0001: invoice"])
        let filtered = try await call(app1, .GET, dms(s, "?kind=credit_note"), token: s.w.alice.token)
        XCTAssertEqual(filtered.status, .ok, "\(filtered.json)")
        XCTAssertEqual((filtered.json["items"] as? [[String: Any]])?.compactMap { $0["title"] as? String }, ["Gutschrift RE-0002"])
    }

    /// The text is read for the search only: nothing to review, and an invoice that is paid elsewhere never counts as overdue in docs.
    func testReadingTheTextLeavesNothingToReviewAndNothingOverdue() async throws {
        let s = try await setup()
        let (_, document) = try await filed(s)
        try await aEq(try await count("jobs", where: "kind = 'dms.ocr' AND state = 'queued'"), 1)
        let handler = DMSOCR.handler(engine: FixedText(), tempRoot: NSTemporaryDirectory(), storeFactory: Self.store)
        let worker = JobWorker(db: app1.db(.psql) as! any SQLDatabase, kinds: [DMSOCR.kind], handlers: [DMSOCR.kind: handler], leaseSeconds: 30,
                               pollInterval: .milliseconds(50), retryBackoffSeconds: 0, logger: Logger(label: "test.filing"))
        try await withWorkers([worker]) { try await count("jobs", where: "kind = 'dms.ocr' AND state = 'done'") == 1 }
        let d = try await detail(s, document)
        XCTAssertEqual(d.json["status"] as? String, "archived")
        XCTAssertEqual(d.json["open_suggestions"] as? Int, 0)
        let facts = d.json["extraction"] as? [String: Any]
        XCTAssertEqual(facts?["kind"] as? String, "invoice")
        XCTAssertEqual(facts?["amount"] as? String, "178.46", "the amount of the invoice, not one read from the text")
        XCTAssertEqual(facts?["reference"] as? String, "RE-0001")
        XCTAssertNil(facts?["due_date"] as? String)
        try await aEq(try await count("dms_extractions", where: "due_date IS NOT NULL"), 0)
        let stats = try await call(app2, .GET, "api/v1/tenants/\(s.w.tenantA)/dms/stats", token: s.w.alice.token)
        XCTAssertEqual(stats.json["overdue"] as? Int, 0)
        try await aEq(try await count("files"), 1, "reading stores no second file")
    }

    struct FixedText: OCRExtracting {
        func extract(input: URL, mime: String, workDir: URL) async throws -> OCRExtraction {
            OCRExtraction(text: "Muster GmbH\nRechnung\nRechnungsnummer: RE-0001\nRechnungsdatum: 23.11.2026\nZahlbar bis 07.12.2026\nGesamtbetrag: 999,99 EUR\n", lang: "de", engine: "pdftotext", archive: nil, pages: 1, usedOCR: false, pdfa: false)
        }
    }

    /// One record that cannot be filed waits for its next attempt and holds nobody up.
    func testAFailingRecordIsTriedAgainLaterAndHoldsNobodyUp() async throws {
        let s = try await setup()
        for _ in 0..<2 { _ = try await finalDocument(s) }
        try await render(2)
        try await db.raw("UPDATE document_filings SET category = 'unheard_of', next_attempt_at = now() - interval '1 hour' WHERE title = 'Rechnung RE-0001'").run()
        try await docs(s, true)
        try await sweep()
        let titles = try await listed(s).compactMap { $0["title"] as? String }
        XCTAssertEqual(titles, ["Rechnung RE-0002"])
        try await aEq(try await count("document_filings", where: "document_id IS NULL AND attempts = 1 AND next_attempt_at > now()"), 1)
        try await db.raw("UPDATE document_filings SET category = 'outgoing_invoice', next_attempt_at = now() WHERE document_id IS NULL").run()
        try await sweep()
        try await aEq(try await count("dms_documents"), 2)
    }

    // MARK: docs switched off, catching up

    func testWithoutDocsNothingFailsAndSwitchingItOnCatchesUpOnce() async throws {
        let s = try await setup()
        for _ in 0..<3 { _ = try await finalDocument(s) }
        try await render(3)
        try await sweep()
        try await aEq(try await count("dms_documents"), 0, "docs is off: nothing is filed")
        try await aEq(try await count("jobs", where: "state = 'failed_permanent'"), 0)

        try await docs(s, true)
        // Two workers at once, then again: every invoice exactly once.
        async let a: Void = sweep(app1)
        async let b: Void = sweep(app2)
        _ = try await (a, b)
        try await sweep()
        let titles = try await listed(s).compactMap { $0["title"] as? String }.sorted()
        XCTAssertEqual(titles, ["Rechnung RE-0001", "Rechnung RE-0002", "Rechnung RE-0003"])
        try await aEq(try await count("dms_document_types"), 1)

        // Off and on again, and invoices finished in between.
        try await docs(s, false)
        _ = try await finalDocument(s)
        try await render(4)
        try await sweep()
        try await aEq(try await count("dms_documents"), 3)
        try await docs(s, true)
        try await sweep(app2); try await sweep(app1)
        try await aEq(try await count("dms_documents"), 4)
        try await aEq(try await count("links", where: "from_type = 'invoice.document' AND to_type = 'dms.document'"), 4)
    }

    /// Somebody put the same PDF into docs by hand before: it becomes the filed document instead of a second one.
    func testAlreadyUploadedPDFIsUsedInsteadOfADuplicate() async throws {
        let s = try await setup()
        let invoice = try await finalDocument(s)
        try await render(1)
        let bytes = try await pdf(s, invoice).body
        try await docs(s, true)
        let up = try await uploadPDF(s, bytes)
        XCTAssertEqual(up.status, .created, "\(up.json)")
        // and linked it by hand
        let byHand = try await call(app1, .POST, "api/v1/tenants/\(s.w.tenantA)/links",
                                    json: ["from_type": "invoice.document", "from_id": invoice, "to_type": "dms.document", "to_id": try XCTUnwrap(up.json["id"] as? String), "kind": "attachment"], token: s.w.alice.token)
        XCTAssertEqual(byHand.status, .created, "\(byHand.json)")
        try await sweep()
        let list = try await listed(s)
        XCTAssertEqual(list.count, 1)
        let d = try await detail(s, try XCTUnwrap(list.first?["id"] as? String))
        XCTAssertTrue(same((d.json["filed_record"] as? [String: Any])?["id"], invoice))
        XCTAssertTrue(same(d.json["correspondent_id"], s.contact))
        XCTAssertNotNil(d.json["document_type_id"] as? String)
    }

    func uploadPDF(_ s: Setup, _ data: Data) async throws -> RenderResp {
        var headers = HTTPHeaders([("Content-Type", "application/octet-stream"), ("Idempotency-Key", UUID().uuidString)])
        headers.bearerAuthorization = BearerAuthorization(token: s.w.alice.token)
        let box = UnsafeSendableBox<RenderResp?>(nil)
        try await app1.test(.POST, "api/v1/tenants/\(s.w.tenantA)/dms/uploads", headers: headers, body: ByteBuffer(data: data)) { res async throws in
            box.value = RenderResp(status: res.status, headers: res.headers, body: Data(buffer: res.body))
        }
        return box.value!
    }

    /// A renamed type stays the type; a customer that was merged in the meantime is found under the surviving contact.
    func testRenamedTypeIsKeptAndMergedCustomerIsFollowed() async throws {
        let s = try await setup()
        _ = try await filed(s)
        let typeID = try await value("SELECT id::text AS v FROM dms_document_types", as: String.self)
        let renamed = try await call(app1, .PATCH, "api/v1/tenants/\(s.w.tenantA)/dms/types/\(typeID)", json: ["name": "Verkauf"], token: s.w.alice.token)
        XCTAssertEqual(renamed.status, .ok, "\(renamed.json)")
        _ = try await finalDocument(s)
        try await render(2)
        let target = try await call(app1, .POST, "api/v1/tenants/\(s.w.tenantA)/contacts", json: ["kind": "organization", "display_name": "Kunde Holding AG"], token: s.w.alice.token)
        let targetID = target.json["id"] as! String
        let merged = try await call(app1, .POST, "api/v1/tenants/\(s.w.tenantA)/contacts/\(targetID)/merge", json: ["source_id": s.contact], token: s.w.alice.token)
        XCTAssertEqual(merged.status, .ok, "\(merged.json)")
        try await sweep()
        try await aEq(try await count("dms_document_types"), 1)
        let list = try await listed(s)
        XCTAssertEqual(list.count, 2)
        for d in list {
            XCTAssertTrue(same(d["document_type_id"], typeID))
            XCTAssertTrue(same(d["correspondent_id"], targetID))
        }
    }

    /// A customer erased before the invoice was filed does not come back through docs.
    func testErasedCustomerIsLeftOut() async throws {
        let s = try await setup()
        _ = try await finalDocument(s)
        try await render(1)
        let gone = try await call(app1, .DELETE, "api/v1/tenants/\(s.w.tenantA)/contacts/\(s.contact)", token: s.w.alice.token)
        XCTAssertTrue((200..<300).contains(Int(gone.status.code)), "\(gone.json)")
        try await docs(s, true)
        try await sweep()
        let list = try await listed(s)
        XCTAssertEqual(list.count, 1)
        XCTAssertNil(list.first?["correspondent_id"] as? String)
        try await aEq(try await count("dms_documents", where: "title LIKE '%Kunde AG%'"), 0)
    }

    // MARK: Protection

    func testFiledDocumentCanNotBeTrashedPurgedOrUnlinked() async throws {
        let s = try await setup()
        let (invoice, document) = try await filed(s)
        let trash = try await call(app1, .POST, dms(s, "/\(document)/trash"), json: ["reason": "weg"], token: s.w.alice.token)
        XCTAssertEqual(trash.status, .conflict)
        XCTAssertEqual(trash.problemCode, "document_linked")
        let bulk = try await call(app1, .POST, dms(s, "/bulk-trash"), json: ["reason": "weg", "documents": [["id": document, "rev": 1]]], token: s.w.alice.token)
        XCTAssertEqual(bulk.status, .ok, "\(bulk.json)")
        XCTAssertEqual((bulk.json["results"] as? [[String: Any]])?.first?["status"] as? String, "linked")
        let purge = try await call(app1, .POST, dms(s, "/\(document)/purge"), json: ["reason": "weg"], token: s.w.alice.token)
        XCTAssertEqual(purge.status, .conflict)
        let atInvoice = items(try await links(s, "invoice.document", invoice))
        let link = try XCTUnwrap(atInvoice.first?["id"] as? String)
        let unlink = try await call(app1, .DELETE, "api/v1/tenants/\(s.w.tenantA)/links/\(link)", token: s.w.alice.token)
        XCTAssertEqual(unlink.status, .conflict)
        XCTAssertEqual(unlink.problemCode, "document_linked")
        // the values of a filed record come from the record, own values would make the sums differ from the invoices
        let own = try await call(app1, .PATCH, dms(s, "/\(document)"), json: ["amount": "1.00"], token: s.w.alice.token)
        XCTAssertEqual(own.status, .conflict, "\(own.json)")
        XCTAssertEqual(own.problemCode, "document_linked")
        let d = try await detail(s, document)
        XCTAssertNil(d.json["trashed_at"] as? String)
        let still = items(try await links(s, "invoice.document", invoice))
        XCTAssertEqual(still.count, 1)
    }

    /// An instance of the previous version knows none of these rules while an update runs: the database keeps them.
    func testTheDatabaseKeepsFiledDocumentsAndTheirReference() async throws {
        let s = try await setup()
        let (_, document) = try await filed(s)
        for statement in ["UPDATE dms_documents SET trashed_at = now(), trash_reason = 'weg' WHERE id = '\(document)'",
                          "UPDATE links SET removed_at = now() WHERE from_type = 'invoice.document' AND to_type = 'dms.document'"] {
            do { try await db.raw(SQLQueryString(statement)).run(); XCTFail("went through: \(statement)") } catch {}
        }
        let other = try await call(app1, .POST, "api/v1/tenants/\(s.w.tenantA)/links",
                                   json: ["from_type": "invoice.document", "from_id": try await value("SELECT record_id::text AS v FROM document_filings", as: String.self), "to_type": "dms.document", "to_id": document, "kind": "reference"],
                                   token: s.w.alice.token)
        XCTAssertEqual(other.status, .created, "\(other.json)")
        let removed = try await call(app1, .DELETE, "api/v1/tenants/\(s.w.tenantA)/links/\(other.json["id"] as! String)", token: s.w.alice.token)
        XCTAssertEqual(removed.status, .noContent, "another link between the same two can be removed")
    }

    /// Totals may have fourteen digits; docs keeps twelve. Neither the PDF nor the filing may fail on that.
    func testAHugeAmountBreaksNeitherThePDFNorTheFiling() async throws {
        let s = try await setup()
        try await docs(s, true)
        var body = draftBody(s)
        body["lines"] = [["kind": "item", "description": "Beratung", "quantity": "1000", "unit_price": "2000000000", "tax_rate": "19"]]
        let d = try await call(app1, .POST, s.docs, json: body, token: s.w.alice.token)
        XCTAssertEqual(d.status, .created, "\(d.json)")
        let done = try await finalize(s, d.json["id"] as! String)
        XCTAssertEqual(done.status, .ok, "\(done.json)")
        try await render(1)
        try await sweep()
        let list = try await listed(s)
        XCTAssertEqual(list.count, 1)
    }

    // MARK: Rights

    func testOtherCompaniesSeeNothingAndTheirDocsStayEmpty() async throws {
        let s = try await setup()
        let (invoice, document) = try await filed(s)
        let tenantB = (try await call(app1, .POST, "api/v1/tenants", json: ["name": "Zweite Firma"], token: s.w.alice.token)).json["id"] as! String
        let carol = try await addUser("owner", handle: "carol", tenant: tenantB, by: s.w.alice)
        for module in ["dms", "invoice"] {
            let r = try await call(app1, .PUT, "api/v1/tenants/\(tenantB)/modules/\(module)", json: ["enabled": true], token: carol.token)
            XCTAssertEqual(r.status, .ok)
        }
        try await sweep()
        let none1 = items(try await call(app2, .GET, "api/v1/tenants/\(tenantB)/dms/documents", token: carol.token))
        XCTAssertEqual(none1.count, 0)
        let foreign = try await call(app2, .GET, "api/v1/tenants/\(tenantB)/dms/documents/\(document)", token: carol.token)
        XCTAssertEqual(foreign.status, .notFound)
        let inA = try await detail(s, document, token: carol.token)
        XCTAssertEqual(inA.status, .notFound)
        let none2 = items(try await call(app2, .GET, "api/v1/tenants/\(tenantB)/links?type=invoice.document&id=\(invoice)", token: carol.token))
        XCTAssertEqual(none2.count, 0)
    }

    /// Each side of the reference needs the rights of its own module, and disappears when that module is off.
    func testReferenceFollowsTheRightsOfBothModules() async throws {
        let s = try await setup()
        let (invoice, document) = try await filed(s)
        let viewer = try await addUser("customer_viewer", handle: "viewer", tenant: s.w.tenantA, by: s.w.alice)
        for r in [try await detail(s, document, token: viewer.token), try await links(s, "invoice.document", invoice, token: viewer.token), try await links(s, "dms.document", document, token: viewer.token)] {
            XCTAssertEqual(r.status, .forbidden, "\(r.json)")
        }
        try await docs(s, false)
        let none3 = items(try await links(s, "invoice.document", invoice))
        XCTAssertEqual(none3.count, 0, "docs off: no reference at the invoice")
        try await docs(s, true)
        try await setModule(s.w.tenantA, false, by: s.w.alice)
        let none4 = items(try await links(s, "dms.document", document)).filter { $0["from_type"] as? String == "invoice.document" }
        XCTAssertEqual(none4.count, 0, "invoices off: no reference at the document")
        let kept = try await detail(s, document)
        XCTAssertEqual(kept.status, .ok, "the document itself stays readable with the rights of docs")
    }

    /// An invoice in docs is read with the rights of docs. That opens nothing as long as every role that reads docs may read invoices, too.
    func testEveryRoleThatReadsDocsMayReadInvoices() throws {
        func roles(_ module: any HubModule, _ permission: String) throws -> Set<Role> { Set(try XCTUnwrap(module.permissions.first { $0.name == permission }).roles) }
        XCTAssertTrue(try roles(DMSModule(objectStore: ObjectStoreConfig(kind: .db)), "dms.document.read").isSubset(of: try roles(InvoiceModule(), "invoice.document.read")))
    }

    // MARK: Agents

    func testAgentsGetBothReferences() async throws {
        let s = try await setup()
        let (invoice, document) = try await filed(s)
        func token(_ scopes: [String]) async throws -> String {
            let r = try await call(app1, .POST, "api/v1/auth/api-tokens", json: ["name": "MCP Test", "scopes": scopes, "tenant_id": s.w.tenantA], token: s.w.alice.token)
            XCTAssertEqual(r.status, .created, "\(r.json)")
            return r.json["token"] as? String ?? ""
        }
        func tool(_ token: String, _ name: String, _ id: String) async throws -> [String: Any] {
            let r = try await call(app1, .POST, "mcp", json: ["jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": ["name": name, "arguments": ["document_id": id]]], token: token)
            return (r.json["result"] as? [String: Any])?["structuredContent"] as? [String: Any] ?? [:]
        }
        let both = try await token(["dms.read", "invoice.documents.read"])
        let doc = try await tool(both, "dms_get_document", document)
        XCTAssertTrue(same((doc["filed_record"] as? [String: Any])?["id"], invoice), "\(doc)")
        let inv = try await tool(both, "invoice_get_document", invoice)
        XCTAssertTrue(same(inv["filed_document_id"], document), "\(inv)")
        let only = try await tool(try await token(["invoice.documents.read"]), "invoice_get_document", invoice)
        XCTAssertNotNil(only["number"])
        XCTAssertNil(only["filed_document_id"] as? String, "without the scope of docs the agent does not learn about the document")
    }

    // MARK: Existing databases

    /// Invoices finished before the update are caught up, too.
    func testMigrationTakesOverInvoicesThatAreAlreadyFinished() async throws {
        let s = try await setup()
        _ = try await finalDocument(s)
        try await render(1)
        let m = try XCTUnwrap(InvoiceModule().migrations.first { $0.name == "invoice_057_document_filing" }) as! any AsyncMigration
        try await m.revert(on: app1.db(.psql))
        try await db.raw("DELETE FROM document_filings").run()
        try await m.prepare(on: app1.db(.psql))
        try await docs(s, true)
        try await sweep()
        try await aEq(try await count("dms_documents"), 1)
    }

    /// Credit notes that were filed as an invoice before the kind existed get it with the update, also when one is announced by an older instance later.
    func testMigrationsGiveFiledCreditNotesTheirKind() async throws {
        let s = try await setup()
        try await docs(s, true)
        let invoice = try await finalDocument(s)
        let seriesID = try await value("SELECT id::text AS v FROM invoice_series LIMIT 1", as: String.self)
        let type = try await call(app1, .POST, base(s.w.tenantA) + "/document-types", json: ["code": "credit_note", "name": "Gutschrift", "kind": "credit_note", "default_series_id": seriesID], token: s.w.alice.token)
        let note = try await call(app1, .POST, s.docs + "/\(invoice)/credit-note", json: ["document_type_id": type.json["id"] as! String, "issue_date": "2026-11-24"], token: s.w.alice.token)
        try await finalize(s, note.json["id"] as! String)
        let steps: [any AsyncMigration] = try [
            XCTUnwrap(HubMigrations.all.first { $0.name == "035_document_filing_kind" } as? any AsyncMigration),
            XCTUnwrap(DMSModule().migrations.first { $0.name == "dms_058_filing_kind" } as? any AsyncMigration),
            XCTUnwrap(InvoiceModule().migrations.first { $0.name == "invoice_059_filing_kind" } as? any AsyncMigration)]
        for m in steps.reversed() { try await m.revert(on: app1.db(.psql)) }
        try await render(2)
        for m in steps { try await m.prepare(on: app1.db(.psql)) }
        try await sweep()
        try await db.raw("UPDATE dms_extractions SET kind = 'invoice'").run() // as the previous version stored it
        try await steps[1].revert(on: app1.db(.psql))
        try await steps[1].prepare(on: app1.db(.psql))
        try await aEq(try await value("SELECT string_agg(kind, ',' ORDER BY kind) AS v FROM dms_extractions", as: String.self), "credit_note,invoice")
        try await aEq(try await value("SELECT string_agg(kind, ',' ORDER BY kind) AS v FROM document_filings", as: String.self), "credit_note,invoice")
    }
}
