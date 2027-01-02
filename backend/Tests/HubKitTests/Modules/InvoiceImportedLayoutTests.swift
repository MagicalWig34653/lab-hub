import XCTVapor
import Fluent
import SQLKit
@testable import HubCore
@testable import HubKit
@testable import HubModuleInvoice

// Imported layouts over HTTP and MCP: import, logo, fonts, preview, default for invoices, rename, delete, export. Database, routes, jobs and object store
// are real, the renderer counts (`FakeRenderer`); the real PDF is checked in `InvoiceRenderPositionalTests` and in the end-to-end test below.

class InvoiceImportedLayoutTestBase: InvoiceLayoutTestBase {
    func send(_ s: Setup, _ method: HTTPMethod, _ path: String, _ data: Data = Data(), type: String? = nil, token: String? = nil, via: Application? = nil, tenant: String? = nil) async throws -> RenderResp {
        var headers = HTTPHeaders()
        headers.bearerAuthorization = BearerAuthorization(token: token ?? s.w.alice.token)
        if let type { headers.replaceOrAdd(name: .contentType, value: type) }
        let box = UnsafeSendableBox<RenderResp?>(nil)
        try await (via ?? app1).test(method, base(tenant ?? s.w.tenantA) + path, headers: headers, body: ByteBuffer(data: data)) { res async throws in
            box.value = RenderResp(status: res.status, headers: res.headers, body: Data(buffer: res.body))
        }
        return box.value!
    }

    func send(_ s: Setup, _ method: HTTPMethod, _ path: String, json: [String: Any], token: String? = nil, via: Application? = nil) async throws -> RenderResp {
        try await send(s, method, path, try JSONSerialization.data(withJSONObject: json), type: "application/json", token: token, via: via)
    }

    func importLayout(_ s: Setup, _ data: Data? = nil, token: String? = nil, via: Application? = nil) async throws -> RenderResp {
        try await send(s, .POST, "/layouts/import", try data ?? PositionalFixture.file(), type: "application/json", token: token, via: via)
    }

    func importedID(_ s: Setup, _ data: Data? = nil) async throws -> String {
        let r = try await importLayout(s, data)
        XCTAssertEqual(r.status, .created, "\(r.json)")
        return try XCTUnwrap(r.json["id"] as? String)
    }

    func params(_ r: RenderResp) -> [String: Any] { r.json["params"] as? [String: Any] ?? [:] }
    func issue(_ r: RenderResp) -> String? { (r.json["errors"] as? [[String: Any]])?.first.map { "\($0["field"] ?? "?"):\($0["code"] ?? "?")" } }
}

final class InvoiceImportedLayoutTests: InvoiceImportedLayoutTestBase {

    /// The way people go: import, put in the logo, look at the preview, choose as default, finalize an invoice.
    func testImportLogoPreviewDefaultAndFinalInvoice() async throws {
        let s = try await setup()
        let created = try await importLayout(s)
        XCTAssertEqual(created.status, .created, "\(created.json)")
        let id = try XCTUnwrap(created.json["id"] as? String)
        XCTAssertEqual(created.json["name"] as? String, "Briefbogen · Rechnung")
        XCTAssertEqual(created.json["is_default"] as? Bool, false)
        XCTAssertEqual(params(created)["schema"] as? Int, 2); XCTAssertEqual(params(created)["logo_place"] as? Bool, true)
        XCTAssertEqual((params(created)["warnings"] as? [Any])?.count, 0)
        XCTAssertNil(params(created)["layout"], "coordinates come with the export only")

        // Logo in print resolution
        let png = TestImages.png(width: 60, height: 30)
        let sha = try await logo(s, png)
        let changed = try await send(s, .PATCH, "/layouts/\(id)", json: ["logo_sha256": sha], via: app2)
        XCTAssertEqual(changed.status, .ok, "\(changed.json)")
        XCTAssertEqual(changed.json["version"] as? Int, 2); XCTAssertEqual(params(changed)["logo_sha256"] as? String, sha)

        // Preview without any document
        let asked = try await send(s, .POST, "/layouts/\(id)/preview")
        XCTAssertEqual(asked.status, .accepted, "\(asked.json)")
        let previewID = try XCTUnwrap(asked.json["id"] as? String)
        let renderer = FakeRenderer()
        try await withWorkers([makeWorkers(app2, renderer)]) { try await previewsDone() == 1 }
        let shown = try await previewPDF(s, previewID)
        XCTAssertEqual(shown.status, .ok)
        XCTAssertTrue(String(decoding: shown.body, as: UTF8.self).contains("preview true"))
        XCTAssertEqual(renderer.layouts.last?.assets[sha]?.data, png)

        // Default for invoices
        let chosen = try await send(s, .PUT, "/layout-assignments/invoice", json: ["layout_id": id])
        XCTAssertEqual(chosen.status, .ok, "\(chosen.json)")
        let read = try await send(s, .GET, "/layouts/\(id)", via: app2)
        XCTAssertEqual(read.json["is_default"] as? Bool, true)
        let doc = try await finalDocument(s)
        try await withWorkers([makeWorkers(app1, renderer)]) { try await jobsDone() >= 1 }
        XCTAssertEqual(renderer.layouts.last?.key, id.lowercased()); XCTAssertEqual(renderer.layouts.last?.version, 2)
        XCTAssertNotNil(renderer.layouts.last?.positional)
        let state = try await states(doc)
        XCTAssertEqual(state.first?.layoutKey, id.lowercased())

        // Back to the standard layout
        let reset = try await send(s, .PUT, "/layout-assignments/invoice", json: ["layout_id": NSNull()])
        XCTAssertEqual(reset.status, .ok); XCTAssertEqual((reset.json["items"] as? [Any])?.count, 0)
        let after = try await send(s, .GET, "/layouts/\(id)")
        XCTAssertEqual(after.json["is_default"] as? Bool, false)
    }

