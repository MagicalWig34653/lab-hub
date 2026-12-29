import SQLKit
import XCTVapor
@testable import HubCore
@testable import HubKit
@testable import HubModuleDMS
@testable import HubModuleInvoice

/// Card 2197CF55: one installation, two companies, two persons. The operator creates the second company, invites its owner
/// and leaves; afterwards neither side sees anything of the other. Synthetic data only.
final class TwoCompaniesTests: InvoicePaymentTestBase, @unchecked Sendable {
    /// In every text that belongs to company A; no answer to a person of company B may contain it.
    static let marker = "Zirbelwerk"
    static let pdf = Data("%PDF-1.4\n1 0 obj\n<< /Type /Catalog >>\nendobj\ntrailer\n<< /Root 1 0 R >>\n%%EOF\n".utf8)

    override var testModules: [any HubModule] { [DMSModule(objectStore: ObjectStoreConfig(kind: .db), maxUploadBytes: 1_000_000), InvoiceModule()] }
    override class func makeEnv() -> [String: String] {
        var env = super.makeEnv()
        env["SECRET_KEY"] = webhookSecretKey
        return env
    }

    // MARK: Helpers

    func api(_ tenant: String) -> String { "api/v1/tenants/\(tenant)" }

    func enableAll(_ tenant: String, by s: TestSession) async throws {
        for module in ["dms", "invoice"] {
            let r = try await call(app1, .PUT, api(tenant) + "/modules/\(module)", json: ["enabled": true], token: s.token)
            XCTAssertEqual(r.status, .ok, "\(r.json)")
        }
    }

    func text(_ method: HTTPMethod, _ path: String, json: Any? = nil, token: String) async throws -> (status: HTTPStatus, body: String) {
        var headers = HTTPHeaders()
        headers.bearerAuthorization = BearerAuthorization(token: token)
        var body: ByteBuffer?
        if let json { body = ByteBuffer(data: try JSONSerialization.data(withJSONObject: json, options: [.sortedKeys])); headers.contentType = .json }
        let box = UnsafeSendableBox<(HTTPStatus, String)?>(nil)
        try await app1.test(method, path, headers: headers, body: body) { res async throws in box.value = (res.status, String(decoding: Data(buffer: res.body), as: UTF8.self)) }
        return box.value!
    }

    func upload(_ tenant: String, title: String, content: String, by s: TestSession) async throws -> String {
        var headers = HTTPHeaders()
        headers.bearerAuthorization = BearerAuthorization(token: s.token)
        headers.replaceOrAdd(name: .contentType, value: "application/octet-stream")
        headers.replaceOrAdd(name: "Idempotency-Key", value: "same-key-in-both")
        let box = UnsafeSendableBox<[String: Any]>([:])
        try await app1.test(.POST, api(tenant) + "/dms/uploads?title=\(title)&filename=scan.pdf", headers: headers, body: ByteBuffer(data: Self.pdf)) { res async throws in
            XCTAssertEqual(res.status, .created, res.body.string)
            box.value = (try? JSONSerialization.jsonObject(with: Data(buffer: res.body))) as? [String: Any] ?? [:]
        }
        let id = try XCTUnwrap(box.value["id"] as? String)
        _ = try await DMSTexts.add(document: UUID(uuidString: id)!, tenant: UUID(uuidString: tenant)!, engine: "test", lang: "de", text: content, on: app1.db(.psql))
        return id
    }

    func apiToken(_ s: TestSession, tenant: String, scopes: [String]) async throws -> Resp {
        try await call(app1, .POST, "api/v1/auth/api-tokens", json: ["name": "KI", "scopes": scopes, "tenant_id": tenant], token: s.token)
    }

    func tool(_ token: String, _ name: String, _ arguments: [String: Any] = [:]) async throws -> (error: Bool, value: [String: Any]) {
        let r = try await call(app1, .POST, "mcp", json: ["jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": ["name": name, "arguments": arguments]], token: token)
        let result = r.json["result"] as? [String: Any] ?? [:]
        return (result["isError"] as? Bool ?? true, result["structuredContent"] as? [String: Any] ?? [:])
    }
    func code(_ r: (error: Bool, value: [String: Any])) -> String? { (r.value["error"] as? [String: Any])?["code"] as? String }

