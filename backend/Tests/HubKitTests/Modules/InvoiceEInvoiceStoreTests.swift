import XCTVapor
import Fluent
import SQLKit
@testable import HubCore
@testable import HubKit
@testable import HubModuleInvoice

// WP-R5: E-Rechnung im Render-Job (Speicherung neben dem PDF, Einbettung beim ersten Rendern), Abruf über HTTP, Mandanten, Rechte, Migration.
// Echte Datenbank, Worker-Schleife, Objektspeicher und Routen; der Renderer ist `FakeRenderer`. Echter Renderer: `InvoiceEInvoiceE2ETests`.
// Nur synthetische Daten.

class InvoiceEInvoiceTestBase: InvoiceRenderTestBase {

    static var settings: [String: Any] { [
        "sender_name": "Muster GmbH", "street": "Musterweg 1", "postal_code": "00000", "city": "Musterstadt", "country": "DE", "currency": "EUR",
        "tax_number": "000/000/00000", "vat_id": "DE000000000", "email": "rechnung@example.org", "phone": "+49 000 0000000",
        "bank_name": "Musterbank", "iban": "DE89370400440532013000", "bic": "COBADEFFXXX"] }

    /// Wie `setup()`, aber mit allen Pflichtangaben einer XRechnung (Absender, Kunde mit Anschrift und E-Mail).
    func completeSetup() async throws -> Setup {
        let s = try await setup()
        let put = try await call(app1, .PUT, base(s.w.tenantA) + "/settings", json: Self.settings, token: s.w.alice.token)
        XCTAssertEqual(put.status, .ok, "\(put.json)")
        let c = try await call(app1, .POST, "api/v1/tenants/\(s.w.tenantA)/contacts", json: [
            "kind": "organization", "display_name": "Kunde AG", "company_name": "Kunde AG",
            "addresses": [["label": "Sitz", "street": "Beispielstraße 7", "postal_code": "11111", "city": "Beispielhausen", "country": "DE"]],
            "emails": [["email": "eingang@example.net"], ["email": "zweite@example.net"]]], token: s.w.alice.token)
        XCTAssertEqual(c.status, .created, "\(c.json)")
        return Setup(w: s.w, typeID: s.typeID, contact: try XCTUnwrap(c.json["id"] as? String))
    }

    func completeBody(_ s: Setup) -> [String: Any] {
        var body = draftBody(s)
        body["due_date"] = "2026-12-07"; body["delivery_date"] = "2026-11-20"; body["buyer_reference"] = "04011000-12345-03"
        body["skonto_percent"] = "2"; body["skonto_days"] = 7
        return body
    }

    func finalInvoice(_ s: Setup, _ body: [String: Any]? = nil) async throws -> String {
        let r = try await call(app1, .POST, s.docs, json: body ?? completeBody(s), token: s.w.alice.token)
        XCTAssertEqual(r.status, .created, "\(r.json)")
        let id = try XCTUnwrap(r.json["id"] as? String)
        let f = try await finalize(s, id)
        XCTAssertEqual(f.status, .ok, "\(f.json)")
        return id
    }

    func eInvoice(_ s: Setup, _ id: String, format: String? = nil, token: String? = nil, via: Application? = nil, headers: [String: String] = [:]) async throws -> RenderResp {
        try await raw(via ?? app1, .GET, s.docs + "/\(id)/e-invoice" + (format.map { "?format=" + $0 } ?? ""), token: token ?? s.w.alice.token, headers: headers)
    }

    func issues(_ r: RenderResp) -> Set<String> {
        Set((r.json["errors"] as? [[String: Any]] ?? []).map { "\($0["field"] ?? "?") \($0["code"] ?? "?")" })
    }

    /// Echter Worker-Prozess mit Typst und qpdf.
    func startRenderWorker(kinds: [String] = [InvoiceRenderJob.kind]) throws -> Process {
        guard let bin = WorkerProcessTests.appBinary else { throw XCTSkip("App-Executable nicht gefunden (neben dem Testbundle); Mehrprozess-Test übersprungen") }
        let p = Process()
        p.executableURL = bin
        p.arguments = ["worker", "--kinds", kinds.joined(separator: ","), "--poll-ms", "200"]
        var env = ProcessInfo.processInfo.environment
        for (k, v) in HubTestDB.env { env[k] = v }
        for (test, real) in [("LH_TEST_TYPST", "RENDER_TYPST"), ("LH_TEST_QPDF", "RENDER_QPDF"), ("LH_TEST_FONT_DIR", "RENDER_FONT_DIR"), ("LH_TEST_RENDER_TMP", "RENDER_TMPDIR")] {
            if let v = env[test] { env[real] = v }
        }
        p.environment = env
        p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        try p.run()
        return p
    }