    func testChoosingTheDefaultKeepsOtherAssignments() async throws {
        let s = try await setup()
        let id = try await importedID(s)
        let other = try await createLayout(s, params: params())
        let plain = try XCTUnwrap(other.json["id"] as? String)
        let before = try await assign(s, [["document_kind": "quote", "layout_id": plain], ["document_kind": "invoice", "layout_id": plain]])
        XCTAssertEqual(before.status, .ok, "\(before.json)")
        let r = try await send(s, .PUT, "/layout-assignments/invoice", json: ["layout_id": id])
        let map = Dictionary(uniqueKeysWithValues: (r.json["items"] as? [[String: Any]] ?? []).map { ($0["document_kind"] as? String ?? "", ($0["layout_id"] as? String ?? "").lowercased()) })
        XCTAssertEqual(map, ["quote": plain.lowercased(), "invoice": id.lowercased()])
        // Such a layout prints the word for invoices, so it cannot be chosen for other kinds
        for item in [["layout_id": id], ["document_kind": "quote", "layout_id": id]] {
            let refused = try await assign(s, [item])
            XCTAssertEqual(refused.status, .unprocessableEntity)
            XCTAssertEqual((refused.json["errors"] as? [[String: Any]])?.first?["code"] as? String, "kind_mismatch")
        }
        let unknown = try await send(s, .PUT, "/layout-assignments/invoice", json: ["layout_id": UUID().uuidString])
        XCTAssertEqual(unknown.status, .unprocessableEntity); XCTAssertEqual(issue(unknown), "layout_id:not_found")
        let missing = try await send(s, .PUT, "/layout-assignments/invoice", json: [:])
        XCTAssertEqual(missing.status, .unprocessableEntity)
    }

    func testRefusedFilesLeaveNothingBehind() async throws {
        let s = try await setup()
        for (data, expected) in [(Data("{}".utf8), "file:not_a_layout"), (try PositionalFixture.file { $0["formatVersion"] = 9 }, "file:newer_version"), (Data(), "file:not_a_layout")] {
            let r = try await importLayout(s, data)
            XCTAssertEqual(r.status, .unprocessableEntity); XCTAssertEqual(issue(r), expected)
        }
        try await aEq(try await count("invoice_layouts"), 0)
        try await aEq(try await count("invoice_layout_assets"), 0)
        try await aEq(try await count("files"), 0)
    }

    /// Same file twice makes two layouts with different names; both at once on two instances as well.
    func testImportingTwiceNumbersTheName() async throws {
        let s = try await setup()
        let names = try await withThrowingTaskGroup(of: String.self) { group in
            for i in 0..<4 { group.addTask { [s] in try await self.importLayout(s, via: i % 2 == 0 ? self.app1 : self.app2).json["name"] as? String ?? "?" } }
            var out: [String] = []
            for try await n in group { out.append(n) }
            return out.sorted()
        }
        XCTAssertEqual(names, ["Briefbogen · Rechnung", "Briefbogen · Rechnung (2)", "Briefbogen · Rechnung (3)", "Briefbogen · Rechnung (4)"])
        try await aEq(try await count("invoice_layout_assets"), 1, "the same picture is stored once")
    }

