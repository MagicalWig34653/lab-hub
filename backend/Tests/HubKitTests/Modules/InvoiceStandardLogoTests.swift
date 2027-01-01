import XCTVapor
import Fluent
import SQLKit
@testable import HubCore
@testable import HubKit
@testable import HubModuleInvoice

// Card 1EC875E5: a logo of one's own on the standard layout, without a layout file. Database, routes, jobs and object store are real; the renderer counts
// (`FakeRenderer`) except in the end-to-end test at the bottom. Invented pictures only.

final class InvoiceStandardLogoTests: InvoiceImportedLayoutTestBase {
    private let path = "/layouts/standard"

    private func put(_ s: Setup, _ sha: String?, via: Application? = nil) async throws -> RenderResp {
        try await send(s, .PATCH, path, json: ["logo_sha256": sha.map { $0 as Any } ?? NSNull()], via: via)
    }

    /// The way people go: upload, preview, new invoices carry it; replace and remove leave finished invoices alone.
    func testUploadPreviewReplaceAndRemove() async throws {
        let s = try await setup()
        let before = try await send(s, .GET, path)
        XCTAssertEqual(before.status, .ok, "\(before.json)")
        XCTAssertTrue(before.json["logo_sha256"] is NSNull); XCTAssertEqual(before.json["version"] as? Int, 0); XCTAssertEqual(before.json["is_default"] as? Bool, true)
        let plain = try await finalDocument(s)

        let first = TestImages.png(width: 60, height: 20), second = TestImages.png(width: 20, height: 60)
        let sha = try await logo(s, first)
        let set = try await put(s, sha, via: app2)
        XCTAssertEqual(set.status, .ok, "\(set.json)")
        XCTAssertEqual(set.json["logo_sha256"] as? String, sha); XCTAssertEqual(set.json["version"] as? Int, 1)
        let same = try await put(s, sha)
        XCTAssertEqual(same.json["version"] as? Int, 1, "the same logo again changes nothing")

        let renderer = FakeRenderer()
        let asked = try await send(s, .POST, path + "/preview")
        XCTAssertEqual(asked.status, .accepted, "\(asked.json)")
        let withLogo = try await finalDocument(s)
        try await withWorkers([makeWorkers(app1, renderer)]) { let p = try await previewsDone(), d = try await jobsDone(); return p == 1 && d == 2 }
        let shown = try await previewPDF(s, try XCTUnwrap(asked.json["id"] as? String))
        XCTAssertEqual(shown.status, .ok)
        XCTAssertEqual(renderer.layouts.filter { $0.logo == first }.count, 2, "preview and invoice")

        let other = try await logo(s, second)
        let replaced = try await put(s, other)
        XCTAssertEqual(replaced.json["version"] as? Int, 2)
        let afterReplace = try await finalDocument(s)
        let removed = try await put(s, nil)
        XCTAssertEqual(removed.status, .ok); XCTAssertTrue(removed.json["logo_sha256"] is NSNull)
        let afterRemove = try await finalDocument(s)
        try await withWorkers([makeWorkers(app2, renderer)]) { try await jobsDone() == 4 }
        XCTAssertEqual(renderer.layouts.filter { $0.logo == second }.count, 1)
        var versions: [Int] = [], keys: [String] = []
        for doc in [plain, withLogo, afterReplace, afterRemove] { let state = try await states(doc).first; versions.append(state?.layoutVersion ?? 0); keys.append(state?.layoutKey ?? "") }
        XCTAssertEqual(keys[0], "standard"); XCTAssertEqual(keys[3], "standard", "without a logo it is the built-in layout again")
        XCTAssertEqual(keys[1], keys[2]); XCTAssertEqual([versions[1], versions[2]], [1, 2], "a finished invoice keeps its logo")
    }

    func testPreviewWorksWithoutALogo() async throws {
        let s = try await setup(), renderer = FakeRenderer()
        let asked = try await send(s, .POST, path + "/preview")
        XCTAssertEqual(asked.status, .accepted, "\(asked.json)")
        try await withWorkers([makeWorkers(app1, renderer)]) { try await previewsDone() == 1 }
        XCTAssertEqual(renderer.layouts.first?.key, "standard")
        try await aEq(try await count("invoice_layouts"), 0, "looking stores nothing")
    }

