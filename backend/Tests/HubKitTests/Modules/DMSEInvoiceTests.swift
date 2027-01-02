import XCTVapor
import SQLKit
@testable import HubCore
@testable import HubKit
@testable import HubModuleDMS

// Card 72A50AE1: reading structured invoices, the limits for XML from strangers, and what people and agents get to see. All data is made up; see DMSEInvoiceIntakeTests.

final class EInvoiceReaderTests: XCTestCase {
    private func rejection(_ data: Data) -> EInvoiceRejection? {
        do { _ = try EInvoiceReader.read(data); return nil } catch { return error }
    }

    func testBothSyntaxesGiveTheSameFields() throws {
        let ubl = try EInvoiceReader.read(EInvoiceFixture.ubl(extra: EInvoiceFixture.attachment("Lieferschein.pdf", mime: "application/pdf", Data("%PDF-1.4 x".utf8))))
        let cii = try EInvoiceReader.read(EInvoiceFixture.cii())
        for v in [ubl.invoice, cii.invoice] {
            XCTAssertEqual(v.issue_date, "2026-11-03"); XCTAssertEqual(v.due_date, "2026-12-03"); XCTAssertEqual(v.currency, "EUR"); XCTAssertEqual(v.type_code, "380")
            XCTAssertEqual(v.net, "100.00"); XCTAssertEqual(v.tax, "19.00"); XCTAssertEqual(v.gross, "119.00"); XCTAssertEqual(v.payable, "119.00")
            XCTAssertEqual(v.seller.name, "Muster Bürobedarf GmbH"); XCTAssertEqual(v.seller.vat_id, "DE123456789"); XCTAssertEqual(v.buyer.name, "Beispiel Werkstatt UG")
            XCTAssertEqual(v.payments.first?.iban, EInvoiceFixture.iban)
            XCTAssertEqual(v.lines.count, 1); XCTAssertEqual(v.lines.first?.name, "Kopierpapier A4"); XCTAssertEqual(v.lines.first?.net, "100.00")
            XCTAssertEqual(v.taxes.first?.percent, "19")
        }
        XCTAssertEqual(ubl.invoice.number, "RE-2026-0815"); XCTAssertEqual(ubl.invoice.profile, "XRechnung"); XCTAssertEqual(cii.invoice.number, "RE-2026-0816")
        XCTAssertEqual(ubl.invoice.attachments.first?.filename, "Lieferschein.pdf"); XCTAssertEqual(ubl.attachment(ubl.invoice.attachments[0].index), Data("%PDF-1.4 x".utf8))
    }

    /// A credit note of a supplier is filed as one, with the same facts.
    func testCreditNoteIsNoInvoice() throws {
        let invoice = try EInvoiceReader.read(EInvoiceFixture.ubl()).invoice
        XCTAssertEqual(DMSEInvoice.extraction(invoice).kind, .invoice)
        let xml = String(decoding: EInvoiceFixture.ubl(), as: UTF8.self).replacingOccurrences(of: "<cbc:InvoiceTypeCode>380<", with: "<cbc:InvoiceTypeCode>381<")
        let credit = DMSEInvoice.extraction(try EInvoiceReader.read(Data(xml.utf8)).invoice)
        XCTAssertEqual(credit.kind, .creditNote)
        XCTAssertEqual(credit.first(.invoiceNumber)?.value, "RE-2026-0815")
    }