    func testExportGivesTheFileBack() async throws {
        let s = try await setup()
        let id = try await importedID(s)
        let renamed = try await send(s, .PATCH, "/layouts/\(id)", json: ["name": "Mein Briefbogen"])
        XCTAssertEqual(renamed.json["name"] as? String, "Mein Briefbogen"); XCTAssertEqual(renamed.json["version"] as? Int, 1, "a new name is no new look")
        let r = try await send(s, .GET, "/layouts/\(id)/export", via: app2)
        XCTAssertEqual(r.status, .ok)
        XCTAssertEqual(r.headers.first(name: .contentDisposition), "attachment; filename=\"layout.taxlayout\"; filename*=UTF-8''Mein%20Briefbogen.taxlayout")
        let expected = try PositionalFixture.file { $0["name"] = "Mein Briefbogen" }
        XCTAssertEqual(try JSONDecoder().decode(JSONValue.self, from: r.body), try JSONDecoder().decode(JSONValue.self, from: expected))
        // Layouts made of parameters have no file
        let plain = try await createLayout(s, params: params())
        let refused = try await send(s, .GET, "/layouts/\(plain.json["id"] as! String)/export")
        XCTAssertEqual(refused.status, .conflict); XCTAssertEqual(refused.problemCode, "layout_not_exportable")
    }

    func testFontsCanBeUploadedAssignedAndRemoved() async throws {
        let s = try await setup()
        let id = try await importedID(s), font = TestFont.make()
        let up = try await send(s, .POST, "/layouts/fonts", font, type: "font/ttf")
        XCTAssertEqual(up.status, .created, "\(up.json)"); XCTAssertEqual(up.json["label"] as? String, "Muster Sans Bold")
        let sha = try XCTUnwrap(up.json["sha256"] as? String)
        let again = try await send(s, .POST, "/layouts/fonts", font, type: "font/ttf", via: app2)
        XCTAssertEqual(again.status, .created)
        let list = try await send(s, .GET, "/layouts/fonts")
        XCTAssertEqual((list.json["items"] as? [Any])?.count, 1)

        // A font whose maker forbids embedding never reaches the store
        let files = try await count("files")
        let forbidden = try await send(s, .POST, "/layouts/fonts", TestFont.make(rights: 2), type: "font/ttf")
        XCTAssertEqual(forbidden.status, .unprocessableEntity); XCTAssertEqual(issue(forbidden), "font:embedding_forbidden")
        try await aEq(try await count("files"), files)

        let use: [String: Any] = ["area": "letterhead", "name": "HelveticaNeue-Bold", "sha256": sha]
        let set = try await send(s, .PATCH, "/layouts/\(id)", json: ["fonts": [use]])
        XCTAssertEqual(set.status, .ok, "\(set.json)")
        let fonts = params(set)["fonts"] as? [[String: Any]] ?? []
        XCTAssertEqual(fonts.first { $0["area"] as? String == "letterhead" && $0["name"] as? String == "HelveticaNeue-Bold" }?["label"] as? String, "Muster Sans Bold")
        XCTAssertEqual(fonts.filter { $0["sha256"] is String }.count, 1)

        let inUse = try await send(s, .DELETE, "/layouts/fonts/\(sha)")
        XCTAssertEqual(inUse.status, .conflict); XCTAssertEqual(inUse.problemCode, "conflict")
        let cleared = try await send(s, .PATCH, "/layouts/\(id)", json: ["fonts": [use.merging(["sha256": NSNull()]) { _, n in n }]])
        XCTAssertEqual(cleared.status, .ok, "\(cleared.json)")
        let gone = try await send(s, .DELETE, "/layouts/fonts/\(sha)")
        XCTAssertEqual(gone.status, .noContent, "\(gone.json)")
        try await aEq(try await count("invoice_layout_fonts"), 0)
        try await aEq(try await count("files", where: "sha256 = '\(sha)'"), 0, "the font file is really gone")
        let missing = try await send(s, .PATCH, "/layouts/\(id)", json: ["fonts": [use]])
        XCTAssertEqual(missing.status, .unprocessableEntity); XCTAssertEqual(issue(missing), "fonts:not_found")
    }

    /// Deleting takes the layout out of the lists and the assignments; the finished invoice still gets the look it was finished with.
    func testDeletedLayoutKeepsFinishedInvoices() async throws {
        let s = try await setup()
        let id = try await importedID(s)
        _ = try await send(s, .PUT, "/layout-assignments/invoice", json: ["layout_id": id])
        let doc = try await finalDocument(s)
        let gone = try await send(s, .DELETE, "/layouts/\(id)")
        XCTAssertEqual(gone.status, .noContent, "\(gone.json)")
        for (method, path) in [(HTTPMethod.GET, "/layouts/\(id)"), (.GET, "/layouts/\(id)/export"), (.DELETE, "/layouts/\(id)"), (.POST, "/layouts/\(id)/preview")] {
            let r = try await send(s, method, path, via: app2)
            XCTAssertEqual(r.status, .notFound, "\(method) \(path)")
        }
        let list = try await send(s, .GET, "/layouts"), assigned = try await send(s, .GET, "/layout-assignments")
        XCTAssertEqual((list.json["items"] as? [Any])?.count, 0); XCTAssertEqual((assigned.json["items"] as? [Any])?.count, 0)
        let later = try await finalDocument(s)
        let renderer = FakeRenderer()
        try await withWorkers([makeWorkers(app1, renderer)]) { try await jobsDone() == 2 }
        let first = try await states(doc), second = try await states(later)
        XCTAssertEqual(first.first?.layoutKey, id.lowercased()); XCTAssertEqual(second.first?.layoutKey, "standard")
        let again = try await importLayout(s)
        XCTAssertEqual(again.json["name"] as? String, "Briefbogen · Rechnung", "the name is free again")
    }