    func render(_ renderer: FakeRenderer = FakeRenderer(), jobs: Int64 = 1) async throws {
        try await withWorkers([makeWorker(app1, renderer), makeWorker(app2, renderer)]) { try await jobsDone() == jobs }
    }
}

final class InvoiceEInvoiceJobTests: InvoiceEInvoiceTestBase {

    /// AK-R5-5: Der erste Render-Lauf bettet das EN-16931-XML ins PDF ein und speichert beide Profile unveränderlich; die API liefert genau diese Bytes.
    func testAKR5_5_renderStoresBothProfilesAndEmbedsEN16931() async throws {
        let s = try await completeSetup()
        let id = try await finalInvoice(s)
        let doc = try await call(app1, .GET, s.docs + "/\(id)", token: s.w.alice.token)
        XCTAssertEqual(doc.json["buyer_reference"] as? String, "04011000-12345-03")
        XCTAssertEqual((doc.json["recipient"] as? [String: Any])?["email"] as? String, "eingang@example.net", "erste E-Mail des Kontakts, eingefroren")
        let early = try await eInvoice(s, id)
        XCTAssertEqual(early.status, .conflict); XCTAssertEqual(early.problemCode, "render_pending"); XCTAssertEqual(early.headers.first(name: "Retry-After"), "2")

        let renderer = FakeRenderer()
        try await render(renderer)
        XCTAssertEqual(renderer.callCount, 1)
        let embedded = try XCTUnwrap(renderer.attachments.first ?? nil, "das PDF bekommt das XML beim ersten Rendern")

        let facturx = try await eInvoice(s, id, via: app2)
        XCTAssertEqual(facturx.status, .ok, "\(facturx.json)")
        XCTAssertEqual(facturx.body, embedded, "ausgeliefert = eingebettet")
        XCTAssertEqual(facturx.headers.first(name: .contentType), "application/xml")
        XCTAssertEqual(facturx.headers.first(name: .eTag), "\"\(sha(facturx.body))\"")
        XCTAssertEqual(facturx.headers.first(name: "X-Content-Type-Options"), "nosniff")
        XCTAssertEqual(facturx.headers.first(name: .contentDisposition), "attachment; filename=\"factur-x.xml\"")
        let explicit = try await eInvoice(s, id, format: "facturx")
        XCTAssertEqual(explicit.body, facturx.body)
        let cached = try await eInvoice(s, id, headers: ["If-None-Match": "\"\(sha(facturx.body))\""])
        XCTAssertEqual(cached.status, .notModified)

        let xr = try await eInvoice(s, id, format: "xrechnung")
        XCTAssertEqual(xr.status, .ok, "\(xr.json)")
        XCTAssertEqual(xr.headers.first(name: .contentDisposition), "attachment; filename=\"RE-0001-xrechnung.xml\"")
        let text = String(decoding: xr.body, as: UTF8.self)
        for part in ["xrechnung_3.0", "<ram:ID>RE-0001</ram:ID>", "<ram:BuyerReference>04011000-12345-03</ram:BuyerReference>", "eingang@example.net",
                     "#SKONTO#TAGE=7#PROZENT=2.00#", "<ram:GrandTotalAmount>178.46</ram:GrandTotalAmount>"] {
            XCTAssertTrue(text.contains(part), part)
        }
        XCTAssertTrue(String(decoding: facturx.body, as: UTF8.self).contains("<ram:ID>urn:cen.eu:en16931:2017</ram:ID>"))

        try await aEq(try await count("invoice_einvoices", where: "document_id = '\(id)' AND file_id IS NOT NULL AND generator_version = 1"), 2)
        try await aEq(try await count("files", where: "content_type = 'application/xml'"), 2)
        try await aEq(try await value("""
            SELECT count(*)::bigint AS v FROM invoice_einvoices e JOIN files f ON f.id = e.file_id WHERE e.document_id = '\(id)' AND f.sha256 = e.xml_sha256
            """, as: Int64.self), 2)

        // Ein weiterer Job ändert nichts (F-37)
        _ = try await InvoiceRenderJob.enqueue(document: UUID(uuidString: id)!, tenant: UUID(uuidString: s.w.tenantA)!, on: db)
        try await render(renderer, jobs: 2)
        XCTAssertEqual(renderer.callCount, 1)
        try await aEq(try await count("invoice_einvoices"), 2)
        let after = try await eInvoice(s, id)
        XCTAssertEqual(after.body, facturx.body)
    }