    /// Every row that carries company A's id, per table: a write from company B must not change any of it.
    func fingerprint(_ tenant: String) async throws -> [String: String] {
        let tables = try await db.raw("""
            SELECT c.table_name AS v FROM information_schema.columns c JOIN information_schema.tables t USING (table_schema, table_name)
            WHERE c.table_schema = current_schema() AND c.column_name = 'tenant_id' AND t.table_type = 'BASE TABLE' ORDER BY 1
            """).all().map { try $0.decode(column: "v", as: String.self) }
        XCTAssertGreaterThan(tables.count, 20)
        var out: [String: String] = [:]
        // mcp_audit logs calls, jobs move on their own: neither is company data a foreign write could reach.
        for table in tables where !["mcp_audit", "jobs"].contains(table) {
            out[table] = try await scalar("SELECT count(*)::text || ':' || coalesce(md5(string_agg(t::text, '|' ORDER BY t::text)), '-') AS v FROM \(table) t WHERE tenant_id = '\(tenant)'", as: String.self)
        }
        return out
    }

    struct Companies { let a: Setup; let b: Setup; let carol: TestSession }

    /// Alice (operator) owns A. She creates B, invites Carol as owner and leaves B.
    func twoCompanies() async throws -> Companies {
        let a = try await setup()
        let alice = a.w.alice
        try await enableAll(a.w.tenantA, by: alice)
        let created = try await call(app1, .POST, "api/v1/tenants", json: ["name": "  Birkenhof GmbH "], token: alice.token)
        XCTAssertEqual(created.status, .created, "\(created.json)")
        XCTAssertEqual(created.json["name"] as? String, "Birkenhof GmbH")
        let b = try XCTUnwrap(created.json["id"] as? String).lowercased()
        // Nobody else is there yet: the operator cannot leave the company without an owner.
        let early = try await call(app1, .DELETE, api(b) + "/members/\(alice.userID)", token: alice.token)
        XCTAssertEqual(early.status, .conflict); XCTAssertEqual(early.problemCode, "last_owner")
        let carol = try await addUser("owner", handle: "carol", tenant: b, by: alice)
        let left = try await call(app2, .DELETE, api(b) + "/members/\(alice.userID)", token: alice.token)
        XCTAssertEqual(left.status, .noContent, "\(left.json)")
        try await enableAll(b, by: carol)
        return Companies(a: a, b: Setup(w: World(alice: carol, tenantA: b), contact: "", types: [:]), carol: carol)
    }

    // MARK: Creating, inviting, leaving

    func testOperatorCreatesInvitesLeavesAndIsAStrangerAfterwards() async throws {
        let c = try await twoCompanies()
        let alice = c.a.w.alice, a = c.a.w.tenantA.lowercased(), b = c.b.w.tenantA
        func own(_ s: TestSession) async throws -> [String] {
            items(try await call(app2, .GET, "api/v1/tenants", token: s.token)).compactMap { ($0["id"] as? String)?.lowercased() }
        }
        try await aEq(try await own(alice), [a])
        try await aEq(try await own(c.carol), [b])

        // Operator or not: every route of the other company answers like one that does not exist, in both directions.
        let routes = app1.tenantRoutes.map { ($0.method, $0.path) } + app1.moduleRoutes.map { ($0.method, $0.path) }
        XCTAssertGreaterThan(routes.count, 100)
        for (method, template) in routes {
            for (person, tenant) in [(alice, b), (c.carol, a)] {
                let path = Self.fill(template, tenant: tenant, id: UUID().uuidString)
                let r = try await call(app1, HTTPMethod(rawValue: method), path, json: method == "GET" ? nil : [String: Any](), token: person.token)
                XCTAssertEqual(r.status, .notFound, "\(person.handle) \(method) \(template)")
                XCTAssertEqual(r.problemCode, "not_found", "\(person.handle) \(method) \(template)")
            }
        }

        // The operator pages list only companies the operator belongs to, and set limits only there.
        let overview = try await call(app1, .GET, "api/v1/operator/dms/settings", token: alice.token)
        XCTAssertEqual((overview.json["tenants"] as? [[String: Any]] ?? []).compactMap { $0["id"] as? String }, [a])
        let quota = try await call(app1, .PUT, "api/v1/operator/dms/settings/tenants/\(b)", json: ["quota_bytes": 5000], token: alice.token)
        XCTAssertEqual(quota.status, .notFound, "\(quota.json)")
        try await aEq(try await count("dms_tenant_settings", where: "tenant_id = '\(b)' AND quota_bytes IS NOT NULL"), 0)

        // Carol owns her company, but is no operator.
        let denied = try await call(app1, .POST, "api/v1/tenants", json: ["name": "Dritte"], token: c.carol.token)
        XCTAssertEqual(denied.status, .forbidden)
        // Names consisting of spaces or with control characters are no names.
        for name in ["   ", "A\u{0007}B", String(repeating: "x", count: 81)] {
            let r = try await call(app1, .POST, "api/v1/tenants", json: ["name": name], token: alice.token)
            XCTAssertEqual(r.status, .unprocessableEntity, name)
        }
    }