    func testLogoIsRefusedWithoutAPlaceOrForOtherLayouts() async throws {
        let s = try await setup()
        let sha = try await logo(s)
        let without = try PositionalFixture.file { o in
            var l = o["layout"] as! [String: Any]
            l["media"] = [Any]()
            l["pages"] = (l["pages"] as! [[String: Any]]).map { p in
                var p = p; p["elements"] = (p["elements"] as! [[String: Any]]).filter { $0["kind"] as? String != "image" }; return p
            }
            o["layout"] = l
        }
        let id = try await importedID(s, without)
        let r = try await send(s, .PATCH, "/layouts/\(id)", json: ["logo_sha256": sha])
        XCTAssertEqual(r.status, .unprocessableEntity); XCTAssertEqual(issue(r), "logo_sha256:no_place")
        let plain = try await createLayout(s, params: params())
        let other = try await send(s, .PATCH, "/layouts/\(plain.json["id"] as! String)", json: ["logo_sha256": sha])
        XCTAssertEqual(other.status, .unprocessableEntity); XCTAssertEqual(issue(other), "logo_sha256:not_imported")
        for (body, expected) in [(["name": ""] as [String: Any], "name:invalid"), (["colour": 1], "colour:unknown"), (["logo_sha256": "x"], "logo_sha256:invalid"), (["fonts": 3], "fonts:invalid"),
                                 (["logo_sha256": String(repeating: "0", count: 64)], "logo_sha256:not_found")] {
            let bad = try await send(s, .PATCH, "/layouts/\(try await importedID(s))", json: body)
            XCTAssertEqual(bad.status, .unprocessableEntity); XCTAssertEqual(issue(bad), expected)
        }
    }

    /// The preview starts with the sender of the tenant and works before any settings exist.
    func testPreviewUsesTheOwnSender() async throws {
        let s = try await setup()
        let id = try await importedID(s)
        let put = try await call(app1, .PUT, base(s.w.tenantA) + "/settings", json: ["sender_name": "Muster GmbH", "sender_addition": "Büro und Technik", "mobile": "0170 000", "fax": "0123 000",
                                                                                      "city": "Musterstadt", "currency": "EUR"], token: s.w.alice.token)
        XCTAssertEqual(put.status, .ok, "\(put.json)")
        XCTAssertEqual(put.json["sender_addition"] as? String, "Büro und Technik"); XCTAssertEqual(put.json["mobile"] as? String, "0170 000"); XCTAssertEqual(put.json["fax"] as? String, "0123 000")
        _ = try await send(s, .POST, "/layouts/\(id)/preview")
        let own = try await value("SELECT input::jsonb -> 'sender' ->> 'sender_addition' AS v FROM invoice_previews", as: String.self)
        XCTAssertEqual(own, "Büro und Technik")
        try await db.raw("DELETE FROM invoice_previews").run()
        try await db.raw("DELETE FROM invoice_settings").run()
        let bare = try await send(s, .POST, "/layouts/\(id)/preview")
        XCTAssertEqual(bare.status, .accepted, "\(bare.json)")
    }

