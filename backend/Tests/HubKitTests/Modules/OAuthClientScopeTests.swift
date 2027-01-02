import XCTVapor
import Fluent
import SQLKit
@testable import HubCore
@testable import HubKit
@testable import HubModuleDMS
@testable import HubModuleInvoice

// Card 825D5F5B: a client is offered only what the chosen company can grant, changing access is never preselected, and single
// rights can be withdrawn afterwards. All data is synthetic.
final class OAuthClientScopeTests: OAuthTestBase {
    override var testModules: [any HubModule] { super.testModules + [InvoiceModule()] }

    struct Offer { let name: String; let selected: Bool; let instance: Bool; let tenants: [String] }

    func offers(_ s: TestSession, scope: String? = nil) async throws -> (path: String, offers: [Offer]) {
        let start = try await call(app1, .GET, authorizeQuery(try await register(), pkce(), scope: scope))
        let path = "api/v1/auth/oauth/requests/" + (params(start.headers.first(name: .location))["request"] ?? "")
        return (path, try await offers(at: path, s))
    }

    func offers(at path: String, _ s: TestSession) async throws -> [Offer] {
        let r = try await call(app1, .GET, path, token: s.token)
        XCTAssertEqual(r.status, .ok, "\(r.json)")
        return (r.json["scopes"] as? [[String: Any]] ?? []).map {
            Offer(name: $0["name"] as? String ?? "", selected: $0["selected"] as? Bool ?? true, instance: $0["instance"] as? Bool ?? false,
                  tenants: ($0["tenants"] as? [String] ?? []).map { $0.lowercased() })
        }
    }

    /// Company B of the same person, with the invoice module only.
    func invoiceCompany(_ s: TestSession) async throws -> String {
        let r = try await call(app1, .POST, "api/v1/tenants", json: ["name": "Birkenhof GmbH"], token: s.token)
        XCTAssertEqual(r.status, .created, "\(r.json)")
        let id = try XCTUnwrap(r.json["id"] as? String).lowercased()
        try await setInvoice(id, true, by: s)
        return id
    }

    func setInvoice(_ tenant: String, _ enabled: Bool, by s: TestSession) async throws {
        eq(try await call(app1, .PUT, "api/v1/tenants/\(tenant)/modules/invoice", json: ["enabled": enabled], token: s.token).status, .ok)
    }

    func grantID(_ s: TestSession) async throws -> String {
        let r = try await call(app1, .GET, "api/v1/auth/oauth/grants", token: s.token)
        return try XCTUnwrap((r.json["items"] as? [[String: Any]])?.first?["id"] as? String)
    }

    func grantScopes(_ s: TestSession) async throws -> [[String]] {
        let r = try await call(app1, .GET, "api/v1/auth/oauth/grants", token: s.token)
        return (r.json["items"] as? [[String: Any]] ?? []).compactMap { $0["scopes"] as? [String] }
    }

    func withdraw(_ grant: String, _ scopes: Any, by s: TestSession) async throws -> Resp {
        try await call(app1, .PATCH, "api/v1/auth/oauth/grants/\(grant)", json: ["withdraw_scopes": scopes], token: s.token)
    }

    func refresh(_ c: Connected, _ token: String) async throws -> Resp {
        try await form("oauth/token", ["grant_type": "refresh_token", "client_id": c.client, "refresh_token": token])
    }

    // MARK: 1. Only what fits the company

    func testEachScopeNamesTheCompaniesThatCanGrantIt() async throws {
        let w = try await world()
        let a = w.tenantA.lowercased(), b = try await invoiceCompany(w.alice)
        let all = try await offers(w.alice).offers
        eq(Set(all.filter { $0.tenants.contains(a) && !$0.name.hasPrefix("tenant.") }.map(\.name)), ["account.invitation.answer", "contact.contact.read", "contact.contact.update", "dms.folders.write", "dms.read", "dms.suggest", "dms.write"])
        eq(all.filter { $0.name.hasPrefix("invoice.") }.map(\.tenants), all.filter { $0.name.hasPrefix("invoice.") }.map { _ in [b] })
        XCTAssertTrue(all.contains { $0.name == "invoice.customers.read" })
        eq(all.filter(\.instance).flatMap(\.tenants), [])

        // Nobody can grant it: it stays in the answer without a company, so that the page can explain the empty state.
        try await setInvoice(b, false, by: w.alice)
        let none = try await offers(w.alice, scope: "invoice.items.read").offers
        eq(none.map(\.name), ["invoice.items.read"])
        eq(none.map(\.tenants), [[]])
    }

