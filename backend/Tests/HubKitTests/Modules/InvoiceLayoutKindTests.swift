import XCTVapor
import Fluent
import SQLKit
@testable import HubCore
@testable import HubKit
@testable import HubModuleInvoice

// Layouts per document kind (card 22D650B1): duplicate a layout for another kind, assign it per kind, never print what does not fit the kind.
// All data is invented.

class InvoiceLayoutKindTestBase: InvoiceImportedLayoutTestBase {
    static let kindNames = ["quote": "Angebot", "order_confirmation": "Auftragsbestätigung", "delivery_note": "Lieferschein", "invoice": "Rechnung", "credit_note": "Gutschrift"]

    func duplicate(_ s: Setup, _ layout: String, _ kind: String, token: String? = nil, via: Application? = nil) async throws -> RenderResp {
        try await send(s, .POST, "/layouts/\(layout)/duplicate", json: ["document_kind": kind], token: token, via: via)
    }

    func use(_ s: Setup, _ kind: String, _ layout: String?, token: String? = nil) async throws -> RenderResp {
        try await send(s, .PUT, "/layout-assignments/\(kind)", json: ["layout_id": layout ?? NSNull()], token: token)
    }

    /// Series and document type of a kind; returns the type id.
    func documentType(_ s: Setup, _ kind: String) async throws -> String {
        let code = String(kind.prefix(2))
        let made = try await series(s.w, code: code, format: code.uppercased() + "-{N:4}")
        XCTAssertEqual(made.status, .created, "\(made.json)")
        let type = try await call(app1, .POST, base(s.w.tenantA) + "/document-types",
                                  json: ["code": kind, "name": Self.kindNames[kind]!, "kind": kind, "default_series_id": try XCTUnwrap(made.json["id"] as? String)], token: s.w.alice.token)
        XCTAssertEqual(type.status, .created, "\(type.json)")
        return try XCTUnwrap(type.json["id"] as? String)
    }

    func final(_ s: Setup, type: String) async throws -> String {
        var body = draftBody(s)
        body["document_type_id"] = type
        let made = try await call(app1, .POST, s.docs, json: body, token: s.w.alice.token)
        XCTAssertEqual(made.status, .created, "\(made.json)")
        let id = try XCTUnwrap(made.json["id"] as? String)
        let done = try await finalize(s, id)
        XCTAssertEqual(done.status, .ok, "\(done.json)")
        return id
    }

    func frozenVersion(_ document: String) async throws -> String? {
        let id = try await value("SELECT coalesce(layout_version_id::text, '') AS v FROM invoice_documents WHERE id = '\(document)'", as: String.self)
        return id.isEmpty ? nil : id.uppercased()
    }

    func adjustments(_ r: RenderResp) -> [String: [String: String]] {
        Dictionary((r.json["adjustments"] as? [[String: String]] ?? []).map { ($0["element"] ?? "", $0) }, uniquingKeysWith: { a, _ in a })
    }

    /// Every text a copy would put on paper for a sample document of this kind.
    func printed(_ layoutID: String, kind: String, corrected: Bool = false) async throws -> [String] {
        let params = try await value("SELECT params::text AS v FROM invoice_layout_versions WHERE layout_id = '\(layoutID)' ORDER BY version DESC LIMIT 1", as: String.self)
        var doc = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(InvoiceLayoutSample.document(sender: nil).utf8)) as? [String: Any])
        doc["kind"] = kind
        if corrected { doc["corrected_invoice"] = ["number": "2031-001", "issue_date": "2031-01-02"] }
        let layout = try InvoicePositionalLayout.fromStored(params)
        let data = try InvoicePositionalData.prepare(try JSONSerialization.data(withJSONObject: doc), attach: false, layout: layout, assets: [:]).data
        let elements = data.pages.flatMap(\.elements) + (data.header?.elements ?? []) + data.rows.flatMap(\.elements)
        return elements.compactMap(\.text).filter { !$0.isEmpty } + [data.title]
    }
}

final class InvoiceLayoutKindTests: InvoiceLayoutKindTestBase {