    func testRolesAndForeignTenants() async throws {
        let s = try await setup()
        let id = try await importedID(s)
        let up = try await send(s, .POST, "/layouts/fonts", TestFont.make(), type: "font/ttf")
        let sha = try XCTUnwrap(up.json["sha256"] as? String)
        let declared = InvoiceModule().permissions
        func allowed(_ role: Role, _ p: String) -> Bool { declared.contains { $0.name == p && (role == .owner || $0.roles.contains(role)) } }
        for role in Role.allCases where role != .owner {
            let token = try await addUser(role.rawValue, handle: "u_" + role.rawValue, tenant: s.w.tenantA, by: s.w.alice).token
            let read = allowed(role, "invoice.master.read"), manage = allowed(role, "invoice.master.manage")
            for path in ["/layouts/fonts", "/layouts/\(id)/export"] {
                let r = try await send(s, .GET, path, token: token)
                XCTAssertEqual(r.status, read ? .ok : .forbidden, "\(path) \(role)")
            }
            // Looking at a layout changes nothing, so it needs no more than reading
            let looked = try await send(s, .POST, "/layouts/\(id)/preview", token: token)
            XCTAssertEqual(looked.status, read ? .accepted : .forbidden, "preview \(role)")
            let writes: [(HTTPMethod, String, [String: Any], HTTPStatus)] = [
                (.PATCH, "/layouts/\(id)", ["name": "Neu"], .ok), (.PUT, "/layout-assignments/invoice", ["layout_id": id], .ok),
                (.DELETE, "/layouts/\(UUID().uuidString)", [:], .notFound), (.DELETE, "/layouts/fonts/\(String(repeating: "0", count: 64))", [:], .notFound),
                (.POST, "/layouts/import", [:], .unprocessableEntity), (.POST, "/layouts/fonts", [:], .unprocessableEntity)]
            for (method, path, body, ok) in writes {
                let r = try await send(s, method, path, json: body, token: token)
                XCTAssertEqual(r.status, manage ? ok : .forbidden, "\(method) \(path) \(role): \(r.json)")
            }
        }
        // Another tenant: nothing to see, nothing to use
        let tenantB = (try await call(app1, .POST, "api/v1/tenants", json: ["name": "Zweiter Mandant"], token: s.w.alice.token)).json["id"] as! String
        let carol = try await addUser("owner", handle: "carol", tenant: tenantB, by: s.w.alice)
        try await setModule(tenantB, true, by: carol)
        let calls: [(HTTPMethod, String, String)] = [(.GET, "/layouts/\(id)/export", ""), (.PATCH, "/layouts/\(id)", #"{"name":"x"}"#), (.DELETE, "/layouts/\(id)", ""), (.POST, "/layouts/\(id)/preview", ""), (.DELETE, "/layouts/fonts/\(sha)", "")]
        for (method, path, body) in calls {
            let r = try await send(s, method, path, Data(body.utf8), type: "application/json", token: carol.token, tenant: tenantB)
            XCTAssertEqual(r.status, .notFound, "\(method) \(path)")
        }
        let foreign = try await send(s, .PUT, "/layout-assignments/invoice", Data("{\"layout_id\":\"\(id)\"}".utf8), type: "application/json", token: carol.token, tenant: tenantB)
        XCTAssertEqual(foreign.status, .unprocessableEntity)
        let fonts = try await send(s, .GET, "/layouts/fonts", token: carol.token, tenant: tenantB)
        XCTAssertEqual((fonts.json["items"] as? [Any])?.count, 0)
        let own = try await send(s, .POST, "/layouts/import", try PositionalFixture.file(), type: "application/json", token: carol.token, tenant: tenantB)
        let ownID = try XCTUnwrap(own.json["id"] as? String)
        for body in ["{\"logo_sha256\":\"\(sha)\"}", "{\"fonts\":[{\"area\":\"letterhead\",\"name\":\"HelveticaNeue-Bold\",\"sha256\":\"\(sha)\"}]}"] {
            let r = try await send(s, .PATCH, "/layouts/\(ownID)", Data(body.utf8), type: "application/json", token: carol.token, tenant: tenantB)
            XCTAssertEqual(r.status, .unprocessableEntity, body)
        }
    }

    /// A real server takes files up to the limit (Vapor stops at 16 KiB without a rule).
    func testRealServerTakesLargeFiles() async throws {
        let s = try await setup()
        let big = try PositionalFixture.file { $0["comment"] = String(repeating: "x", count: 3 << 20) }
        var headers = HTTPHeaders()
        headers.bearerAuthorization = BearerAuthorization(token: s.w.alice.token); headers.contentType = .json
        try await app1.testable(method: .running(port: 0)).test(.POST, base(s.w.tenantA) + "/layouts/import", headers: headers, body: ByteBuffer(data: big)) { res async throws in
            XCTAssertEqual(res.status, .created, String(res.body.string.prefix(200)))
        }
    }

    func testMigrationRevertsAndAppliesAgain() async throws {
        let s = try await setup()
        let id = try await importedID(s)
        _ = try await send(s, .POST, "/layouts/\(id)/preview")
        let m = try XCTUnwrap(InvoiceModule().migrations.first { $0.name.hasSuffix("_positional_layouts") } as? any AsyncMigration), database = app1.db(.psql)
        func present() async throws -> [Int64] {
            [try await count("information_schema.tables", where: "table_name = 'invoice_layout_fonts'"),
             try await count("information_schema.columns", where: "table_name = 'invoice_layouts' AND column_name = 'archived_at'"),
             try await count("information_schema.columns", where: "table_name = 'invoice_settings' AND column_name IN ('sender_addition', 'mobile', 'fax')")]
        }
        try await aEq(try await present(), [1, 1, 3])
        try await m.revert(on: database)
        try await aEq(try await present(), [0, 0, 0])
        try await aEq(try await count("invoice_previews"), 0)
        try await m.prepare(on: database)
        try await aEq(try await present(), [1, 1, 3])
    }
}

// MARK: MCP

/// The same functions for agents: `invoice.layouts.read` reads, `invoice.layouts.write` changes; the role of the token's owner counts as in the app.
final class InvoiceLayoutMCPTests: InvoiceImportedLayoutTestBase {
    private let both = ["invoice.layouts.read", "invoice.layouts.write"]

    private func token(_ s: Setup, _ scopes: [String], by: TestSession? = nil) async throws -> String {
        let r = try await call(app1, .POST, "api/v1/auth/api-tokens", json: ["name": "MCP Test", "scopes": scopes, "tenant_id": s.w.tenantA], token: (by ?? s.w.alice).token)
        XCTAssertEqual(r.status, .created, "\(r.json)")
        return r.json["token"] as? String ?? ""
    }
    private func rpc(_ token: String, _ method: String, _ params: [String: Any] = [:]) async throws -> Resp {
        try await call(app2, .POST, "mcp", json: ["jsonrpc": "2.0", "id": 1, "method": method, "params": params], token: token)
    }
    private func tool(_ token: String, _ name: String, _ arguments: [String: Any] = [:]) async throws -> [String: Any] {
        let r = try await rpc(token, "tools/call", ["name": name, "arguments": arguments])
        let result = r.json["result"] as? [String: Any] ?? [:]
        XCTAssertEqual(result["isError"] as? Bool, false, "\(name): \(r.json)")
        return result["structuredContent"] as? [String: Any] ?? [:]
    }
    private func failure(_ token: String, _ name: String, _ arguments: [String: Any] = [:]) async throws -> String {
        let r = try await rpc(token, "tools/call", ["name": name, "arguments": arguments])
        let result = r.json["result"] as? [String: Any] ?? [:], error = (result["structuredContent"] as? [String: Any])?["error"] as? [String: Any]
        XCTAssertEqual(result["isError"] as? Bool, true, "\(name): \(r.json)")
        return "\(error?["code"] ?? "?") \(error?["message"] ?? "")"
    }
    private func names(_ token: String) async throws -> [String] {
        let tools = (try await rpc(token, "tools/list").json["result"] as? [String: Any])?["tools"] as? [[String: Any]] ?? []
        return tools.compactMap { $0["name"] as? String }.sorted()
    }

    func testAgentDoesTheWholeWay() async throws {
        let s = try await setup()
        let t = try await token(s, both)
        let file = String(decoding: try PositionalFixture.file(), as: UTF8.self)
        let made = try await tool(t, "invoice_import_layout", ["file": file])
        let id = try XCTUnwrap(made["id"] as? String)
        let logo = TestImages.png(width: 30, height: 20)
        let changed = try await tool(t, "invoice_update_layout", ["layout_id": id, "name": "Hausbogen", "logo_base64": logo.base64EncodedString(), "logo_content_type": "image/png"])
        XCTAssertEqual(changed["name"] as? String, "Hausbogen"); XCTAssertEqual((changed["params"] as? [String: Any])?["logo_sha256"] as? String, RenderFixtures.sha256(logo))

        let font = try await tool(t, "invoice_add_layout_font", ["font_base64": TestFont.make().base64EncodedString()])
        let sha = try XCTUnwrap(font["sha256"] as? String)
        let use: [String: Any] = ["area": "letterhead", "name": "HelveticaNeue-Bold", "sha256": sha]
        _ = try await tool(t, "invoice_update_layout", ["layout_id": id, "fonts": [use]])
        let list = try await tool(t, "invoice_list_layouts")
        XCTAssertEqual((list["fonts"] as? [Any])?.count, 1)
        XCTAssertEqual(((list["items"] as? [[String: Any]])?.first?["params"] as? [String: Any])?["schema"] as? Int, 2)
        let inUse = try await failure(t, "invoice_delete_layout_font", ["sha256": sha])
        XCTAssertTrue(inUse.hasPrefix("conflict"), inUse)
        _ = try await tool(t, "invoice_update_layout", ["layout_id": id, "fonts": [["area": "letterhead", "name": "HelveticaNeue-Bold"]], "remove_logo": true])
        _ = try await tool(t, "invoice_delete_layout_font", ["sha256": sha])

        let asked = try await tool(t, "invoice_preview_layout", ["layout_id": id])
        let previewID = try XCTUnwrap(asked["id"] as? String)
        let early = try await tool(t, "invoice_get_layout_preview", ["preview_id": previewID])
        XCTAssertEqual(early["status"] as? String, "pending")
        try await withWorkers([makeWorkers(app1, FakeRenderer())]) { try await previewsDone() == 1 }
        let done = try await tool(t, "invoice_get_layout_preview", ["preview_id": previewID])
        XCTAssertEqual(done["status"] as? String, "done")
        XCTAssertTrue(Data(base64Encoded: done["pdf_base64"] as? String ?? "")?.starts(with: Data("%PDF-".utf8)) ?? false)

        _ = try await tool(t, "invoice_set_default_layout", ["layout_id": id])
        let chosen = try await send(s, .GET, "/layouts/\(id)")
        XCTAssertEqual(chosen.json["is_default"] as? Bool, true, "the app shows what the agent did")
        _ = try await tool(t, "invoice_set_default_layout", ["layout_id": "standard"])
        let reset = try await send(s, .GET, "/layouts/\(id)")
        XCTAssertEqual(reset.json["is_default"] as? Bool, false)

        let exported = try await tool(t, "invoice_export_layout", ["layout_id": id])
        let again = try await tool(t, "invoice_import_layout", ["file": exported["file"] as? String ?? ""])
        XCTAssertEqual(again["name"] as? String, "Hausbogen (2)")
        _ = try await tool(t, "invoice_delete_layout", ["layout_id": id])
        let gone = try await send(s, .GET, "/layouts/\(id)")
        XCTAssertEqual(gone.status, .notFound)
        let logged = try await value("SELECT count(*)::bigint AS v FROM audit_log WHERE action LIKE 'invoice.layout.%' AND actor_user_id = '\(s.w.alice.userID)'", as: Int64.self)
        XCTAssertGreaterThanOrEqual(logged, 8)
    }

    func testScopesRolesAndArguments() async throws {
        let s = try await setup()
        let id = try await importedID(s)
        let reading = ["invoice_export_layout", "invoice_get_layout_preview", "invoice_list_layouts", "invoice_preview_layout"]
        let writing = ["invoice_add_layout_font", "invoice_delete_layout", "invoice_delete_layout_font", "invoice_duplicate_layout", "invoice_import_layout", "invoice_set_default_layout", "invoice_update_layout"]
        let reader = try await token(s, ["invoice.layouts.read"]), full = try await token(s, both)
        var listed = try await names(reader); XCTAssertEqual(listed, reading)
        listed = try await names(full); XCTAssertEqual(listed, (reading + writing).sorted())
        let member = try await addUser("member", handle: "membr", tenant: s.w.tenantA, by: s.w.alice)
        let weak = try await token(s, both, by: member)
        listed = try await names(weak); XCTAssertEqual(listed, reading, "a member may look, not change")
        for name in writing {
            let scope = try await failure(reader, name, ["layout_id": id]), role = try await failure(weak, name, ["layout_id": id])
            XCTAssertTrue(scope.hasPrefix("insufficient_scope"), "\(name) \(scope)"); XCTAssertTrue(role.hasPrefix("forbidden"), "\(name) \(role)")
        }
        let cases: [(String, [String: Any], String)] = [
            ("invoice_import_layout", ["file": "{}"], "file: not_a_layout"), ("invoice_import_layout", [:], "file: required"), ("invoice_update_layout", ["layout_id": id, "tenant_id": "x"], "tenant_id: unknown"),
            ("invoice_update_layout", ["layout_id": id, "logo_base64": "%%%", "logo_content_type": "image/png"], "logo_base64: invalid"), ("invoice_update_layout", ["layout_id": id], "layout_id: nothing_to_change"),
            ("invoice_update_layout", ["layout_id": id, "logo_base64": "AAAA", "remove_logo": true], "remove_logo: invalid"), ("invoice_set_default_layout", ["layout_id": "x"], "layout_id: invalid"),
            ("invoice_set_default_layout", [:], "layout_id: required"), ("invoice_add_layout_font", ["font_base64": TestFont.make(rights: 2).base64EncodedString()], "font: embedding_forbidden")]
        for (name, arguments, expected) in cases {
            let got = try await failure(full, name, arguments)
            XCTAssertTrue(got.contains(expected), "\(name): \(got)")
        }
        let unknown = try await failure(full, "invoice_delete_layout", ["layout_id": UUID().uuidString])
        XCTAssertTrue(unknown.hasPrefix("not_found"), unknown)
    }

    /// Pictures fit into a call, but only with a valid token; without one the server does not read a large body.
    func testLargeCallsNeedAValidToken() async throws {
        let s = try await setup()
        let t = try await token(s, both)
        let file = String(decoding: try PositionalFixture.file { $0["comment"] = String(repeating: "x", count: 2 << 20) }, as: UTF8.self)
        func body(_ file: String) throws -> ByteBuffer {
            ByteBuffer(data: try JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": ["name": "invoice_import_layout", "arguments": ["file": file]]] as [String: Any]))
        }
        let server = try app1.testable(method: .running(port: 0)), large = try body(file), tooLarge = try body(String(repeating: "x", count: MCP.maxBodyBytes))
        var headers = HTTPHeaders(); headers.contentType = .json; headers.bearerAuthorization = BearerAuthorization(token: t)
        try await server.test(.POST, "mcp", headers: headers, body: large) { res async throws in
            XCTAssertEqual(res.status, .ok); XCTAssertTrue(res.body.string.contains("\"isError\":false"), String(res.body.string.prefix(300)))
        }
        try await server.test(.POST, "mcp", headers: headers, body: tooLarge) { res async throws in XCTAssertEqual(res.status, .payloadTooLarge) }
        headers.bearerAuthorization = BearerAuthorization(token: "lhp_wrong")
        try await server.test(.POST, "mcp", headers: headers, body: large) { res async throws in XCTAssertEqual(res.status, .unauthorized) }
        try await aEq(try await count("invoice_layouts"), 1)
    }
}

// MARK: End to end

/// Import, logo, preview and a finished invoice with a real worker process: the imported look, PDF/A-3 with the e-invoice inside. Skipped without Typst and qpdf.
/// The files go on to veraPDF (`LH_RENDER_OUT`) and the KoSIT validator (`LH_EINVOICE_OUT`).
final class InvoiceEInvoiceImportedLayoutE2ETests: InvoiceEInvoiceTestBase {
    override var testModules: [any HubModule] { InstalledModules.all }

    func testImportedLayoutPrintsTheEInvoice() async throws {
        try await RenderFixtures.requireTools(qpdf: true)
        let s = try await completeSetup(), token = s.w.alice.token, path = base(s.w.tenantA)
        let file = try XCTUnwrap(try JSONSerialization.jsonObject(with: PositionalFixture.file()) as? [String: Any])
        let created = try await call(app1, .POST, path + "/layouts/import", json: file, token: token)
        XCTAssertEqual(created.status, .created, "\(created.json)")
        let id = try XCTUnwrap(created.json["id"] as? String)
        let chosen = try await call(app2, .PUT, path + "/layout-assignments/invoice", json: ["layout_id": id], token: token)
        XCTAssertEqual(chosen.status, .ok, "\(chosen.json)")
        let asked = try await call(app1, .POST, path + "/layouts/\(id)/preview", token: token)
        let previewID = try XCTUnwrap(asked.json["id"] as? String, "\(asked.json)")
        let doc = try await finalInvoice(s)
        let worker = try startRenderWorker(kinds: [InvoiceRenderJob.kind, InvoicePreviewJob.kind])
        defer { if worker.isRunning { kill(worker.processIdentifier, SIGKILL) } }
        try await waitFor("invoice and preview rendered", timeout: 120) { let n = try await count("invoice_render_states"), p = try await count("invoice_previews", where: "pdf IS NOT NULL"); return n == 1 && p == 1 }

        let pdf = try await pdf(s, doc, via: app2), facturx = try await eInvoice(s, doc), xr = try await eInvoice(s, doc, format: "xrechnung")
        XCTAssertEqual(pdf.status, .ok); XCTAssertEqual(facturx.status, .ok, "\(facturx.json)"); XCTAssertEqual(xr.status, .ok, "\(xr.json)")
        let dir = try RenderFixtures.scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        try pdf.body.write(to: dir.appendingPathComponent("in.pdf"))
        let attached = try await ToolProcess.run(RenderFixtures.tools.qpdf, ["--show-attachment=" + FacturXMetadata.fileName, "in.pdf"], workDir: dir, timeout: 60)
        XCTAssertEqual(attached.stdout, String(decoding: facturx.body, as: UTF8.self), "the PDF carries the same XML")
        let number = try await value("SELECT number AS v FROM invoice_documents WHERE id = '\(doc)'", as: String.self)
        let text = try await RenderFixtures.extract(pdf.body)
        for part in ["RECHNUNG", number, "Beispielstraße 7", "149,97", "178,46", "04011000-12345-03", "000/000/00000", "Liefer-/Leistungsdatum: 20.11.26"] { XCTAssertTrue(text.contains(part), "\(part) missing in\n\(text)") }
        let words = try await PositionalFixture.words(pdf.body)
        XCTAssertEqual(try XCTUnwrap(words.first { $0.text == "RECHNUNG" }).x0, 68.0, accuracy: 60, "place from the layout file")
        let preview = try await raw(app1, .GET, path + "/previews/\(previewID)", token: token)
        let previewText = try await RenderFixtures.extract(preview.body)
        XCTAssertTrue(previewText.contains("Kulturverein Beispielhausen") && previewText.contains("Vorschau"), previewText)
        XCTAssertTrue(previewText.contains("Leistungsdatum: "), "the sample shows where the date of supply is printed\n\(previewText)")

        try RenderFixtures.keep(pdf.body, as: "e2e-imported-layout"); try RenderFixtures.keep(preview.body, as: "e2e-imported-layout-preview")
        if let out = ProcessInfo.processInfo.environment["LH_EINVOICE_OUT"] {
            try FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)
            try facturx.body.write(to: URL(fileURLWithPath: out).appendingPathComponent("e2e-layout.en16931.xml"))
            try xr.body.write(to: URL(fileURLWithPath: out).appendingPathComponent("e2e-layout.xrechnung.xml"))
        }
    }
}