    /// External entities, entity bombs, parameter entities, a style sheet and the same hidden in UTF-16: nothing with a DOCTYPE or an unknown entity gets through.
    func testDangerousXMLIsRejected() throws {
        let dtd = "<!DOCTYPE x [<!ENTITY e SYSTEM \"file:///etc/passwd\">]>"
        let bomb = "<!DOCTYPE x [<!ENTITY a \"aaaaaaaaaa\"><!ENTITY b \"&a;&a;&a;&a;&a;&a;&a;&a;&a;&a;\"><!ENTITY c \"&b;&b;&b;&b;&b;&b;&b;&b;&b;&b;\">]>"
        for (name, prolog, number) in [("external entity", dtd, "&e;"), ("unused external entity", dtd, "1"), ("external DTD", "<!DOCTYPE x SYSTEM \"http://example.org/x.dtd\">", "1"), ("entity bomb", bomb, "&c;"),
                                       ("parameter entity", "<!DOCTYPE x [<!ENTITY % p SYSTEM \"http://example.org/p\"> %p;]>", "1")] {
            XCTAssertEqual(rejection(EInvoiceFixture.ubl(number: number, prolog: prolog)), .unsafe, name)
            let wide = String(decoding: EInvoiceFixture.ubl(number: number, prolog: prolog), as: UTF8.self)
            XCTAssertEqual(rejection(Data([0xFF, 0xFE]) + wide.data(using: .utf16LittleEndian)!), .unsafe, "\(name) in UTF-16")
        }
        XCTAssertNotNil(rejection(EInvoiceFixture.ubl(number: "&undeclared;")))
    }

    func testSizeDepthAndNumberOfElementsAreLimited() throws {
        XCTAssertEqual(rejection(EInvoiceFixture.ubl(extra: String(repeating: "<cac:X>", count: 100) + String(repeating: "</cac:X>", count: 100))), .unsafe, "depth")
        XCTAssertEqual(rejection(EInvoiceFixture.ubl(extra: String(repeating: "<cac:X/>", count: SafeXMLLimits().nodes + 1))), .unsafe, "elements")
        XCTAssertEqual(rejection(EInvoiceFixture.ubl(extra: "<cac:X " + (0..<100).map { "a\($0)=\"1\"" }.joined(separator: " ") + "/>")), .unsafe, "attributes")
        XCTAssertEqual(rejection(EInvoiceFixture.ubl() + Data(repeating: 0x20, count: EInvoiceReader.maxBytes)), .tooLarge, "size")
    }

    /// The reader answers quickly for what is inside the limits, and never crashes on broken files.
    func testDamagedFilesAndManyLines() throws {
        let data = EInvoiceFixture.ubl()
        for cut in stride(from: 1, to: data.count - 20, by: 37) { XCTAssertNotNil(rejection(data.prefix(cut)), "cut at \(cut)") }
        for at in stride(from: 40, to: data.count, by: 29) { var d = data; d[at] = 0; _ = rejection(d); d[at] = UInt8(ascii: "<"); _ = rejection(d) }
        let start = Date()
        XCTAssertEqual(try EInvoiceReader.read(EInvoiceFixture.ubl(lines: 5_000)).invoice.lines.count, 5_000)
        XCTAssertLessThan(Date().timeIntervalSince(start), 20)
    }

    func testOtherXMLIsNamed() throws {
        func code(_ xml: String) -> String? { if case .notAnInvoice(let code, _) = rejection(Data(xml.utf8)) { return code }; return nil }
        XCTAssertEqual(code("<Order xmlns=\"urn:oasis:names:specification:ubl:schema:xsd:Order-2\"/>"), "order")
        XCTAssertEqual(code("<Document xmlns=\"urn:iso:std:iso:20022:tech:xsd:camt.053.001.08\"><A/></Document>"), "bank_statement")
        XCTAssertEqual(code("<Document xmlns=\"urn:iso:std:iso:20022:tech:xsd:pain.001.001.09\"><A/></Document>"), "payment_order")
        XCTAssertEqual(code("<DespatchAdvice xmlns=\"urn:oasis:names:specification:ubl:schema:xsd:DespatchAdvice-2\"/>"), "delivery_note")
        XCTAssertEqual(code("<Invoice/>"), "other")
        XCTAssertEqual(code("<Invoice xmlns=\"urn:oasis:names:specification:ubl:schema:xsd:Invoice-2\"/>"), "empty_invoice")
        XCTAssertEqual(rejection(Data("<!DOCTYPE html><html><body>x</body></html>".utf8)), .notXML)
    }