    /// The way of the card: duplicate the invoice layout, use the copy for another kind; finished documents keep their look.
    func testDuplicateInvoiceLayoutAndUseItForAnotherKind() async throws {
        let s = try await setup()
        let original = try await importedID(s)
        let chosen = try await use(s, "invoice", original)
        XCTAssertEqual(chosen.status, .ok, "\(chosen.json)")
        let invoice = try await finalDocument(s)
        let invoiceLayout = try await frozenVersion(invoice)

        let copy = try await duplicate(s, original, "quote")
        XCTAssertEqual(copy.status, .created, "\(copy.json)")
        let id = try XCTUnwrap(copy.json["id"] as? String)
        XCTAssertNotEqual(id, original)
        XCTAssertEqual(copy.json["name"] as? String, "Briefbogen · Rechnung (Angebot)")
        XCTAssertEqual(params(copy)["document_kind"] as? String, "quote")
        XCTAssertEqual(adjustments(copy)["title"]?["action"], "retitled")
        XCTAssertEqual(adjustments(copy)["title"]?["text"], "ANGEBOT")
        XCTAssertEqual(adjustments(copy)["next-title"]?["text"], "ANGEBOT")
        XCTAssertEqual(adjustments(copy)["term-label"]?["action"], "hidden", "a quote asks for no payment")
        XCTAssertEqual(adjustments(copy)["balance-label"]?["action"], "hidden")
        XCTAssertNil(adjustments(copy)["head-price"], "a quote has prices")
        let hidden = (params(copy)["hidden"] as? [[String: String]] ?? []).compactMap { $0["element"] }
        XCTAssertTrue(hidden.contains("balance-label"), "\(hidden)")
        let untouched = try await send(s, .GET, "/layouts/\(original)")
        XCTAssertEqual(params(untouched)["document_kind"] as? String, "invoice")
        XCTAssertEqual(untouched.json["version"] as? Int, 1)

        // Each layout only for its own kind
        let quoteType = try await documentType(s, "quote")
        let before = try await final(s, type: quoteType)
        try await aEq(try await frozenVersion(before), nil)
        let wrongCopy = try await use(s, "invoice", id), wrongOriginal = try await use(s, "quote", original)
        XCTAssertEqual(issue(wrongCopy), "layout_id:kind_mismatch", "\(wrongCopy.json)")
        XCTAssertEqual(issue(wrongOriginal), "layout_id:kind_mismatch", "\(wrongOriginal.json)")
        let everything = try await assign(s, [["layout_id": id]])
        XCTAssertEqual(everything.status, .unprocessableEntity, "\(everything.json)")

        let used = try await use(s, "quote", id)
        XCTAssertEqual(used.status, .ok, "\(used.json)")
        let quote = try await final(s, type: quoteType)
        try await aEq(try await frozenVersion(quote), copy.json["version_id"] as? String)
        try await aEq(try await frozenVersion(invoice), invoiceLayout)
        try await aEq(try await frozenVersion(before), nil)

        // Back to the standard layout; the finished quote keeps the copy
        let reset = try await use(s, "quote", nil)
        XCTAssertEqual(reset.status, .ok, "\(reset.json)")
        let after = try await final(s, type: quoteType)
        try await aEq(try await frozenVersion(after), nil)
        try await aEq(try await frozenVersion(quote), copy.json["version_id"] as? String)

        // The preview of the copy is a quote
        let asked = try await send(s, .POST, "/layouts/\(id)/preview")
        XCTAssertEqual(asked.status, .accepted, "\(asked.json)")
        let input = try await value("SELECT input AS v FROM invoice_previews ORDER BY created_at DESC LIMIT 1", as: String.self)
        XCTAssertTrue(input.contains("\"kind\":\"quote\""), input)
    }