    /// AK-R5-5: Eine Gutschrift aus der Rechnung nennt die Ursprungsrechnung, behält die Käuferreferenz und ist Typ 381.
    func testAKR5_5_creditNoteReferencesItsInvoice() async throws {
        let s = try await completeSetup()
        let invoice = try await finalInvoice(s)
        let series = try await series(s.w, code: "gs", format: "GS-{N:4}")
        XCTAssertEqual(series.status, .created, "\(series.json)")
        let type = try await call(app1, .POST, base(s.w.tenantA) + "/document-types",
                                  json: ["code": "credit", "name": "Gutschrift", "kind": "credit_note", "default_series_id": try XCTUnwrap(series.json["id"] as? String)], token: s.w.alice.token)
        XCTAssertEqual(type.status, .created, "\(type.json)")
        let created = try await call(app1, .POST, s.docs + "/\(invoice)/credit-note", json: ["document_type_id": try XCTUnwrap(type.json["id"] as? String), "issue_date": "2026-11-25"], token: s.w.alice.token)
        XCTAssertEqual(created.status, .created, "\(created.json)")
        let credit = try XCTUnwrap(created.json["id"] as? String)
        XCTAssertEqual(created.json["buyer_reference"] as? String, "04011000-12345-03")
        let patch = try await call(app1, .PATCH, s.docs + "/\(credit)", json: ["due_date": "2026-12-09"], token: s.w.alice.token)
        XCTAssertEqual(patch.status, .ok, "\(patch.json)")
        // the printed credit note names the invoice as well, already in the preview of the draft
        func names(_ d: InvoiceRenderData) -> Bool { d.meta.contains { $0.label == "Zu Rechnung" && $0.value == "RE-0001 vom 23.11.2026" } }
        let preview = try await call(app1, .POST, s.docs + "/\(credit)/preview", json: [:], token: s.w.alice.token)
        XCTAssertEqual(preview.status, .accepted, "\(preview.json)")
        let input = try await value("SELECT input AS v FROM invoice_previews LIMIT 1", as: String.self)
        try XCTAssertTrue(names(InvoiceRenderData.prepare(Data(XCTUnwrap(input).utf8), attach: false).data), "preview")
        let done = try await finalize(s, credit)
        XCTAssertEqual(done.status, .ok, "\(done.json)")
        let renderer = FakeRenderer()
        try await render(renderer, jobs: 2)
        let printed = try renderer.documents.map { try InvoiceRenderData.prepare($0, attach: false).data }
        XCTAssertEqual(printed.filter(names).map(\.title), ["Gutschrift"], "\(printed.map(\.meta))")
        let xr = try await eInvoice(s, credit, format: "xrechnung")
        XCTAssertEqual(xr.status, .ok, "\(xr.json)")
        let text = String(decoding: xr.body, as: UTF8.self)
        for part in ["<ram:TypeCode>381</ram:TypeCode>", "<ram:IssuerAssignedID>RE-0001</ram:IssuerAssignedID>", "20261123", "<ram:GrandTotalAmount>178.46</ram:GrandTotalAmount>"] {
            XCTAssertTrue(text.contains(part), part)
        }
    }