    func testDifferencesToThePDFText() throws {
        let v = try EInvoiceReader.read(EInvoiceFixture.ubl()).invoice
        let same = "Muster Bürobedarf GmbH\nRechnung Nr. RE-2026-0815\nRechnungsdatum: 03.11.2026\nFällig am 03.12.2026\nGesamtbetrag 119,00 EUR\nIBAN DE02 1203 0000 0000 2020 51"
        XCTAssertEqual(DMSEInvoice.differences(v, pdfText: same), [])
        XCTAssertEqual(DMSEInvoice.differences(v, pdfText: same.replacingOccurrences(of: "Fällig am 03.12.2026\n", with: "Zahlbar in 30 Tagen\n")), [], "what the PDF leaves out is no contradiction")
        let other = same.replacingOccurrences(of: "119,00", with: "191,00").replacingOccurrences(of: "DE02 1203 0000 0000 2020 51", with: "DE89 3704 0044 0532 0130 00")
        XCTAssertEqual(DMSEInvoice.differences(v, pdfText: other), [.init(field: "amount_gross", invoice: "119.00", pdf: "191.00"), .init(field: "iban", invoice: EInvoiceFixture.iban, pdf: "DE89370400440532013000")])
    }

    /// Text limits count code points: a letter with millions of combining marks is one character but not small.
    func testTextLimitsCountCodePoints() throws {
        let number = "a" + String(repeating: "\u{301}", count: 5_000)
        let v = try EInvoiceReader.read(EInvoiceFixture.ubl(number: number)).invoice
        XCTAssertLessThanOrEqual(try XCTUnwrap(v.number).unicodeScalars.count, 202)
        XCTAssertLessThanOrEqual(DMSDownload.disposition(false, title: number, ext: "bin").utf8.count, 2_000)
    }

    /// No real invoice has this many entries; more of them would blow up every answer.
    func testListsAreLimited() throws {
        XCTAssertEqual(rejection(EInvoiceFixture.ubl(extra: String(repeating: "<cac:PaymentMeans/>", count: 101))), .unsafe, "payments")
        XCTAssertEqual(rejection(EInvoiceFixture.ubl(extra: String(repeating: "<cbc:Note>x</cbc:Note>", count: 201))), .unsafe, "notes")
        XCTAssertEqual(rejection(EInvoiceFixture.ubl(lines: 10_001)), .unsafe, "lines")
    }

    /// An account the page does not show, and an amount to pay it does not show, are contradictions even when other values match.
    func testHiddenAccountAndAmountToPayAreReported() throws {
        var v = try EInvoiceReader.read(EInvoiceFixture.ubl()).invoice
        let page = "Rechnung Nr. RE-2026-0815\nRechnungsdatum: 03.11.2026\nFällig am 03.12.2026\nGesamtbetrag 119,00 EUR\nIBAN DE02 1203 0000 0000 2020 51"
        var second = v.payments[0]
        second.iban = "DE89370400440532013000"
        v.payments.insert(second, at: 0)
        XCTAssertEqual(DMSEInvoice.differences(v, pdfText: page), [.init(field: "iban", invoice: "DE89370400440532013000", pdf: EInvoiceFixture.iban)])
        v.payments.removeFirst()
        v.payable = "9999.00"
        XCTAssertEqual(DMSEInvoice.differences(v, pdfText: page).map(\.field), ["amount"])
        v.payable = "0.00"
        XCTAssertEqual(DMSEInvoice.differences(v, pdfText: page), [], "already paid: nothing to print")
    }