    func testEveryKindPrintsItsOwnTitleAndNothingThatDoesNotFit() async throws {
        let s = try await setup()
        let original = try await importedID(s)
        var copies: [String: String] = [:]
        for kind in ["quote", "order_confirmation", "delivery_note", "credit_note"] {
            let r = try await duplicate(s, original, kind)
            XCTAssertEqual(r.status, .created, "\(r.json)")
            copies[kind] = r.json["id"] as? String
        }
        for (kind, title) in [("quote", "ANGEBOT"), ("order_confirmation", "AUFTRAGSBESTÄTIGUNG"), ("delivery_note", "LIEFERSCHEIN"), ("credit_note", "GUTSCHRIFT")] {
            let texts = try await printed(try XCTUnwrap(copies[kind]), kind: kind, corrected: kind == "credit_note")
            let all = texts.joined(separator: "\n")
            XCTAssertTrue(texts.contains(title), "\(kind): \(all)")
            XCTAssertFalse(texts.contains("RECHNUNG"), "\(kind): \(all)")
            for demand in ["ZAHLUNGSZIEL", "ZU ZAHLENDER", "OHNE ABZUG", "Fällig am", "BEREITS BEZAHLT"] { XCTAssertFalse(all.contains(demand), "\(kind) \(demand): \(all)") }
            if kind == "delivery_note" {
                for price in ["€", "PREIS", "SUMME", "Summe", "MwSt", "1.322", "460,00", "111,00", "18,50"] { XCTAssertFalse(all.contains(price), "\(price): \(all)") }
                XCTAssertTrue(all.contains("SCHILDER"), all)
            } else {
                XCTAssertTrue(all.contains("SUMME BRUTTO") && all.contains("1.322,09"), "\(kind): \(all)")
            }
            if kind == "quote" { XCTAssertTrue(all.contains("Gültig bis"), all) }
            if kind == "credit_note" { XCTAssertTrue(all.contains("Zu Rechnung 2031-001"), all) }
        }
        // A copy of a copy back to the invoice gets its title again
        let back = try await duplicate(s, try XCTUnwrap(copies["quote"]), "invoice")
        XCTAssertEqual(back.status, .created, "\(back.json)")
        let texts = try await printed(try XCTUnwrap(back.json["id"] as? String), kind: "invoice")
        XCTAssertTrue(texts.contains("RECHNUNG"), "\(texts)")
        XCTAssertTrue(texts.joined().contains("ZU ZAHLENDER BETRAG"), "what was hidden for the quote comes back: \(texts)")
    }

    /// The kind of an exported copy travels with the file.
    func testExportedCopyKeepsItsKind() async throws {
        let s = try await setup()
        let copy = try await duplicate(s, try await importedID(s), "delivery_note")
        let file = try await send(s, .GET, "/layouts/\(try XCTUnwrap(copy.json["id"] as? String))/export")
        XCTAssertEqual(file.status, .ok)
        let again = try await importLayout(s, file.body)
        XCTAssertEqual(params(again)["document_kind"] as? String, "delivery_note", "\(again.json)")
    }

    func testParameterLayoutCopyLeavesOutPaymentTexts() async throws {
        let s = try await setup()
        var p = params()
        p["texts"] = ["header": "Guten Tag", "footer": "Bitte zahlen Sie innerhalb von 14 Tagen."]
        let made = try await createLayout(s, params: p)
        XCTAssertEqual(made.status, .created, "\(made.json)")
        let copy = try await duplicate(s, try XCTUnwrap(made.json["id"] as? String), "delivery_note")
        XCTAssertEqual(copy.status, .created, "\(copy.json)")
        XCTAssertEqual((params(copy)["texts"] as? [String: String]), ["header": "Guten Tag"])
        XCTAssertEqual(adjustments(copy)["footer"]?["action"], "removed")
    }