    /// AK-R5-6: Fehlen Angaben, entsteht das PDF ohne XML; der Abruf nennt die Gründe. Beide Profile werden getrennt beurteilt.
    func testAKR5_6_incompleteDataRendersPDFWithoutXMLAndReportsIssues() async throws {
        let s = try await setup()
        let plain = try await finalDocument(s)
        let renderer = FakeRenderer()
        try await render(renderer)
        XCTAssertEqual(renderer.attachments.count, 1); XCTAssertNil(renderer.attachments[0])
        let got = try await pdf(s, plain)
        XCTAssertEqual(got.status, .ok)
        let r = try await eInvoice(s, plain)
        XCTAssertEqual(r.status, .conflict); XCTAssertEqual(r.problemCode, "xml_unavailable")
        XCTAssertEqual(issues(r), ["sender.country required", "sender.vat_id required", "recipient.address.country required"])
        let xr = try await eInvoice(s, plain, format: "xrechnung")
        XCTAssertTrue(issues(xr).isSuperset(of: ["buyer_reference required", "sender.iban required", "recipient.email required"]), "\(issues(xr))")
        try await aEq(try await count("invoice_einvoices", where: "file_id IS NULL AND xml_sha256 IS NULL"), 2)

        // Vollständig bis auf die Käuferreferenz: Factur-X ja, XRechnung nein
        let full = try await completeSetupContact(s)
        var body = completeBody(full); body["buyer_reference"] = nil
        let partial = try await finalInvoice(full, body)
        try await render(renderer, jobs: 2)
        XCTAssertNotNil(renderer.attachments[1])
        let ok = try await eInvoice(full, partial)
        XCTAssertEqual(ok.status, .ok)
        let missing = try await eInvoice(full, partial, format: "xrechnung")
        XCTAssertEqual(issues(missing), ["buyer_reference required"])
    }

    /// Angaben nach `setup()` vervollständigen (Serie und Belegtyp bleiben).
    private func completeSetupContact(_ s: Setup) async throws -> Setup {
        let put = try await call(app1, .PUT, base(s.w.tenantA) + "/settings", json: Self.settings, token: s.w.alice.token)
        XCTAssertEqual(put.status, .ok, "\(put.json)")
        let c = try await call(app1, .POST, "api/v1/tenants/\(s.w.tenantA)/contacts", json: [
            "kind": "organization", "display_name": "Zweite AG", "addresses": [["street": "Beispielstraße 8", "postal_code": "11111", "city": "Beispielhausen", "country": "DE"]],
            "emails": [["email": "eingang@example.net"]]], token: s.w.alice.token)
        XCTAssertEqual(c.status, .created, "\(c.json)")
        return Setup(w: s.w, typeID: s.typeID, contact: try XCTUnwrap(c.json["id"] as? String))
    }

    /// AK-R5-6: Die offene Steuerfrage (0 %) erzeugt keine E-Rechnung; ein Angebot hat keine.
    func testAKR5_6_undecidedTaxAndOtherKindsHaveNoEInvoice() async throws {
        let s = try await completeSetup()
        var body = completeBody(s)
        body["lines"] = [["kind": "item", "description": "Durchlaufend", "quantity": "1", "unit_price": "10", "tax_rate": "0"]]
        let zero = try await finalInvoice(s, body)
        let series = try await series(s.w, code: "an", format: "AN-{N:4}")
        let type = try await call(app1, .POST, base(s.w.tenantA) + "/document-types",
                                  json: ["code": "quote", "name": "Angebot", "kind": "quote", "default_series_id": try XCTUnwrap(series.json["id"] as? String)], token: s.w.alice.token)
        var quoteBody = completeBody(s)
        quoteBody["document_type_id"] = try XCTUnwrap(type.json["id"] as? String); quoteBody["skonto_percent"] = nil; quoteBody["skonto_days"] = nil
        let quote = try await finalInvoice(s, quoteBody)
        try await render(jobs: 2)
        let z = try await eInvoice(s, zero)
        XCTAssertEqual(z.problemCode, "xml_unavailable"); XCTAssertEqual(issues(z), ["tax_rate tax_category_undecided"])
        let q = try await eInvoice(s, quote)
        XCTAssertEqual(q.status, .conflict); XCTAssertEqual(q.problemCode, "xml_unavailable"); XCTAssertEqual(issues(q), ["kind not_supported"])
        try await aEq(try await count("invoice_einvoices", where: "document_id = '\(quote)'"), 0)
    }