    /// One place for the logo of the standard layout: it is no entry of the list, and the routes for other layouts do not reach it.
    func testStandardLayoutIsNoEntryOfTheList() async throws {
        let s = try await setup()
        let sha = try await logo(s)
        _ = try await put(s, sha)
        let list = try await send(s, .GET, "/layouts")
        XCTAssertEqual((list.json["items"] as? [Any])?.count, 0)
        XCTAssertEqual((list.json["standard"] as? [String: Any])?["logo_sha256"] as? String, sha)
        let id = try await value("SELECT id::text AS v FROM invoice_layouts", as: String.self)
        let calls: [(HTTPMethod, String, [String: Any], HTTPStatus)] = [
            (.PATCH, "/layouts/\(id)", ["name": "Anders"], .notFound), (.DELETE, "/layouts/\(id)", [:], .notFound), (.POST, "/layouts/\(id)/versions", ["params": params()], .notFound),
            (.PUT, "/layout-assignments/invoice", ["layout_id": id], .unprocessableEntity), (.PUT, "/layout-assignments", ["items": [["layout_id": id]]], .unprocessableEntity)]
        for (method, path, body, status) in calls {
            let r = try await send(s, method, path, json: body)
            XCTAssertEqual(r.status, status, "\(method) \(path): \(r.json)")
        }
        for (body, expected) in [(["logo_sha256": "x"] as [String: Any], "logo_sha256:invalid"), (["logo_sha256": String(repeating: "0", count: 64)], "logo_sha256:not_found"),
                                 ([:], "logo_sha256:required"), (["logo_sha256": sha, "name": "x"], "name:unknown")] {
            let r = try await send(s, .PATCH, path, json: body)
            XCTAssertEqual(r.status, .unprocessableEntity); XCTAssertEqual(issue(r), expected)
        }
    }

    /// A layout chosen for invoices goes first; once it is no longer chosen, the standard layout with its logo is back.
    func testAChosenLayoutGoesFirst() async throws {
        let s = try await setup()
        _ = try await put(s, try await logo(s))
        let id = try await importedID(s)
        _ = try await send(s, .PUT, "/layout-assignments/invoice", json: ["layout_id": id])
        var read = try await send(s, .GET, path)
        XCTAssertEqual(read.json["is_default"] as? Bool, false)
        let imported = try await finalDocument(s)
        _ = try await send(s, .PUT, "/layout-assignments/invoice", json: ["layout_id": NSNull()])
        read = try await send(s, .GET, path)
        XCTAssertEqual(read.json["is_default"] as? Bool, true)
        let standard = try await finalDocument(s), renderer = FakeRenderer()
        try await withWorkers([makeWorkers(app1, renderer)]) { try await jobsDone() == 2 }
        let first = try await states(imported).first, second = try await states(standard).first
        XCTAssertEqual(first?.layoutKey, id.lowercased())
        XCTAssertNotEqual(second?.layoutKey, id.lowercased()); XCTAssertNotEqual(second?.layoutKey, "standard")
    }

    func testTwoInstancesKeepOneStandardLayout() async throws {
        let s = try await setup()
        let a = try await logo(s, TestImages.png(width: 30, height: 10)), b = try await logo(s, TestImages.png(width: 10, height: 30))
        async let one = put(s, a, via: app1)
        async let two = put(s, b, via: app2)
        let statuses = [try await one.status, try await two.status]
        XCTAssertEqual(statuses, [.ok, .ok])
        try await aEq(try await count("invoice_layouts"), 1)
        try await aEq(try await count("invoice_layout_versions"), 2)
    }

    func testRolesAndForeignTenants() async throws {
        let s = try await setup()
        let sha = try await logo(s)
        let declared = InvoiceModule().permissions
        func allowed(_ role: Role, _ p: String) -> Bool { declared.contains { $0.name == p && (role == .owner || $0.roles.contains(role)) } }
        for role in Role.allCases {
            let token = role == .owner ? s.w.alice.token : try await addUser(role.rawValue, handle: "u_" + role.rawValue, tenant: s.w.tenantA, by: s.w.alice).token
            let read = allowed(role, "invoice.master.read"), manage = allowed(role, "invoice.master.manage")
            let got = try await send(s, .GET, path, token: token), looked = try await send(s, .POST, path + "/preview", token: token), changed = try await send(s, .PATCH, path, json: ["logo_sha256": sha], token: token)
            XCTAssertEqual(got.status, read ? .ok : .forbidden, "\(role)"); XCTAssertEqual(looked.status, read ? .accepted : .forbidden, "\(role)")
            XCTAssertEqual(changed.status, manage ? .ok : .forbidden, "\(role)")
        }
        let tenantB = (try await call(app1, .POST, "api/v1/tenants", json: ["name": "Zweiter Mandant"], token: s.w.alice.token)).json["id"] as! String
        let carol = try await addUser("owner", handle: "carol", tenant: tenantB, by: s.w.alice)
        try await setModule(tenantB, true, by: carol)
        let theirs = try await send(s, .GET, path, token: carol.token, tenant: tenantB)
        XCTAssertEqual(theirs.status, .ok); XCTAssertTrue(theirs.json["logo_sha256"] is NSNull, "the logo of another company is not visible")
        let stolen = try await send(s, .PATCH, path, Data("{\"logo_sha256\":\"\(sha)\"}".utf8), type: "application/json", token: carol.token, tenant: tenantB)
        XCTAssertEqual(stolen.status, .unprocessableEntity); XCTAssertEqual(issue(stolen), "logo_sha256:not_found")
        let outside = try await send(s, .GET, path, token: carol.token)
        XCTAssertTrue([.notFound, .forbidden].contains(outside.status), "\(outside.status)")
    }