    /// Tokens the operator made while still a member end with the membership.
    func testLeavingEndsTokensOfThatCompany() async throws {
        let w = try await world()
        let created = try await call(app1, .POST, "api/v1/tenants", json: ["name": "Birkenhof GmbH"], token: w.alice.token)
        let b = try XCTUnwrap(created.json["id"] as? String)
        try await enableAll(b, by: w.alice)
        let tokenReply = try await apiToken(w.alice, tenant: b, scopes: ["dms.read"])
        let token = try XCTUnwrap(tokenReply.json["token"] as? String)
        let device = try await device(w.alice, tenant: b)
        try await aEq(try await tool(token, "dms_search").error, false)
        try await aEq(try await call(app1, .GET, api(b) + "/invoice/documents", token: device).status, .ok)
        _ = try await addUser("owner", handle: "carol", tenant: b, by: w.alice)
        try await aEq(try await call(app1, .DELETE, api(b) + "/members/\(w.alice.userID)", token: w.alice.token).status, .noContent)
        let r = try await call(app2, .POST, "mcp", json: ["jsonrpc": "2.0", "id": 1, "method": "tools/list"], token: token)
        XCTAssertEqual(r.status, .unauthorized)
        let d = try await call(app2, .GET, api(b) + "/invoice/documents", token: device)
        XCTAssertTrue([.unauthorized, .notFound].contains(d.status), "\(d.status)")
    }

    // MARK: Nothing of A reaches B

    static func fill(_ template: String, tenant: String, id: String) -> String {
        String(template.dropFirst()).replacingOccurrences(of: "{tenant}", with: tenant)
            .replacingOccurrences(of: "\\{[a-z_]+\\}", with: id, options: .regularExpression)
    }