    /// Every official XRechnung of the KoSIT test suite is read with number, date, parties, lines and total.
    func testOfficialXRechnungSamplesAreRead() throws {
        _ = try EInvoiceFixture.sample(EInvoiceFixture.xrechnung("01.01a-INVOICE_ubl.xml"))
        let root = EInvoiceFixture.samples!.appendingPathComponent("xrechnung/instances")
        let files = (FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? []).filter { $0.pathExtension == "xml" }
        XCTAssertEqual(files.count, 86)
        for file in files {
            let v: EInvoice
            do { v = try EInvoiceReader.read(try Data(contentsOf: file)).invoice } catch { XCTFail("\(file.lastPathComponent): \(error)"); continue }
            XCTAssertFalse(v.number == nil || v.issue_date == nil || v.gross == nil || v.payable == nil || v.seller.name == nil || v.buyer.name == nil || v.lines.isEmpty, "\(file.lastPathComponent): incomplete")
        }
        for syntax in ["ubl", "uncefact"] {
            let v = try EInvoiceReader.read(try EInvoiceFixture.sample(EInvoiceFixture.xrechnung("01.01a-INVOICE_\(syntax).xml"))).invoice
            XCTAssertEqual([v.number, v.issue_date, v.gross, v.payments.first?.iban], ["123456XX", "2016-04-04", "336.90", "DE79000000001234567890"])
            let file = try EInvoiceReader.read(try EInvoiceFixture.sample(EInvoiceFixture.xrechnung("02.01a-INVOICE_\(syntax).xml")))
            let a = try XCTUnwrap(file.invoice.attachments.first { $0.size_bytes != nil })
            XCTAssertEqual(file.attachment(a.index)?.prefix(5), Data("%PDF-".utf8), syntax)
        }
    }
}

final class DMSEInvoiceServiceTests: DMSEInvoiceTestBase {
    private func einvoice(_ w: World, _ id: String, token: String? = nil, tenant: String? = nil, _ rest: String = "") async throws -> Raw {
        try await raw(app1, .GET, base(tenant ?? w.tenantA) + "/documents/\(id)/e-invoice" + rest, token: token ?? w.alice.token)
    }

    private func mcp(_ token: String, _ arguments: [String: Any]) async throws -> (error: Bool, value: [String: Any]) {
        let r = try await call(app1, .POST, "mcp", json: ["jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": ["name": "dms_get_einvoice", "arguments": arguments] as [String: Any]], token: token)
        let result = r.json["result"] as? [String: Any] ?? [:]
        return (result["isError"] as? Bool ?? true, result["structuredContent"] as? [String: Any] ?? [:])
    }

    private func mcpToken(_ s: TestSession, _ tenant: String) async throws -> String {
        try await call(app1, .POST, "api/v1/auth/api-tokens", json: ["name": "MCP", "scopes": ["dms.read"], "tenant_id": tenant], token: s.token).json["token"] as? String ?? ""
    }