    /// AK-R5-7: Entwurf, unbekanntes Format, endgültig gescheitertes Rendern und vor R5 erzeugte PDF.
    func testAKR5_7_statesWithoutXML() async throws {
        let s = try await completeSetup()
        let draftID = try await draft(s)
        let d = try await eInvoice(s, draftID)
        XCTAssertEqual(d.status, .conflict); XCTAssertEqual(d.problemCode, "document_not_final")
        let id = try await finalInvoice(s)
        let bad = try await eInvoice(s, id, format: "ubl")
        XCTAssertEqual(bad.status, .unprocessableEntity); XCTAssertEqual(issues(bad), ["format invalid"])
        try await render()
        // Wie ein vor R5 gerendeter Beleg: PDF vorhanden, keine E-Rechnungs-Zeilen. Nichts wird nachträglich erzeugt.
        let m = try XCTUnwrap(InvoiceModule().migrations.first { $0.name == "invoice_033_einvoice" } as? any AsyncMigration)
        try await m.revert(on: app1.db(.psql)); try await m.prepare(on: app1.db(.psql))
        let old = try await eInvoice(s, id)
        XCTAssertEqual(old.problemCode, "xml_unavailable"); XCTAssertEqual(issues(old), ["document rendered_without_einvoice"])
        let again = try await renderRequest(s, id)
        XCTAssertEqual(again.json["status"] as? String, "ready")
        try await aEq(try await count("invoice_einvoices"), 0)

        let failing = try await finalInvoice(s)
        let renderer = FakeRenderer(failFirst: 1)
        try await withWorkers([makeWorker(app1, renderer)]) { try await count("jobs", where: "state = 'failed_permanent'") == 1 }
        let f = try await eInvoice(s, failing)
        XCTAssertEqual(f.problemCode, "render_failed")
        try await aEq(try await count("invoice_einvoices"), 0)
        try await aEq(try await count("files", where: "content_type = 'application/xml' AND id IN (SELECT file_id FROM invoice_einvoices)"), 0)
    }

    /// AK-R5-12 (F-40 d, Entscheidung 29.11.): Je Mandant einschaltbar lehnt das Finalisieren ab, wenn keine E-Rechnung entstehen kann.
    /// Standard aus; Ablehnung rollt Nummer, Beleg und Job zurück; Belegarten ohne E-Rechnung bleiben frei.
    func testAKR5_12_finalizeRefusedPerTenantWhenNoEInvoicePossible() async throws {
        let s = try await completeSetup()
        let read = try await call(app1, .GET, base(s.w.tenantA) + "/settings", token: s.w.alice.token)
        XCTAssertEqual(read.json["require_einvoice"] as? Bool, false, "Standard: aus")
        var zeroBody = completeBody(s)
        zeroBody["lines"] = [["kind": "item", "description": "Durchlaufend", "quantity": "1", "unit_price": "10", "tax_rate": "0"]]

        // aus: wie bisher (PDF ohne XML)
        let off = try await finalInvoice(s, zeroBody)

        var on = Self.settings; on["require_einvoice"] = true
        let put = try await call(app1, .PUT, base(s.w.tenantA) + "/settings", json: on, token: s.w.alice.token)
        XCTAssertEqual(put.status, .ok, "\(put.json)"); XCTAssertEqual(put.json["require_einvoice"] as? Bool, true)

        // an: abgelehnt mit den Gründen, nichts bleibt zurück
        let before = try await count("invoice_documents", where: "status = 'final'")
        let jobsBefore = try await count("jobs", where: "kind = 'invoice.render'")
        let created = try await call(app1, .POST, s.docs, json: zeroBody, token: s.w.alice.token)
        let id = try XCTUnwrap(created.json["id"] as? String)
        let refused = try await finalize(s, id)
        XCTAssertEqual(refused.status, .conflict); XCTAssertEqual(refused.json["code"] as? String ?? refused.problemCode, "xml_unavailable")
        XCTAssertEqual(Set((refused.json["errors"] as? [[String: Any]] ?? []).map { "\($0["field"] ?? "?") \($0["code"] ?? "?")" }), ["tax_rate tax_category_undecided"])
        try await aEq(try await count("invoice_documents", where: "status = 'final'"), before)
        try await aEq(try await count("jobs", where: "kind = 'invoice.render'"), jobsBefore)
        let still = try await call(app1, .GET, s.docs + "/\(id)", token: s.w.alice.token)
        XCTAssertEqual(still.json["status"] as? String, "draft"); XCTAssertNil(still.json["number"] as? String)

        // an, vollständiger Beleg: geht; die abgelehnte Nummer wurde nicht verbraucht (Zähler 1 für den ersten, 2 für diesen)
        let first = try await call(app1, .GET, s.docs + "/\(off)", token: s.w.alice.token)
        let good = try await finalInvoice(s)
        let doc = try await call(app1, .GET, s.docs + "/\(good)", token: s.w.alice.token)
        XCTAssertEqual(first.json["number"] as? String, "RE-0001"); XCTAssertEqual(doc.json["number"] as? String, "RE-0002")

        // an, Belegart ohne E-Rechnung (Angebot): bleibt erlaubt
        let series = try await series(s.w, code: "an", format: "AN-{N:4}")
        let type = try await call(app1, .POST, base(s.w.tenantA) + "/document-types",
                                  json: ["code": "quote", "name": "Angebot", "kind": "quote", "default_series_id": try XCTUnwrap(series.json["id"] as? String)], token: s.w.alice.token)
        var quoteBody = completeBody(s)
        quoteBody["document_type_id"] = try XCTUnwrap(type.json["id"] as? String); quoteBody["skonto_percent"] = nil; quoteBody["skonto_days"] = nil
        _ = try await finalInvoice(s, quoteBody)

        // wieder aus
        let back = try await call(app1, .PUT, base(s.w.tenantA) + "/settings", json: Self.settings, token: s.w.alice.token)
        XCTAssertEqual(back.json["require_einvoice"] as? Bool, false)
        let ok = try await finalize(s, id)
        XCTAssertEqual(ok.status, .ok, "\(ok.json)")
    }