    func testCustomersDocumentsFilesSearchNumbersPaymentsMCPAndWebhooksStayApart() async throws {
        let c = try await twoCompanies()
        let alice = c.a.w.alice, a = c.a.w.tenantA, b = c.b.w.tenantA, m = Self.marker

        // Company A: customer, file, invoice, payment, article, webhook.
        let contact = try await call(app1, .POST, api(a) + "/contacts", json: ["kind": "organization", "display_name": "\(m) Kunde"], token: alice.token)
        XCTAssertEqual(contact.status, .created, "\(contact.json)")
        let contactID = try XCTUnwrap(contact.json["id"] as? String)
        let fileID = try await upload(a, title: "\(m)-Vertrag", content: "Lieferung Fichtenholz \(m)", by: alice)
        let invoiceID = try await invoice(c.a, "119", extra: ["contact_id": contactID, "note": m])
        let paymentID = try await payment(c.a, "119", extra: ["note": m])
        let allocated = try await allocate(c.a, paymentID, invoiceID, "119")
        XCTAssertEqual(allocated.status, .created, "\(allocated.json)")
        let item = try await call(app1, .POST, api(a) + "/invoice/items", json: ["name": "\(m) Brett", "unit_price": "10", "tax_rate": "19"], token: alice.token)
        XCTAssertEqual(item.status, .created, "\(item.json)")
        let hook = try await call(app1, .POST, api(a) + "/webhooks", json: ["url": "https://hooks.example.org/a", "event_types": ["invoice.document.finalized"]], token: alice.token)
        XCTAssertEqual(hook.status, .created, "\(hook.json)")

        // Company B works with the same names, the same file, the same idempotency key and its own numbers.
        let own = try await call(app1, .POST, api(b) + "/contacts", json: ["kind": "organization", "display_name": "Birken Kunde"], token: c.carol.token)
        XCTAssertEqual(own.status, .created, "\(own.json)")
        let ownFile = try await upload(b, title: "Birken-Vertrag", content: "Lieferung Fichtenholz Birke", by: c.carol)
        XCTAssertNotEqual(ownFile.lowercased(), fileID.lowercased())
        let series = try await call(app1, .POST, api(b) + "/invoice/series", json: ["code": "re", "name": "Rechnung", "number_format": "RE-{N:4}"], token: c.carol.token)
        let type = try await call(app1, .POST, api(b) + "/invoice/document-types",
                                  json: ["code": "invoice", "name": "Rechnung", "kind": "invoice", "default_series_id": series.json["id"] as? String ?? ""], token: c.carol.token)
        XCTAssertEqual(type.status, .created, "\(type.json)")
        try await aEq(try await call(app1, .PUT, api(b) + "/invoice/settings", json: ["sender_name": "Birkenhof GmbH", "city": "Musterstadt", "currency": "EUR"], token: c.carol.token).status, .ok)
        let bSetup = Setup(w: World(alice: c.carol, tenantA: b), contact: own.json["id"] as? String ?? "", types: ["invoice": type.json["id"] as? String ?? ""])
        let ownInvoice = try await invoice(bSetup, "50")
        for (setup, id) in [(c.a, invoiceID), (bSetup, ownInvoice)] {
            let r = try await call(app2, .GET, setup.docs + "/\(id)", token: setup.token)
            XCTAssertEqual(r.json["number"] as? String, "RE-0001", "each company counts on its own")
        }

        // Webhooks: only A's invoice reached A's endpoint; B's invoice did not.
        try await aEq(try await count("event_deliveries"), 0, "the endpoint of A was created after A's invoice; B's invoice must not reach it")
        let deliveries = try await call(app1, .GET, api(b) + "/webhooks/\(hook.json["id"] as? String ?? "")/deliveries", token: c.carol.token)
        XCTAssertEqual(deliveries.status, .notFound)

        // Search and MCP of B: only B's file, although both contain the same words.
        let search = try await call(app1, .GET, api(b) + "/dms/search?q=Fichtenholz", token: c.carol.token)
        XCTAssertEqual(items(search).count, 1, "\(search.json)")
        let mcpReply = try await apiToken(c.carol, tenant: b, scopes: ["dms.read", "dms.suggest"])
        let mcp = try XCTUnwrap(mcpReply.json["token"] as? String)
        let found = try await tool(mcp, "dms_search", ["query": "Fichtenholz"])
        XCTAssertEqual((found.value["items"] as? [[String: Any]])?.compactMap { ($0["id"] as? String)?.lowercased() }, [ownFile.lowercased()])
        for name in ["dms_get_document", "dms_get_document_text"] {
            try await aEq(code(try await tool(mcp, name, ["document_id": fileID])), "not_found", name)
        }
        let foreignToken = try await apiToken(c.carol, tenant: a, scopes: ["dms.read"])
        XCTAssertEqual(foreignToken.status, .notFound)

        // Sweep: every route under B's own company, once with each id of A. Reads show nothing of A, writes change nothing of A.
        let ids = [contactID, fileID, invoiceID, paymentID, try XCTUnwrap(item.json["id"] as? String), try XCTUnwrap(hook.json["id"] as? String), c.a.types["invoice"]!, alice.userID]
        let before = try await fingerprint(a)
        let contactRoutes = app1.routes.all.map { ($0.method.rawValue, "/" + $0.path.map { p in "\(p)".hasPrefix(":") ? "{\("\(p)".dropFirst())}" : "\(p)" }.joined(separator: "/")) }
            .filter { $0.1.hasPrefix("/api/v1/tenants/{tenant}/") }
        XCTAssertGreaterThan(contactRoutes.count, app1.tenantRoutes.count + app1.moduleRoutes.count, "contacts, links and token routes are included")
        // Reads first: the writes below also hit B's own settings.
        for (method, template) in contactRoutes.sorted(by: { ($0.0 == "GET" ? 0 : 1, $0.1) < ($1.0 == "GET" ? 0 : 1, $1.1) }) {
            // Leaving or switching off B's modules would hide everything behind it.
            if template.hasSuffix("/modules/{module}") && method == "PUT" { continue }
            let targets = template.replacingOccurrences(of: "{tenant}", with: "").contains("{") ? ids : [ids[0]]
            for id in targets {
                let bodies: [Any?] = method == "GET" || method == "DELETE" ? [nil] : [[String: Any](), ["contact_id": contactID, "document_id": id, "document_ids": [id], "confirmed": true]]
                for body in bodies {
                    let r = try await text(HTTPMethod(rawValue: method), Self.fill(template, tenant: b, id: id), json: body, token: c.carol.token)
                    XCTAssertFalse(r.body.contains(m), "\(method) \(template) shows data of the other company: \(r.body.prefix(300))")
                    if template.hasSuffix("}") { XCTAssertFalse((200..<300).contains(Int(r.status.code)), "\(method) \(template) \(id): \(r.status)") }
                }
            }
        }
        let after = try await fingerprint(a)
        for (table, value) in before { XCTAssertEqual(after[table], value, "\(table) of the other company was changed") }
        // Company A still reads its own data.
        let still = try await text(.GET, api(a) + "/contacts/\(contactID)", token: alice.token)
        XCTAssertEqual(still.status, .ok); XCTAssertTrue(still.body.contains(m))
    }