    func testTheWebhookScopesFollowTheRolePerCompany() async throws {
        let w = try await world()
        let b = try await invoiceCompany(w.alice)
        let member = try await addUser("member", handle: "visitor", tenant: w.tenantA, by: w.alice)
        try await sql(app1.db(.psql)).raw("INSERT INTO memberships (tenant_id, user_id, role) VALUES (\(bind: b)::uuid, \(bind: "\(member.userID)")::uuid, 'owner')").run()
        let offered = try await offers(member, scope: "tenant.webhook.read").offers
        eq(offered.map(\.tenants), [[b]])
    }

    func testADisabledModuleIsRefusedWithModuleAndRight() async throws {
        let w = try await world()
        let request = try await offers(w.alice, scope: "dms.read invoice.items.read")
        let r = try await call(app1, .POST, request.path + "/decision",
                               json: ["approve": true, "tenant_id": w.tenantA, "scopes": ["dms.read", "invoice.items.read"]], token: w.alice.token)
        eq(r.status, .notFound)
        eq(r.json["code"] as? String, "module_disabled")
        eq((r.json["errors"] as? [[String: String]]) ?? [], [["field": "invoice.items.read", "code": "invoice"]])
        // The request survives the refusal: the person can still connect with what is left.
        let ok = try await call(app1, .POST, request.path + "/decision",
                                json: ["approve": true, "tenant_id": w.tenantA, "scopes": ["dms.read"]], token: w.alice.token)
        eq(ok.status, .ok)
    }

    // MARK: 2. Preselection

    func testOnlyReadingAndProposingArePreselected() async throws {
        let w = try await world()
        let every = OAuth.mcpScopes(app1.hubModules).filter { !SystemScope.all.contains($0) }.joined(separator: " ")
        for scope in [nil, every] as [String?] {
            let selected = Set(try await offers(w.alice, scope: scope).offers.filter(\.selected).map(\.name))
            eq(selected, ["dms.read", "dms.suggest", "invoice.items.read", "invoice.customers.read", "invoice.layouts.read", "invoice.sender.read",
                          "invoice.documents.read", "invoice.payments.read"])
        }
    }

    // MARK: 3. Withdraw single rights

    func testWithdrawnRightEndsAtOnceAndStaysAwayAfterRefresh() async throws {
        let w = try await world()
        let c = try await connect(w, scope: "dms.read dms.suggest")
        let before = try await toolNames(c.access)
        XCTAssertTrue(before.contains("dms_search"))
        let id = try await grantID(w.alice)
        let r = try await withdraw(id, ["dms.read"], by: w.alice)
        eq(r.status, .ok)
        eq(r.json["scopes"] as? [String] ?? [], ["dms.suggest"])

        // The same token: reading fails, proposing stays.
        eq(try await toolNames(c.access), ["dms_suggest", "dms_suggest_many"])
        let read = try await rpc(c.access, "tools/call", ["name": "dms_search", "arguments": [String: Any]()])
        let error = ((read.json["result"] as? [String: Any])?["structuredContent"] as? [String: Any])?["error"] as? [String: Any]
        eq(error?["code"] as? String, "insufficient_scope")

        let renewed = try await refresh(c, c.refresh)
        eq(renewed.json["scope"] as? String, "dms.suggest")
        eq(try await toolNames(renewed.json["access_token"] as? String ?? ""), ["dms_suggest", "dms_suggest_many"])
        let wider = try await form("oauth/token", ["grant_type": "refresh_token", "client_id": c.client, "scope": "dms.read",
                                                   "refresh_token": renewed.json["refresh_token"] as? String ?? ""])
        eq(wider.json["error"] as? String, "invalid_scope")
        eq(try await grantScopes(w.alice), [["dms.suggest"]])
        eq(try await scalar("SELECT count(*)::bigint AS v FROM audit_log WHERE action = 'auth.oauth.narrowed'", as: Int.self), 1)
    }