    func testEE2A0E7B_ConfirmationRollsBackAndUsesEmbeddedProfile() async throws {
        let s = try await completeSetup()
        var sender = Self.settings
        sender["vat_id"] = nil
        let settings = base(s.w.tenantA) + "/settings"
        try await aEq((try await call(app1, .PUT, settings, json: sender, token: s.w.alice.token)).status, .ok)
        var body = completeBody(s)
        body["buyer_reference"] = nil
        let created = try await call(app1, .POST, s.docs, json: body, token: s.w.alice.token)
        let id = try XCTUnwrap(created.json["id"] as? String)
        let path = s.docs + "/\(id)/finalize?allow_without_einvoice="
        let check = try await call(app1, .POST, path + "false", token: s.w.alice.token)
        XCTAssertEqual(check.status, .conflict)
        XCTAssertEqual(check.json["code"] as? String, "finalization_confirmation_required")
        XCTAssertEqual(check.json["errors"] as? [[String: String]], [["field": "sender.vat_id", "code": "required"]])
        let draft = try await call(app2, .GET, s.docs + "/\(id)", token: s.w.alice.token)
        XCTAssertEqual(draft.json["status"] as? String, "draft")
        XCTAssertNil(draft.json["number"] as? String)
        try await aEq(try await count("jobs", where: "kind = 'invoice.render'"), 0)
        let accepted = try await call(app2, .POST, path + "true", token: s.w.alice.token)
        XCTAssertEqual(accepted.json["number"] as? String, "RE-0001")

        let second = try await call(app1, .POST, s.docs, json: body, token: s.w.alice.token)
        let secondID = try XCTUnwrap(second.json["id"] as? String)
        try await aEq((try await call(app1, .PUT, settings, json: Self.settings, token: s.w.alice.token)).status, .ok)
        let complete = try await call(app2, .POST, s.docs + "/\(secondID)/finalize?allow_without_einvoice=false", token: s.w.alice.token)
        XCTAssertEqual(complete.status, .ok, "\(complete.json)")
        XCTAssertEqual(complete.json["number"] as? String, "RE-0002", "No buyer reference is needed for an e-invoice in the PDF")
    }