    func testMigrationRevertsAndAppliesAgain() async throws {
        let s = try await setup()
        _ = try await put(s, try await logo(s))
        _ = try await finalDocument(s)
        let m = try XCTUnwrap(InvoiceModule().migrations.first { $0.name.hasSuffix("_standard_logo") } as? any AsyncMigration), database = app1.db(.psql)
        _ = try await put(s, nil)
        _ = try await send(s, .POST, path + "/preview")
        try await m.revert(on: database)
        try await aEq(try await count("information_schema.columns", where: "table_name = 'invoice_layouts' AND column_name = 'is_standard'"), 0)
        try await aEq(try await count("invoice_previews"), 0)
        try await aEq(try await count("invoice_layouts", where: "archived_at IS NULL"), 0, "an older version must not list it as a layout of its own")
        try await m.prepare(on: database)
        let again = try await put(s, try await logo(s))
        XCTAssertEqual(again.status, .ok, "\(again.json)"); XCTAssertEqual(again.json["version"] as? Int, 1)
    }

    // MARK: MCP

    func testAgentSetsReplacesAndRemovesTheLogo() async throws {
        let s = try await setup()
        func token(_ scopes: [String]) async throws -> String {
            (try await call(app1, .POST, "api/v1/auth/api-tokens", json: ["name": "MCP Test", "scopes": scopes, "tenant_id": s.w.tenantA], token: s.w.alice.token)).json["token"] as? String ?? ""
        }
        func tool(_ token: String, _ name: String, _ arguments: [String: Any] = [:]) async throws -> (failed: Bool, content: [String: Any]) {
            let r = try await call(app2, .POST, "mcp", json: ["jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": ["name": name, "arguments": arguments]], token: token)
            let result = r.json["result"] as? [String: Any] ?? [:]
            return (result["isError"] as? Bool ?? true, result["structuredContent"] as? [String: Any] ?? [:])
        }
        let full = try await token(["invoice.layouts.read", "invoice.layouts.write"]), reader = try await token(["invoice.layouts.read"])
        let picture = TestImages.png(width: 40, height: 20)
        let arguments: [String: Any] = ["layout_id": "standard", "logo_base64": picture.base64EncodedString(), "logo_content_type": "image/png"]
        let set = try await tool(full, "invoice_update_layout", arguments)
        XCTAssertFalse(set.failed, "\(set.content)"); XCTAssertEqual(set.content["logo_sha256"] as? String, RenderFixtures.sha256(picture))
        let list = try await tool(reader, "invoice_list_layouts")
        XCTAssertEqual((list.content["standard"] as? [String: Any])?["logo_sha256"] as? String, RenderFixtures.sha256(picture))
        let asked = try await tool(reader, "invoice_preview_layout", ["layout_id": "standard"])
        XCTAssertFalse(asked.failed, "\(asked.content)"); XCTAssertEqual(asked.content["status"] as? String, "pending")

        let refused: [(String, [String: Any], String)] = [
            (reader, arguments, "insufficient_scope"),
            (full, ["layout_id": "standard", "name": "Anders"], "name: standard_layout"), (full, ["layout_id": "standard", "fonts": [["area": "document", "name": "x"]]], "fonts: standard_layout"),
            (full, ["layout_id": "standard"], "nothing_to_change"),
            (full, ["layout_id": "standard", "logo_base64": TestImages.jpeg(components: 4).base64EncodedString(), "logo_content_type": "image/jpeg"], "logo: cmyk")]
        for (token, arguments, expected) in refused {
            let r = try await tool(token, "invoice_update_layout", arguments)
            XCTAssertTrue(r.failed && "\(r.content)".contains(expected), "\(expected): \(r.content)")
        }
        let removed = try await tool(full, "invoice_update_layout", ["layout_id": "standard", "remove_logo": true])
        XCTAssertTrue(removed.content["logo_sha256"] is NSNull, "\(removed.content)")
    }
}