    /// Connecting again gives the right to the new tokens only; one issued before the withdrawal does not wake up.
    func testConnectingAgainDoesNotReviveOldTokens() async throws {
        let w = try await world()
        let c = try await connect(w, scope: "dms.read dms.suggest")
        eq(try await withdraw(try await grantID(w.alice), ["dms.read"], by: w.alice).status, .ok)
        let p = pkce()
        let back = try await approve(w.alice, client: c.client, p, tenant: w.tenantA, scope: "dms.read dms.suggest")
        let fresh = try await tokens(client: c.client, code: back["code"] ?? "", p)
        let renewed = try await toolNames(fresh.json["access_token"] as? String ?? "")
        XCTAssertTrue(renewed.contains("dms_search"))
        eq(try await toolNames(c.access), ["dms_suggest", "dms_suggest_many"])
        eq(try await refresh(c, c.refresh).json["scope"] as? String, "dms.suggest")
    }

    /// A code that was handed out before the withdrawal and is redeemed after it.
    func testAPendingCodeLosesTheRightToo() async throws {
        let w = try await world()
        let client = try await register(), p = pkce()
        let back = try await approve(w.alice, client: client, p, tenant: w.tenantA, scope: "dms.read dms.suggest")
        eq(try await withdraw(try await grantID(w.alice), ["dms.read"], by: w.alice).status, .ok)
        let t = try await tokens(client: client, code: back["code"] ?? "", p)
        eq(t.json["scope"] as? String, "dms.suggest")
    }

    func testWithdrawingTheLastRightRevokesTheConnection() async throws {
        let w = try await world()
        let c = try await connect(w, scope: "dms.read")
        let id = try await grantID(w.alice)
        let r = try await withdraw(id, ["dms.read"], by: w.alice)
        eq(r.status, .ok)
        eq(r.json["scopes"] as? [String] ?? ["?"], [])
        eq(try await rpc(c.access, "ping").status, .unauthorized)
        eq(try await refresh(c, c.refresh).json["error"] as? String, "invalid_grant")
        eq(try await grantScopes(w.alice), [])
        eq(try await withdraw(id, ["dms.read"], by: w.alice).status, .notFound)
    }

    func testWithdrawingNeverAddsAndIsLimitedToTheOwner() async throws {
        let w = try await world()
        let c = try await connect(w, scope: "dms.suggest")
        let id = try await grantID(w.alice)
        // A right the client does not have (any more) is no error: the wish is already fulfilled. Nothing is ever added.
        eq(try await withdraw(id, ["dms.read"], by: w.alice).json["scopes"] as? [String] ?? [], ["dms.suggest"])
        for bad: Any in [[String](), "dms.suggest", [1]] as [Any] { eq(try await withdraw(id, bad, by: w.alice).status, .unprocessableEntity) }
        eq(try await call(app1, .PATCH, "api/v1/auth/oauth/grants/\(id)", json: ["scopes": ["dms.read"]], token: w.alice.token).status, .unprocessableEntity)

        let bob = try await addUser("owner", handle: "bobby", tenant: w.tenantA, by: w.alice)
        eq(try await withdraw(id, ["dms.suggest"], by: bob).status, .notFound)
        eq(try await call(app1, .PATCH, "api/v1/auth/oauth/grants/\(id)", json: ["withdraw_scopes": ["dms.suggest"]]).status, .unauthorized)
        eq(try await call(app1, .PATCH, "api/v1/auth/oauth/grants/\(id)", json: ["withdraw_scopes": ["dms.suggest"]], token: c.access).status, .unauthorized)
        eq(try await toolNames(c.access), ["dms_suggest", "dms_suggest_many"])
    }
}