    /// AK-R5-8: Fremder Mandant 404, Rechte wie beim PDF, anonym 401, Modul aus 404.
    func testAKR5_8_tenantIsolationAndPermissions() async throws {
        let s = try await completeSetup()
        let id = try await finalInvoice(s)
        try await render()
        let created = try await call(app1, .POST, "api/v1/tenants", json: ["name": "Zweiter Mandant"], token: s.w.alice.token)
        let tenantB = try XCTUnwrap(created.json["id"] as? String)
        let carol = try await addUser("owner", handle: "carol", tenant: tenantB, by: s.w.alice)
        try await setModule(tenantB, true, by: carol)
        let foreignPath = try await eInvoice(s, id, token: carol.token, via: app2)
        XCTAssertEqual(foreignPath.status, .notFound)
        for path in ["api/v1/tenants/\(tenantB)/invoice/documents/\(id)/e-invoice", s.docs + "/\(UUID().uuidString)/e-invoice", s.docs + "/kein-uuid/e-invoice"] {
            let r = try await raw(app1, .GET, path, token: path.contains(tenantB) ? carol.token : s.w.alice.token)
            XCTAssertEqual(r.status, .notFound, path)
        }
        let declared = InvoiceModule().permissions
        for role in Role.allCases where role != .owner {
            let user = try await addUser(role.rawValue, handle: "u_" + role.rawValue, tenant: s.w.tenantA, by: s.w.alice)
            let allowed = declared.contains { $0.name == "invoice.document.read" && $0.roles.contains(role) }
            let r = try await eInvoice(s, id, token: user.token)
            XCTAssertEqual(r.status, allowed ? .ok : .forbidden, role.rawValue)
        }
        let anonymous = try await raw(app1, .GET, s.docs + "/\(id)/e-invoice")
        XCTAssertEqual(anonymous.status, .unauthorized)
        // Datenbank: keine Zeile über die Mandantengrenze
        let other = try await finalInvoice(s)
        await assertSQLFails("""
            INSERT INTO invoice_einvoices (tenant_id, document_id, profile, issues, generator_version) VALUES ('\(tenantB)', '\(other)', 'en16931', '[{"field":"x","code":"y"}]', 1)
            """)
        try await setModule(s.w.tenantA, false, by: s.w.alice)
        let off = try await eInvoice(s, id)
        XCTAssertEqual(off.status, .notFound); XCTAssertEqual(off.problemCode, "module_disabled")
    }

    private func assertSQLFails(_ query: String, file: StaticString = #filePath, line: UInt = #line) async {
        do { try await db.raw(SQLQueryString(query)).run(); XCTFail("muss scheitern: \(query)", file: file, line: line) } catch {}
    }

    /// AK-R5-9: Zeilen und Dateien der E-Rechnung bleiben; die Datenbank verweigert Ändern, Löschen, TRUNCATE, Entwürfe und fremde Prüfsummen.
    func testAKR5_9_eInvoiceRowsAreImmutableAndChecked() async throws {
        let s = try await completeSetup()
        let id = try await finalInvoice(s)
        try await render()
        let tenant = s.w.tenantA
        await assertSQLFails("UPDATE invoice_einvoices SET generator_version = 2")
        await assertSQLFails("DELETE FROM invoice_einvoices")
        await assertSQLFails("TRUNCATE invoice_einvoices")
        await assertSQLFails("DELETE FROM files WHERE id IN (SELECT file_id FROM invoice_einvoices)")
        let draftID = try await draft(s)
        await assertSQLFails("INSERT INTO invoice_einvoices (tenant_id, document_id, profile, issues, generator_version) VALUES ('\(tenant)', '\(draftID)', 'en16931', '[{\"field\":\"x\",\"code\":\"y\"}]', 1)")
        let other = try await finalInvoice(s)
        let pdfFile = try await value("SELECT file_id::text AS v FROM invoice_render_states WHERE document_id = '\(id)'", as: String.self)
        await assertSQLFails("""
            INSERT INTO invoice_einvoices (tenant_id, document_id, profile, file_id, xml_sha256, issues, generator_version)
            VALUES ('\(tenant)', '\(other)', 'en16931', '\(pdfFile)', repeat('a', 64), '[]', 1)
            """)
        await assertSQLFails("INSERT INTO invoice_einvoices (tenant_id, document_id, profile, file_id, issues, generator_version) VALUES ('\(tenant)', '\(other)', 'en16931', '\(pdfFile)', '[]', 1)")
        try await aEq(try await count("invoice_einvoices"), 2)
    }