    /// An uploaded XML invoice is readable at once, in the hub and over MCP, without text recognition; its values are the facts of the document.
    func testUploadedInvoiceIsReadableAndGivesReliableFacts() async throws {
        let w = try await world()
        let pdf = Data("%PDF-1.4 Lieferschein".utf8)
        let up = try await upload(w.alice, w.tenantA, EInvoiceFixture.ubl(extra: EInvoiceFixture.attachment("../Liefer&quot;schein.pdf", mime: "text/html", pdf), lines: 3), query: "filename=rechnung.xml")
        XCTAssertEqual(up.status, .created, "\(up.json)")
        let id = up.json["id"] as? String ?? ""
        try await aEq(try await scalar("SELECT state AS v FROM dms_ingest_items WHERE document_id = '\(id)'", as: String.self), "done")
        let r = try await einvoice(w, id)
        XCTAssertEqual(r.status, .ok, "\(r.json)")
        XCTAssertEqual(r.json["embedded"] as? Bool, false)
        XCTAssertEqual((r.json["invoice"] as? [String: Any])?["number"] as? String, "RE-2026-0815")
        let facts = try await raw(app1, .GET, base(w.tenantA) + "/documents/\(id)/extraction", token: w.alice.token).json
        XCTAssertEqual(facts["kind"] as? String, "invoice"); XCTAssertEqual(facts["reference"] as? String, "RE-2026-0815"); XCTAssertEqual(facts["due_date"] as? String, "2026-12-03")
        let list = facts["facts"] as? [[String: Any]] ?? []
        func fact(_ type: String) -> String? { list.first { $0["type"] as? String == type }?["value"] as? String }
        XCTAssertEqual(fact("amount_gross"), "119.00"); XCTAssertEqual(fact("iban"), EInvoiceFixture.iban); XCTAssertEqual(fact("seller"), "Muster Bürobedarf GmbH"); XCTAssertEqual(fact("date"), "2026-11-03")
        XCTAssertTrue(list.allSatisfy { $0["confidence"] as? Double == 1 })
        let again = try await raw(app1, .POST, base(w.tenantA) + "/documents/\(id)/extraction/run", token: w.alice.token).json
        XCTAssertEqual((again["facts"] as? [[String: Any]])?.count, list.count, "recognising again reads the invoice, not its text")
        // The embedded file is delivered as what it is, under a harmless name.
        let file = try await einvoice(w, id, "/attachments/0?disposition=inline")
        XCTAssertEqual(file.status, .ok); XCTAssertEqual(file.body, pdf); XCTAssertEqual(file.headers.first(name: .contentType), "application/pdf"); XCTAssertEqual(file.headers.first(name: "X-Content-Type-Options"), "nosniff")
        XCTAssertFalse(file.headers.first(name: .contentDisposition)?.contains("/") ?? true, file.headers.first(name: .contentDisposition) ?? "")
        try await aEq(try await einvoice(w, id, "/attachments/7").status, .notFound)
        // The XML itself is never shown by the browser.
        let inline = try await raw(app1, .GET, base(w.tenantA) + "/documents/\(id)/file?disposition=inline", token: w.alice.token)
        XCTAssertEqual(inline.headers.first(name: .contentDisposition)?.hasPrefix("attachment"), true)
        // Agents
        let token = try await mcpToken(w.alice, w.tenantA)
        let page = try await mcp(token, ["document_id": id, "line_offset": 1, "line_limit": 1])
        XCTAssertFalse(page.error, "\(page.value)")
        XCTAssertEqual(page.value["line_count"] as? Int, 3); XCTAssertEqual(page.value["truncated"] as? Bool, true)
        let inv = page.value["invoice"] as? [String: Any]
        XCTAssertEqual(inv?["payable"] as? String, "119.00"); XCTAssertEqual((inv?["lines"] as? [[String: Any]])?.first?["id"] as? String, "2")
    }