    func testDuplicateChecksInputRightsAndTenant() async throws {
        let s = try await setup()
        let id = try await importedID(s)
        let unknownKind = try await duplicate(s, id, "reminder"), missing = try await duplicate(s, UUID().uuidString, "quote")
        XCTAssertEqual(issue(unknownKind), "document_kind:invalid", "\(unknownKind.json)")
        XCTAssertEqual(missing.status, .notFound)
        let member = try await addUser("member", handle: "membr", tenant: s.w.tenantA, by: s.w.alice)
        let weak = try await duplicate(s, id, "quote", token: member.token)
        XCTAssertEqual(weak.status, .forbidden, "\(weak.json)")
        let second = try await call(app1, .POST, "api/v1/tenants", json: ["name": "Zweiter Mandant"], token: s.w.alice.token)
        let tenantB = try XCTUnwrap(second.json["id"] as? String)
        let carol = try await addUser("owner", handle: "carol", tenant: tenantB, by: s.w.alice)
        try await setModule(tenantB, true, by: carol)
        let foreign = try await send(s, .POST, "/layouts/\(id)/duplicate", Data(#"{"document_kind":"quote"}"#.utf8), type: "application/json", token: carol.token, tenant: tenantB)
        XCTAssertEqual(foreign.status, .notFound, "\(foreign.json)")
        let badKind = try await use(s, "reminder", id)
        XCTAssertEqual(badKind.status, .notFound, "\(badKind.json)")
        try await aEq(try await count("invoice_layouts"), 1)
    }

    /// The same way for agents.
    func testAgentDuplicatesAndAssigns() async throws {
        let s = try await setup()
        let id = try await importedID(s)
        let made = try await call(app1, .POST, "api/v1/auth/api-tokens", json: ["name": "MCP Test", "scopes": ["invoice.layouts.read", "invoice.layouts.write"], "tenant_id": s.w.tenantA], token: s.w.alice.token)
        let token = try XCTUnwrap(made.json["token"] as? String)
        func tool(_ name: String, _ arguments: [String: Any]) async throws -> [String: Any] {
            let r = try await call(app2, .POST, "mcp", json: ["jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": ["name": name, "arguments": arguments]], token: token)
            let result = r.json["result"] as? [String: Any] ?? [:]
            XCTAssertEqual(result["isError"] as? Bool, false, "\(name): \(r.json)")
            return result["structuredContent"] as? [String: Any] ?? [:]
        }
        let copy = try await tool("invoice_duplicate_layout", ["layout_id": id, "document_kind": "delivery_note", "name": "Lieferbogen"])
        XCTAssertEqual(copy["name"] as? String, "Lieferbogen")
        XCTAssertFalse((copy["adjustments"] as? [Any] ?? []).isEmpty)
        let copyID = try XCTUnwrap(copy["id"] as? String)
        _ = try await tool("invoice_set_default_layout", ["layout_id": copyID, "document_kind": "delivery_note"])
        let list = try await tool("invoice_list_layouts", [:])
        let assigned = (list["assignments"] as? [[String: Any]] ?? []).map { "\($0["document_kind"] ?? "-"):\($0["layout_id"] ?? "-")" }
        XCTAssertEqual(assigned, ["delivery_note:\(copyID)"])
        _ = try await tool("invoice_set_default_layout", ["layout_id": "standard", "document_kind": "delivery_note"])
        try await aEq(try await count("invoice_layout_assignments"), 0)
    }
}

/// A real worker prints one document of every kind in copies of the imported layout; invoice and credit note carry a valid e-invoice.
/// Skipped without Typst and qpdf. The files go on to veraPDF (`LH_RENDER_OUT`) and the KoSIT validator (`LH_EINVOICE_OUT`).
final class InvoiceLayoutKindE2ETests: InvoiceEInvoiceTestBase {
    override var testModules: [any HubModule] { InstalledModules.all }

    func testCopiedLayoutsPrintEveryKind() async throws {
        try await RenderFixtures.requireTools(qpdf: true)
        let s = try await completeSetup(), token = s.w.alice.token, path = base(s.w.tenantA)
        let file = try XCTUnwrap(try JSONSerialization.jsonObject(with: PositionalFixture.file()) as? [String: Any])
        let imported = try await call(app1, .POST, path + "/layouts/import", json: file, token: token)
        let original = try XCTUnwrap(imported.json["id"] as? String, "\(imported.json)")

        var types = ["invoice": s.typeID]
        for (kind, name) in InvoiceLayoutKindTestBase.kindNames where kind != "invoice" {
            let code = String(kind.prefix(2))
            let made = try await series(s.w, code: code, format: code.uppercased() + "-{N:4}")
            let type = try await call(app1, .POST, path + "/document-types", json: ["code": kind, "name": name, "kind": kind, "default_series_id": try XCTUnwrap(made.json["id"] as? String)], token: token)
            types[kind] = try XCTUnwrap(type.json["id"] as? String, "\(type.json)")
        }
        for kind in types.keys.sorted() {
            var layout = original
            if kind != "invoice" {
                let copy = try await call(app1, .POST, path + "/layouts/\(original)/duplicate", json: ["document_kind": kind], token: token)
                layout = try XCTUnwrap(copy.json["id"] as? String, "\(copy.json)")
            }
            let used = try await call(app2, .PUT, path + "/layout-assignments/\(kind)", json: ["layout_id": layout], token: token)
            XCTAssertEqual(used.status, .ok, "\(used.json)")
        }

        var documents = ["invoice": try await finalInvoice(s)]
        for kind in ["quote", "order_confirmation", "delivery_note"] {
            var body = completeBody(s)
            body["document_type_id"] = types[kind]; body["skonto_percent"] = nil; body["skonto_days"] = nil
            documents[kind] = try await finalInvoice(s, body)
        }
        let credit = try await call(app1, .POST, s.docs + "/\(documents["invoice"]!)/credit-note", json: ["document_type_id": types["credit_note"]!, "issue_date": "2026-11-25"], token: token)
        let creditID = try XCTUnwrap(credit.json["id"] as? String, "\(credit.json)")
        let patched = try await call(app1, .PATCH, s.docs + "/\(creditID)", json: ["due_date": "2026-12-09"], token: token)
        XCTAssertEqual(patched.status, .ok, "\(patched.json)")
        let finished = try await finalize(s, creditID)
        XCTAssertEqual(finished.status, .ok, "\(finished.json)")
        documents["credit_note"] = creditID

        let worker = try startRenderWorker()
        defer { if worker.isRunning { kill(worker.processIdentifier, SIGKILL) } }
        try await waitFor("every kind rendered", timeout: 180) { try await count("invoice_render_states") == 5 }

        let titles = ["invoice": "RECHNUNG", "credit_note": "GUTSCHRIFT", "quote": "ANGEBOT", "order_confirmation": "AUFTRAGSBESTÄTIGUNG", "delivery_note": "LIEFERSCHEIN"]
        for (kind, id) in documents {
            let pdf = try await pdf(s, id, via: app2)
            XCTAssertEqual(pdf.status, .ok, kind)
            let text = try await RenderFixtures.extract(pdf.body)
            XCTAssertTrue(text.contains(titles[kind]!), "\(kind)\n\(text)")
            if kind != "invoice" { XCTAssertFalse(text.contains("RECHNUNG"), "\(kind)\n\(text)") }
            if kind == "delivery_note" { XCTAssertFalse(text.contains("€") || text.contains("49,99") || text.contains("178,46"), text) }
            // The number follows the title at one space, whatever the length of the title
            let number = try await value("SELECT number AS v FROM invoice_documents WHERE id = '\(id)'", as: String.self)
            let words = try await PositionalFixture.words(pdf.body).filter { $0.page == 1 }
            let title = try XCTUnwrap(words.first { $0.text == titles[kind]! }, kind), printed = try XCTUnwrap(words.first { $0.text == number }, kind)
            XCTAssertTrue((3...14).contains(printed.x0 - title.x1), "\(kind): gap \(printed.x0 - title.x1)")
            XCTAssertLessThanOrEqual(printed.x1, 414.5, "\(kind): the number stays in its place before the date")
            try RenderFixtures.keep(pdf.body, as: "e2e-layout-kind-" + kind.replacingOccurrences(of: "_", with: "-"))
            guard kind == "invoice" || kind == "credit_note", let out = ProcessInfo.processInfo.environment["LH_EINVOICE_OUT"] else { continue }
            try FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)
            for (format, suffix) in [("facturx", "en16931"), ("xrechnung", "xrechnung")] {
                let xml = try await eInvoice(s, id, format: format)
                XCTAssertEqual(xml.status, .ok, "\(kind) \(xml.json)")
                try xml.body.write(to: URL(fileURLWithPath: out).appendingPathComponent("e2e-layout-kind-\(kind.replacingOccurrences(of: "_", with: "-")).\(suffix).xml"))
            }
        }
    }
}