// MARK: End to end

/// Upload, preview and a finished invoice per logo with a real worker process: PDF/A-3 with the e-invoice inside. Skipped without Typst and qpdf.
/// The files go on to veraPDF (`LH_RENDER_OUT`) and the KoSIT validator (`LH_EINVOICE_OUT`).
final class InvoiceEInvoiceStandardLogoE2ETests: InvoiceEInvoiceTestBase {
    override var testModules: [any HubModule] { InstalledModules.all }

    func testTallWideAndTransparentLogosPrintTheEInvoice() async throws {
        try await RenderFixtures.requireTools(qpdf: true)
        let s = try await completeSetup(), token = s.w.alice.token, path = base(s.w.tenantA) + "/layouts"
        let worker = try startRenderWorker(kinds: [InvoiceRenderJob.kind, InvoicePreviewJob.kind])
        defer { if worker.isRunning { kill(worker.processIdentifier, SIGKILL) } }
        let plainDoc = try await finalInvoice(s)
        try await waitFor("invoice without a logo", timeout: 60) { try await count("invoice_render_states") == 1 }
        let plainPDF = try await pdf(s, plainDoc)
        let plain = try await PositionalFixture.words(plainPDF.body)
        let name = try XCTUnwrap(plain.first), logos = [("tall", TestImages.png(width: 60, height: 180)), ("wide", TestImages.png(width: 240, height: 60)), ("transparent", TestImages.png(width: 120, height: 40, clear: true))]
        for (i, (kind, picture)) in logos.enumerated() {
            var headers = HTTPHeaders(); headers.bearerAuthorization = BearerAuthorization(token: token); headers.replaceOrAdd(name: .contentType, value: "image/png")
            try await app1.test(.POST, path + "/logos", headers: headers, body: ByteBuffer(data: picture)) { res async throws in XCTAssertEqual(res.status, .created) }
            let set = try await call(app2, .PATCH, path + "/standard", json: ["logo_sha256": RenderFixtures.sha256(picture)], token: token)
            XCTAssertEqual(set.status, .ok, "\(set.json)")
            let asked = try await call(app1, .POST, path + "/standard/preview", token: token)
            let previewID = try XCTUnwrap(asked.json["id"] as? String, "\(asked.json)"), doc = try await finalInvoice(s)
            try await waitFor("\(kind) rendered", timeout: 60) { let n = try await count("invoice_render_states"), p = try await count("invoice_previews", where: "pdf IS NOT NULL"); return n == Int64(i + 2) && p == Int64(i + 1) }
            let printed = try await pdf(s, doc), facturx = try await eInvoice(s, doc), xr = try await eInvoice(s, doc, format: "xrechnung"), preview = try await raw(app1, .GET, base(s.w.tenantA) + "/previews/\(previewID)", token: token)
            XCTAssertEqual(printed.status, .ok, kind); XCTAssertEqual(preview.status, .ok, kind); XCTAssertEqual(xr.status, .ok, kind)
            for body in [printed.body, preview.body] { XCTAssertNotNil(body.range(of: Data("/Image".utf8)), "\(kind): the logo is inside") }

            // The logo stands beside the letterhead: the name stays where it was, and the address still fits the window of an envelope (ends 90 mm from the top)
            let words = try await PositionalFixture.words(printed.body).filter { $0.page == 1 }
            let moved = try XCTUnwrap(words.first { $0.text == name.text })
            XCTAssertEqual(moved.x0, name.x0, accuracy: 0.5, kind); XCTAssertEqual(moved.y0, name.y0, accuracy: 0.5, kind)
            let city = try XCTUnwrap(words.first { $0.text == "11111" }, "postal code of the customer")
            XCTAssertLessThan(city.y1, 90 / 25.4 * 72, kind)

            try RenderFixtures.keep(printed.body, as: "e2e-standard-logo-\(kind)"); try RenderFixtures.keep(preview.body, as: "e2e-standard-logo-\(kind)-preview")
            if let out = ProcessInfo.processInfo.environment["LH_EINVOICE_OUT"] {
                try FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)
                try facturx.body.write(to: URL(fileURLWithPath: out).appendingPathComponent("e2e-standard-logo-\(kind).en16931.xml"))
                try xr.body.write(to: URL(fileURLWithPath: out).appendingPathComponent("e2e-standard-logo-\(kind).xrechnung.xml"))
            }
        }
        let unchanged = try await pdf(s, plainDoc, via: app2)
        XCTAssertEqual(unchanged.body, plainPDF.body, "a finished PDF never changes")
    }
}