    /// Dangerous and foreign XML is refused on every way with a reason, leaves nothing behind, and is therefore not there for MCP either.
    func testDangerousAndForeignXMLIsRefusedOnEveryWay() async throws {
        let w = try await world()
        let entity = EInvoiceFixture.ubl(number: "&e;", prolog: "<!DOCTYPE x [<!ENTITY e SYSTEM \"file:///etc/passwd\">]>")
        let deep = EInvoiceFixture.ubl(extra: String(repeating: "<cac:X>", count: 100) + String(repeating: "</cac:X>", count: 100))
        let order = Data("<Order xmlns=\"urn:oasis:names:specification:ubl:schema:xsd:Order-2\"/>".utf8)
        let share = try await shareToken(w), row = try await source(w)
        for (name, data, status, code) in [("entity", entity, HTTPStatus.unprocessableEntity, "xml_unsafe"), ("deep", deep, .unprocessableEntity, "xml_unsafe"), ("order", order, .unsupportedMediaType, "xml_unsupported"),
                                           ("damaged", EInvoiceFixture.ubl().dropLast(30), .unprocessableEntity, "xml_invalid")] {
            let up = try await upload(w.alice, w.tenantA, Data(data))
            XCTAssertEqual(up.status, status, name); XCTAssertEqual(up.problemCode, code, name)
            try await aEq(try await self.share(share, w, Data(data)).problemCode, code, name)
            let mailed = try await poll(mail("\(name).xml", type: "application/xml", Data(data)), row)
            XCTAssertEqual(mailed.ingested, 0, name); XCTAssertEqual(mailed.skipped, 1, name); XCTAssertEqual(mailed.failed, 0, name)
            try Data(data).write(to: try inbox(w).appendingPathComponent("\(name).xml"))
            try await scan(w, row)
            XCTAssertTrue(FileManager.default.fileExists(atPath: try inbox(w).appendingPathComponent("failed/\(name).xml").path), name)
        }
        let order415 = try await upload(w.alice, w.tenantA, order)
        XCTAssertEqual((order415.json["errors"] as? [[String: Any]])?.first?["code"] as? String, "order")
        try await aEq(try await count("dms_documents"), 0)
        try await aEq(try await count("files"), 0)
        let token = try await mcpToken(w.alice, w.tenantA)
        let missing = try await mcp(token, ["document_id": UUID().uuidString])
        XCTAssertTrue(missing.error)
        // An ordinary PDF is no e-invoice, and nobody can attach made-up invoice data to it.
        let doc = try await newDoc(w.alice, w.tenantA, seed: "plain")["id"] as? String ?? ""
        try await aEq(try await einvoice(w, doc).status, .notFound)
        let fake = try await raw(app1, .POST, base(w.tenantA) + "/documents/\(doc)/derivatives", body: EInvoiceFixture.ubl(), token: w.alice.token, headers: ["Content-Type": "application/octet-stream", "Idempotency-Key": UUID().uuidString])
        XCTAssertEqual(fake.status, .unsupportedMediaType, "\(fake.json)")
        try await aEq(try await einvoice(w, doc).status, .notFound)
    }

    func testOtherTenantsAndRolesWithoutRightSeeNothing() async throws {
        let w = try await world()
        let id = try await upload(w.alice, w.tenantA, EInvoiceFixture.ubl(extra: EInvoiceFixture.attachment("a.pdf", mime: "application/pdf", Data("%PDF-1.4".utf8)))).json["id"] as? String ?? ""
        let b = try await call(app1, .POST, "api/v1/tenants", json: ["name": "Firma B"], token: w.alice.token).json["id"] as? String ?? ""
        try await setModule(b, true, by: w.alice)
        try await aEq(try await einvoice(w, id, tenant: b).status, .notFound)
        try await aEq(try await einvoice(w, id, tenant: b, "/attachments/0").status, .notFound)
        let foreign = try await mcp(try await mcpToken(w.alice, b), ["document_id": id])
        XCTAssertTrue(foreign.error); XCTAssertEqual((foreign.value["error"] as? [String: Any])?["code"] as? String, "not_found")
        let bob = try await addUser("member", handle: "bob", tenant: b, by: w.alice)
        try await aTrue([.notFound, .forbidden].contains(try await einvoice(w, id, token: bob.token).status))
        try await aEq(try await einvoice(w, id, token: "invalid").status, .unauthorized)
    }