    // MARK: MCP counterpart for the operator

    func testOperatorCreatesAndLeavesACompanyOverMCP() async throws {
        let w = try await world()
        let bob = try await addUser("owner", handle: "bobby", tenant: w.tenantA, by: w.alice)
        let refused = try await apiToken(bob, tenant: w.tenantA, scopes: ["company.manage"])
        XCTAssertEqual(refused.status, .unprocessableEntity, "only the operator may hand this out")

        let tokenReply = try await apiToken(w.alice, tenant: w.tenantA, scopes: ["company.manage"])
        let token = try XCTUnwrap(tokenReply.json["token"] as? String)
        for bad in [["name": ""], ["name": "  "], [:], ["name": "X", "tenant_id": w.tenantA]] as [[String: Any]] {
            try await aEq(code(try await tool(token, "company_create", bad)), "invalid_arguments", "\(bad)")
        }
        try await aEq(try await count("tenants"), 1)
        let created = try await tool(token, "company_create", ["name": "Birkenhof GmbH"])
        XCTAssertFalse(created.error, "\(created.value)")
        let invitation = try XCTUnwrap(created.value["owner_invitation"] as? [String: Any])
        let secret = try XCTUnwrap(invitation["token"] as? String)
        XCTAssertEqual(invitation["link"] as? String, "http://localhost:18080/invite/\(secret)")
        let r = try await register(app2, VirtualAuthenticator(), invite: secret, handle: "carol")
        XCTAssertEqual(r.status, .created, "\(r.json)")
        let b = try XCTUnwrap(created.value["id"] as? String)
        let memberships = (r.json["memberships"] as? [[String: Any]]) ?? []
        XCTAssertEqual(memberships.compactMap { $0["role"] as? String }, ["owner"])
        XCTAssertEqual(memberships.compactMap { ($0["tenant_id"] as? String)?.lowercased() }, [b.lowercased()])

        // Leaving works on the company of the token only.
        let inBReply = try await apiToken(w.alice, tenant: b, scopes: ["company.manage"])
        let inB = try XCTUnwrap(inBReply.json["token"] as? String)
        let me = try await call(app1, .GET, "api/v1/tenants", token: w.alice.token)
        let nameOfA = try XCTUnwrap(items(me).first { ($0["id"] as? String)?.lowercased() == w.tenantA.lowercased() }?["name"] as? String)
        // Without the confirmed name of exactly this company nothing happens.
        for bad in [[:], ["company_name": nameOfA], ["company_name": "Birkenhof GmbH", "tenant_id": w.tenantA]] as [[String: Any]] {
            try await aEq(code(try await tool(inB, "company_leave", bad)), "invalid_arguments", "\(bad)")
        }
        let listed = try await call(app1, .POST, "mcp", json: ["jsonrpc": "2.0", "id": 1, "method": "tools/list"], token: inB)
        let hints = ((listed.json["result"] as? [String: Any])?["tools"] as? [[String: Any]] ?? []).reduce(into: [String: Bool]()) {
            $0[$1["name"] as? String ?? ""] = ($1["annotations"] as? [String: Any])?["destructiveHint"] as? Bool
        }
        XCTAssertEqual(hints, ["company_create": false, "company_leave": true])
        let left = try await tool(inB, "company_leave", ["company_name": "Birkenhof GmbH"])
        XCTAssertFalse(left.error, "\(left.value)")
        try await aEq(try await count("memberships", where: "user_id = '\(w.alice.userID)' AND tenant_id = '\(b)'"), 0)
        try await aEq(try await count("memberships", where: "user_id = '\(w.alice.userID)' AND tenant_id = '\(w.tenantA)'"), 1)

        // The last owner stays; without the operator role both tools are closed.
        try await db.raw("DELETE FROM memberships WHERE user_id = \(bind: UUID(uuidString: bob.userID)!)").run()
        try await aEq(code(try await tool(token, "company_leave", ["company_name": nameOfA])), "last_owner")
        try await db.raw("UPDATE users SET is_operator = false WHERE id = \(bind: UUID(uuidString: w.alice.userID)!)").run()
        try await aEq(code(try await tool(token, "company_create", ["name": "Dritte"])), "forbidden")
        try await aEq(try await count("tenants"), 2)
    }
}