    /// AK-R5-10: Migration vorwärts, zurück und wieder vorwärts.
    func testAKR5_10_migrationRevertAndReapply() async throws {
        _ = try await world(enable: false)
        func table() async throws -> Int64 { try await count("information_schema.tables", where: "table_name = 'invoice_einvoices'") }
        func column() async throws -> Int64 { try await count("information_schema.columns", where: "table_name = 'invoice_documents' AND column_name = 'buyer_reference'") }
        try await aEq(try await table(), 1); try await aEq(try await column(), 1)
        let m = try XCTUnwrap(InvoiceModule().migrations.first { $0.name == "invoice_033_einvoice" } as? any AsyncMigration)
        try await m.revert(on: app1.db(.psql))
        try await aEq(try await table(), 0); try await aEq(try await column(), 0)
        try await aEq(try await count("pg_proc", where: "proname LIKE 'invoice\\_einvoice%'"), 0)
        try await m.prepare(on: app1.db(.psql))
        try await aEq(try await table(), 1); try await aEq(try await column(), 1)
    }
}

/// AK-R5-11: E2E über HTTP gegen Postgres mit zwei echten `App worker`-Prozessen (Typst, qpdf): Beleg anlegen, finalisieren, PDF und E-Rechnung abrufen.
/// Ohne Werkzeuge übersprungen, in der CI nicht. `LH_EINVOICE_OUT` übergibt die ausgelieferten XML an den KoSIT-Validator.
final class InvoiceEInvoiceE2ETests: InvoiceEInvoiceTestBase {
    override var testModules: [any HubModule] { InstalledModules.all }

    func testAKR5_11_e2eFinalizeFetchPDFAndEInvoice() async throws {
        try await RenderFixtures.requireTools(qpdf: true)
        let s = try await completeSetup()
        let ids = [try await finalInvoice(s), try await finalInvoice(s)]
        let workers = [try startRenderWorker(), try startRenderWorker()]
        defer { for p in workers where p.isRunning { kill(p.processIdentifier, SIGKILL) } }
        try await waitFor("zwei PDF erzeugt", timeout: 120) { let n = try await count("invoice_render_states"); let d = try await jobsDone(); return n == 2 && d == 2 }
        try await aEq(try await count("invoice_einvoices", where: "file_id IS NOT NULL"), 4)
        for (index, id) in ids.enumerated() {
            let pdfResponse = try await pdf(s, id, via: app2)
            XCTAssertEqual(pdfResponse.status, .ok)
            let facturx = try await eInvoice(s, id, via: app2), xr = try await eInvoice(s, id, format: "xrechnung", via: app1)
            XCTAssertEqual(facturx.status, .ok, "\(facturx.json)"); XCTAssertEqual(xr.status, .ok, "\(xr.json)")
            let dir = try RenderFixtures.scratch(); defer { try? FileManager.default.removeItem(at: dir) }
            try pdfResponse.body.write(to: dir.appendingPathComponent("in.pdf"))
            let result = try await ToolProcess.run(RenderFixtures.tools.qpdf, ["--show-attachment=" + FacturXMetadata.fileName, "in.pdf"], workDir: dir, timeout: 60)
            XCTAssertEqual(result.exitCode, 0, result.stderr)
            XCTAssertEqual(result.stdout, String(decoding: facturx.body, as: UTF8.self), "im PDF steckt genau das ausgelieferte XML")
            let number = try await value("SELECT number AS v FROM invoice_documents WHERE id = '\(id)'", as: String.self)
            XCTAssertTrue(result.stdout.contains("<ram:ID>\(number)</ram:ID>"), number)
            let text = try await RenderFixtures.extract(pdfResponse.body)
            XCTAssertTrue(text.contains("Rechnung \(number)"), text); XCTAssertTrue(text.contains("Ihre Referenz"), text); XCTAssertTrue(text.contains("04011000-12345-03"), text)
            print("E2E R5: \(number) PDF \(pdfResponse.body.count) Bytes sha256 \(sha(pdfResponse.body)), factur-x.xml \(facturx.body.count) Bytes sha256 \(sha(facturx.body)) (im PDF identisch), XRechnung \(xr.body.count) Bytes sha256 \(sha(xr.body))")
            if index == 0 {
                try RenderFixtures.keep(pdfResponse.body, as: "e2e-einvoice")
                if let out = ProcessInfo.processInfo.environment["LH_EINVOICE_OUT"] {
                    try FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)
                    try facturx.body.write(to: URL(fileURLWithPath: out).appendingPathComponent("e2e.en16931.xml"))
                    try xr.body.write(to: URL(fileURLWithPath: out).appendingPathComponent("e2e.xrechnung.xml"))
                }
            }
        }
    }
}