    /// The invoice embedded in an official ZUGFeRD PDF is found by the real tool, kept next to the untouched original and its values win over the page.
    func testOfficialZUGFeRDSamplesGiveTheEmbeddedInvoice() async throws {
        let w = try await world()
        for (name, number, gross) in [("EN16931_Einfach", "471102", "529.87"), ("EN16931_Gutschrift", "471102", "529.87"), ("XRECHNUNG_Einfach", nil, nil), ("EN16931_Elektron", nil, nil)] as [(String, String?, String?)] {
            let data = try EInvoiceFixture.sample("zugferd/\(name).pdf")
            let id = try await upload(w.alice, w.tenantA, data).json["id"] as? String ?? ""
            let work = URL(fileURLWithPath: root).appendingPathComponent(name)
            try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
            let input = work.appendingPathComponent("input.pdf")
            try data.write(to: input)
            let found = try await DMSEInvoice.embedded(in: input, workDir: work, timeout: 60, memoryBytes: 1_000_000_000, environment: OCRToolEngine.environment(for: work))
            guard case .invoice(let xml) = found else { XCTFail("\(name): \(found)"); continue }
            let v = try EInvoiceReader.read(xml).invoice
            XCTAssertNotNil(v.number, name); XCTAssertNotNil(v.gross, name); XCTAssertFalse(v.lines.isEmpty, name)
            if let number { XCTAssertEqual(v.number, number, name) }
            if let gross { XCTAssertEqual(v.gross, gross, name) }
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: work.path), ["input.pdf"], "nothing is left in the work directory")
            try await aEq(try await einvoice(w, id).status, .notFound, "before the worker ran")
        }
    }
}

/// The worker stores what the engine found in the PDF.
final class DMSEInvoiceWorkerTests: DMSOCRTestBase {
    private struct Engine: OCRExtracting {
        let text: String
        let einvoice: DMSEInvoice.Embedded
        func extract(input: URL, mime: String, workDir: URL) async throws -> OCRExtraction {
            OCRExtraction(text: text, lang: "de", engine: "fake", archive: nil, pages: 1, usedOCR: false, pdfa: false, einvoice: einvoice)
        }
    }

    private func run(_ w: World, _ seed: String, _ engine: Engine) async throws -> String {
        let id = try await newDoc(w.alice, w.tenantA, seed: seed)["id"] as? String ?? ""
        let worker = makeWorker(engine)
        let task = Task { await worker.run() }
        try await waitFor("done") { try await self.itemState(id) == "done" }
        worker.requestShutdown()
        await task.value
        return id
    }

    func testEmbeddedInvoiceWinsOverThePageAndTheDifferenceIsShown() async throws {
        let w = try await world()
        let page = "Muster Bürobedarf GmbH\nRechnung Nr. RE-2026-0815\nRechnungsdatum: 03.11.2026\nFällig am 03.12.2026\nGesamtbetrag 191,00 EUR\nIBAN DE02 1203 0000 0000 2020 51"
        let id = try await run(w, "zugferd", Engine(text: page, einvoice: .invoice(EInvoiceFixture.ubl())))
        let r = try await raw(app1, .GET, base(w.tenantA) + "/documents/\(id)/e-invoice", token: w.alice.token).json
        XCTAssertEqual(r["embedded"] as? Bool, true); XCTAssertEqual(r["compared"] as? Bool, true)
        let d = r["differences"] as? [[String: String]] ?? []
        XCTAssertEqual(d, [["field": "amount_gross", "invoice": "119.00", "pdf": "191.00"]])
        let facts = try await raw(app1, .GET, base(w.tenantA) + "/documents/\(id)/extraction", token: w.alice.token).json
        XCTAssertEqual(facts["amount"] as? String, "119.00")
        let original = try await raw(app1, .GET, base(w.tenantA) + "/documents/\(id)/file", token: w.alice.token)
        XCTAssertEqual(original.body, pdf("zugferd"))
    }

    func testUnreadableEmbeddedInvoiceKeepsThePDFAndSaysSo() async throws {
        let w = try await world()
        let id = try await run(w, "broken", Engine(text: "Rechnung Nr. R-77 Gesamtbetrag 20,00 EUR", einvoice: .unreadable))
        let facts = try await raw(app1, .GET, base(w.tenantA) + "/documents/\(id)/extraction", token: w.alice.token).json
        XCTAssertTrue((facts["reasons"] as? [String] ?? []).contains { $0.contains("E-Rechnung ließ sich nicht lesen") }, "\(facts)")
        try await aEq(try await raw(app1, .GET, base(w.tenantA) + "/documents/\(id)/e-invoice", token: w.alice.token).status, .notFound)
    }
}
