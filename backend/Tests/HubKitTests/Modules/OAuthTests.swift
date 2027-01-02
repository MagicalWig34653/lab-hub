import XCTVapor
import Fluent
import SQLKit
import Crypto
@testable import HubCore
@testable import HubKit
@testable import HubModuleDMS

// OAuth 2.1 für den MCP-Endpunkt (Karte 7D0C2DE4, Abnahme f-d23b8dbb Befund 1). Alles synthetisch (example.org).
// AK-OA-1 Metadaten und 401 mit resource_metadata   AK-OA-2 Ablauf Registrierung, Code mit PKCE, Token, Refresh-Rotation, `/mcp` mit Zugriffstoken
// AK-OA-3 Ablehnungen (Redirect, PKCE, Verifier, Wiederverwendung)   AK-OA-4 Scopes, Mandant, Widerruf, Zugriffstoken nur für `/mcp`
// AK-OA-5 Aufräumen (Karte 6B2C6C64): Clients ohne Freigabe nach 30 Tagen, abgelaufene Anfragen, Codes und Token
/// The OAuth steps of a client, shared by the test classes of the flow.
class OAuthTestBase: DMSTestBase {
    let redirect = "https://client.example.org/callback"
    var origin: String { "http://localhost:18080" }

    func eq<T: Equatable>(_ a: T, _ b: T, _ message: String = "", line: UInt = #line) { XCTAssertEqual(a, b, message, line: line) }

    struct Pkce { let verifier: String; let challenge: String }
    func pkce() -> Pkce {
        let verifier = AuthSecrets.token()
        return Pkce(verifier: verifier, challenge: Data(SHA256.hash(data: Data(verifier.utf8))).base64URL)
    }

    func form(_ path: String, _ fields: [String: String]) async throws -> Resp {
        var components = URLComponents()
        components.queryItems = fields.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        let body = components.percentEncodedQuery ?? ""
        let box = RespBox()
        var headers = HTTPHeaders(); headers.contentType = .urlEncodedForm
        try await app1.test(.POST, path, headers: headers, body: ByteBuffer(string: body)) { res async throws in
            let obj = (try? JSONSerialization.jsonObject(with: Data(buffer: res.body))) as? [String: Any] ?? [:]
            box.value = Resp(status: res.status, json: obj, headers: res.headers)
        }
        return box.value!
    }

    func register(_ uris: [String]? = nil) async throws -> String {
        let r = try await call(app1, .POST, "oauth/register", json: ["client_name": "Test Client", "redirect_uris": uris ?? [redirect], "token_endpoint_auth_method": "none"])
        XCTAssertEqual(r.status, .created, "\(r.json)")
        return r.json["client_id"] as? String ?? ""
    }

    func authorizeQuery(_ client: String, _ p: Pkce, scope: String? = nil, state: String = "st-1", extra: [String: String] = [:]) -> String {
        var fields = ["response_type": "code", "client_id": client, "redirect_uri": redirect, "code_challenge": p.challenge, "code_challenge_method": "S256",
                      "state": state, "resource": origin + "/mcp"]
        if let scope { fields["scope"] = scope }
        for (k, v) in extra { fields[k] = v }
        var components = URLComponents()
        components.queryItems = fields.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        return "oauth/authorize?" + (components.percentEncodedQuery ?? "")
    }

    func params(_ location: String?) -> [String: String] {
        var out = [String: String]()
        for item in URLComponents(string: location ?? "")?.queryItems ?? [] { out[item.name] = item.value }
        return out
    }

    /// Anfrage anlegen und als `s` bestätigen; Ergebnis: die Rückleitung an den Client.
    func approve(_ s: TestSession, client: String, _ p: Pkce, tenant: String, scope: String? = nil, chosen: [String]? = nil) async throws -> [String: String] {
        let a = try await call(app1, .GET, authorizeQuery(client, p, scope: scope))
        XCTAssertEqual(a.status, .found, "\(a.json)")
        let request = params(a.headers.first(name: .location))["request"] ?? ""
        let consent = try await call(app1, .GET, "api/v1/auth/oauth/requests/\(request)", token: s.token)
        XCTAssertEqual(consent.status, .ok, "\(consent.json)")
        // Like a person who clicks "allow" without changing a tick.
        let offered = (consent.json["scopes"] as? [[String: Any]] ?? []).filter { $0["selected"] as? Bool == true }.compactMap { $0["name"] as? String }
        let d = try await call(app1, .POST, "api/v1/auth/oauth/requests/\(request)/decision",
                               json: ["approve": true, "tenant_id": tenant, "scopes": chosen ?? offered], token: s.token)
        XCTAssertEqual(d.status, .ok, "\(d.json)")
        return params(d.json["redirect_to"] as? String)
    }

    func tokens(client: String, code: String, _ p: Pkce) async throws -> Resp {
        try await form("oauth/token", ["grant_type": "authorization_code", "client_id": client, "code": code, "redirect_uri": redirect, "code_verifier": p.verifier,
                                       "resource": origin + "/mcp"])
    }

    func rpc(_ token: String?, _ method: String, _ params: [String: Any] = [:]) async throws -> Resp {
        try await call(app1, .POST, "mcp", json: ["jsonrpc": "2.0", "id": 1, "method": method, "params": params], token: token)
    }

    func toolNames(_ token: String) async throws -> [String] {
        let r = try await rpc(token, "tools/list")
        XCTAssertEqual(r.status, .ok, "\(r.json)")
        let result = r.json["result"] as? [String: Any] ?? [:]
        return (result["tools"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }.sorted()
    }

    struct Connected { let client: String; let access: String; let refresh: String; let pkce: Pkce }
    func connect(_ w: World, scope: String? = nil, chosen: [String]? = nil) async throws -> Connected {
        let client = try await register(), p = pkce()
        let back = try await approve(w.alice, client: client, p, tenant: w.tenantA, scope: scope, chosen: chosen)
        XCTAssertEqual(back["state"], "st-1")
        XCTAssertEqual(back["iss"], origin)
        let t = try await tokens(client: client, code: back["code"] ?? "", p)
        XCTAssertEqual(t.status, .ok, "\(t.json)")
        return Connected(client: client, access: t.json["access_token"] as? String ?? "", refresh: t.json["refresh_token"] as? String ?? "", pkce: p)
    }
}

final class OAuthTests: OAuthTestBase {
    // MARK: AK-OA-1 Metadaten

    func testAKOA1_metadataAndChallenge() async throws {
        let pr = try await call(app1, .GET, ".well-known/oauth-protected-resource/mcp")
        XCTAssertEqual(pr.status, .ok)
        XCTAssertEqual(pr.json["resource"] as? String, origin + "/mcp")
        XCTAssertEqual(pr.json["authorization_servers"] as? [String], [origin])
        XCTAssertEqual(pr.json["scopes_supported"] as? [String], [
            "account.invitation.answer", "backup.read", "backup.run", "company.manage", "contact.contact.read", "contact.contact.update", "dms.folders.write", "dms.read", "dms.suggest", "dms.write", "tenant.member.invite", "tenant.member.read",
            "tenant.webhook.manage", "tenant.webhook.read", "user.manage", "user.read"
        ])
        let plain = try await call(app1, .GET, ".well-known/oauth-protected-resource")
        XCTAssertEqual(plain.json["resource"] as? String, origin + "/mcp")
        let asm = try await call(app1, .GET, ".well-known/oauth-authorization-server")
        XCTAssertEqual(asm.json["issuer"] as? String, origin)
        XCTAssertEqual(asm.json["code_challenge_methods_supported"] as? [String], ["S256"])
        XCTAssertEqual(asm.json["registration_endpoint"] as? String, origin + "/oauth/register")
        XCTAssertEqual(asm.json["token_endpoint_auth_methods_supported"] as? [String], ["none"])
        for token in [nil, "lho_" + String(repeating: "A", count: 43)] as [String?] {
            let r = try await rpc(token, "ping")
            XCTAssertEqual(r.status, .unauthorized)
            let challenge = r.headers.first(name: "WWW-Authenticate") ?? ""
            XCTAssertTrue(challenge.hasPrefix("Bearer"), challenge)
            XCTAssertTrue(challenge.contains("resource_metadata=\"\(origin)/.well-known/oauth-protected-resource/mcp\""), challenge)
        }
    }

    // Vorbild timetrack-backend `OAuthRoutes.swift`: Browser-Clients (MCP Inspector) holen Metadaten und Token aus dem Browser.
    func testAKOA1_corsAndPreflight() async throws {
        let paths = [".well-known/oauth-protected-resource", ".well-known/oauth-protected-resource/mcp", ".well-known/oauth-authorization-server",
                     "oauth/register", "oauth/token", "oauth/revoke"]
        for path in paths {
            let r = try await call(app1, .OPTIONS, path)
            eq(r.status, .noContent, path)
            eq(r.headers.first(name: .accessControlAllowOrigin), "*", path)
            eq(r.headers.first(name: .accessControlAllowMethods), "GET, POST, OPTIONS", path)
            eq(r.headers.first(name: .accessControlAllowHeaders), "Content-Type, Authorization, MCP-Protocol-Version", path)
            eq(r.headers.first(name: .accessControlMaxAge), "600", path)
        }
        for path in paths.prefix(3) {
            eq(try await call(app1, .GET, path).headers.first(name: .accessControlAllowOrigin), "*", path)
        }
        eq(try await call(app1, .POST, "oauth/register", json: ["redirect_uris": [redirect]]).headers.first(name: .accessControlAllowOrigin), "*")
        for path in ["oauth/token", "oauth/revoke"] {   // auch Fehlerantworten muss der Browser lesen können
            eq(try await form(path, ["grant_type": "nope"]).headers.first(name: .accessControlAllowOrigin), "*", path)
        }
        // Die Sitzungs-Routen der Einwilligung bleiben ohne CORS.
        let session = try await call(app1, .GET, "api/v1/auth/oauth/grants")
        XCTAssertNil(session.headers.first(name: .accessControlAllowOrigin))
    }

    // MARK: AK-OA-2 Ablauf

    func testAKOA2_fullFlowAndRefreshRotation() async throws {
        let w = try await world()
        let c = try await connect(w)
        eq(try await toolNames(c.access), ["dms_get_document", "dms_get_document_text", "dms_list_documents", "dms_list_folders", "dms_list_inbox", "dms_list_kinds", "dms_search", "dms_suggest", "dms_suggest_many"])
        let search = try await call(app1, .POST, "mcp", json: ["jsonrpc": "2.0", "id": 2, "method": "tools/call", "params": ["name": "dms_search", "arguments": [String: Any]()]], token: c.access)
        XCTAssertEqual((search.json["result"] as? [String: Any])?["isError"] as? Bool, false, "\(search.json)")
        // Refresh: neues Paar, das alte Refresh-Token ist verbraucht
        let r1 = try await form("oauth/token", ["grant_type": "refresh_token", "client_id": c.client, "refresh_token": c.refresh])
        XCTAssertEqual(r1.status, .ok, "\(r1.json)")
        let access2 = r1.json["access_token"] as? String ?? "", refresh2 = r1.json["refresh_token"] as? String ?? ""
        XCTAssertNotEqual(refresh2, c.refresh)
        XCTAssertTrue(access2.hasPrefix("lho_") && refresh2.hasPrefix("lhr_"))
        XCTAssertEqual(r1.json["token_type"] as? String, "Bearer")
        eq(try await toolNames(access2).count, 9)
        // Wiederverwendung des alten Refresh-Tokens: abgelehnt, die ganze Freigabe fällt (auch das neue Paar)
        let reuse = try await form("oauth/token", ["grant_type": "refresh_token", "client_id": c.client, "refresh_token": c.refresh])
        XCTAssertEqual(reuse.status, .badRequest)
        XCTAssertEqual(reuse.json["error"] as? String, "invalid_grant")
        eq(try await rpc(access2, "ping").status, .unauthorized)
        let again = try await form("oauth/token", ["grant_type": "refresh_token", "client_id": c.client, "refresh_token": refresh2])
        XCTAssertEqual(again.json["error"] as? String, "invalid_grant")
        // Nur Hash gespeichert
        let plain = try await scalar("SELECT count(*)::bigint AS v FROM oauth_tokens WHERE token_hash = '\(c.refresh)' OR token_hash = '\(c.access)'", as: Int.self)
        XCTAssertEqual(plain, 0)
        // Jeder Aufruf mit dem Zugriffstoken steht im Protokoll
        let audited = try await scalar("SELECT count(*)::bigint AS v FROM mcp_audit WHERE ok", as: Int.self)
        XCTAssertGreaterThanOrEqual(audited, 3)
    }

    // MARK: AK-OA-3 Ablehnungen

    /// Echter SDK-Lauf (Karte 7D0C2DE4): der Client schreibt scope=dms.read+dms.suggest (Formularkodierung); "+" muss ein Leerzeichen sein.
    func testAKOA3_plusInScopeIsASpace() async throws {
        let client = try await register(), p = pkce()
        let q = authorizeQuery(client, p, scope: "dms.read dms.suggest").replacingOccurrences(of: "dms.read%20dms.suggest", with: "dms.read+dms.suggest")
        XCTAssertTrue(q.contains("dms.read+dms.suggest"))
        let a = try await call(app1, .GET, q)
        XCTAssertEqual(a.status, .found, "\(a.json)")
        XCTAssertNotNil(params(a.headers.first(name: .location))["request"], "\(a.headers.first(name: .location) ?? "")")
    }

    func testAKOA3_registrationAndAuthorizeRejects() async throws {
        for uris in [["http://client.example.org/cb"], ["https://client.example.org/*"], ["https://client.example.org/cb#frag"], [], ["https://u:p@client.example.org/cb"]] {
            let r = try await call(app1, .POST, "oauth/register", json: ["redirect_uris": uris])
            XCTAssertEqual(r.status, .badRequest, "\(uris)")
            XCTAssertEqual(r.json["error"] as? String, "invalid_redirect_uri")
        }
        let loopback = try await call(app1, .POST, "oauth/register", json: ["redirect_uris": ["http://127.0.0.1:33333/cb"]])
        XCTAssertEqual(loopback.status, .created)
        let confidential = try await call(app1, .POST, "oauth/register", json: ["redirect_uris": [redirect], "token_endpoint_auth_method": "client_secret_basic"])
        XCTAssertEqual(confidential.json["error"] as? String, "invalid_client_metadata")
        let client = try await register(), p = pkce()
        // Unbekannter Client und fremde Rückleitung: JSON-Fehler, keine Weiterleitung
        let unknown = try await call(app1, .GET, authorizeQuery(UUID().uuidString, p))
        XCTAssertEqual(unknown.status, .badRequest); XCTAssertEqual(unknown.json["error"] as? String, "invalid_client")
        let foreign = try await call(app1, .GET, authorizeQuery(client, p, extra: ["redirect_uri": "https://evil.example.org/cb"]))
        XCTAssertEqual(foreign.status, .badRequest); XCTAssertEqual(foreign.json["error"] as? String, "invalid_request")
        XCTAssertNil(foreign.headers.first(name: .location))
        // Alle übrigen Fehler gehen als Weiterleitung an den Client zurück
        for (extra, code) in [(["code_challenge_method": "plain"], "invalid_request"), (["code_challenge": "short"], "invalid_request"), (["resource": "https://other.example.org/mcp"], "invalid_target"),
                              (["response_type": "token"], "unsupported_response_type"), (["scope": "dms.delete"], "invalid_scope")] {
            let r = try await call(app1, .GET, authorizeQuery(client, p, extra: extra))
            XCTAssertEqual(r.status, .found, "\(extra)")
            let back = params(r.headers.first(name: .location))
            XCTAssertEqual(back["error"], code, "\(extra)")
            XCTAssertEqual(back["state"], "st-1")
        }
    }

    func testAKOA3_codeIsSingleUseAndBoundToVerifierAndClient() async throws {
        let w = try await world()
        let client = try await register(), other = try await register(), p = pkce()
        let wrongVerifier = try await approve(w.alice, client: client, p, tenant: w.tenantA)
        let bad = try await form("oauth/token", ["grant_type": "authorization_code", "client_id": client, "code": wrongVerifier["code"] ?? "", "redirect_uri": redirect,
                                                 "code_verifier": pkce().verifier])
        XCTAssertEqual(bad.json["error"] as? String, "invalid_grant")
        let wrongClient = try await approve(w.alice, client: client, p, tenant: w.tenantA)
        eq(try await tokens(client: other, code: wrongClient["code"] ?? "", p).json["error"] as? String, "invalid_grant")
        let wrongRedirect = try await form("oauth/token", ["grant_type": "authorization_code", "client_id": client, "code": wrongClient["code"] ?? "", "redirect_uri": "https://evil.example.org/cb",
                                                           "code_verifier": p.verifier])
        XCTAssertEqual(wrongRedirect.json["error"] as? String, "invalid_grant")
        // Einmal einlösen gelingt, das zweite Einlösen scheitert und widerruft die Freigabe samt Token
        let back = try await approve(w.alice, client: client, p, tenant: w.tenantA)
        let first = try await tokens(client: client, code: back["code"] ?? "", p)
        XCTAssertEqual(first.status, .ok)
        let access = first.json["access_token"] as? String ?? ""
        eq(try await rpc(access, "ping").status, .ok)
        eq(try await tokens(client: client, code: back["code"] ?? "", p).json["error"] as? String, "invalid_grant")
        eq(try await rpc(access, "ping").status, .unauthorized)
        eq(try await form("oauth/token", ["grant_type": "password", "client_id": client]).json["error"] as? String, "unsupported_grant_type")
        eq(try await form("oauth/token", ["grant_type": "authorization_code", "client_id": UUID().uuidString]).json["error"] as? String, "invalid_client")
    }

    func testAKOA3_denyAndDoubleDecision() async throws {
        let w = try await world()
        let client = try await register(), p = pkce()
        let a = try await call(app1, .GET, authorizeQuery(client, p))
        let request = params(a.headers.first(name: .location))["request"] ?? ""
        let notMember = try await call(app1, .POST, "api/v1/auth/oauth/requests/\(request)/decision", json: ["approve": true, "tenant_id": UUID().uuidString, "scopes": ["dms.read"]], token: w.alice.token)
        XCTAssertEqual(notMember.status, .notFound)
        let unknownScope = try await call(app1, .POST, "api/v1/auth/oauth/requests/\(request)/decision", json: ["approve": true, "tenant_id": w.tenantA, "scopes": ["dms.delete"]], token: w.alice.token)
        XCTAssertEqual(unknownScope.status, .unprocessableEntity)
        let denied = try await call(app1, .POST, "api/v1/auth/oauth/requests/\(request)/decision", json: ["approve": false], token: w.alice.token)
        XCTAssertEqual(denied.status, .ok)
        XCTAssertEqual(params(denied.json["redirect_to"] as? String)["error"], "access_denied")
        let twice = try await call(app1, .POST, "api/v1/auth/oauth/requests/\(request)/decision", json: ["approve": false], token: w.alice.token)
        XCTAssertEqual(twice.status, .notFound)
        eq(try await call(app1, .GET, "api/v1/auth/oauth/requests/\(request)").status, .unauthorized)   // ohne Sitzung
    }

    // Card CFEFB4A7: the backup scopes are offered to the instance operator only and are never ticked for them.
    func testBackupScopesAreForTheOperatorAndTickedByHand() async throws {
        let w = try await world()
        let bob = try await addUser("owner", handle: "bobby", tenant: w.tenantA, by: w.alice)
        func consent(_ s: TestSession, scope: String?) async throws -> (request: String, scopes: [[String: Any]]) {
            let client = try await register()
            let a = try await call(app1, .GET, authorizeQuery(client, pkce(), scope: scope))
            let request = params(a.headers.first(name: .location))["request"] ?? ""
            let r = try await call(app1, .GET, "api/v1/auth/oauth/requests/\(request)", token: s.token)
            XCTAssertEqual(r.status, .ok, "\(r.json)")
            return (request, r.json["scopes"] as? [[String: Any]] ?? [])
        }
        for scope in [nil, "backup.read backup.run dms.read"] as [String?] {
            let offered = try await consent(w.alice, scope: scope).scopes
            let system = offered.filter { ($0["name"] as? String ?? "").hasPrefix("backup.") }
            eq(system.compactMap { $0["name"] as? String }, ["backup.read", "backup.run"])
            eq(system.compactMap { $0["selected"] as? Bool }, [false, false])
            eq(system.compactMap { $0["instance"] as? Bool }, [true, true])
            // Acceptance finding: the PWA words every access itself, so no tool titles or flags travel along.
            eq(offered.map { $0.keys.sorted() }, offered.map { _ in ["instance", "name", "selected", "tenants"] })
        }
        let other = try await consent(bob, scope: "backup.run dms.read")
        eq(other.scopes.compactMap { $0["name"] as? String }, ["dms.read"])
        let forced = try await call(app1, .POST, "api/v1/auth/oauth/requests/\(other.request)/decision",
                                    json: ["approve": true, "tenant_id": w.tenantA, "scopes": ["backup.run"]], token: bob.token)
        XCTAssertEqual(forced.status, .unprocessableEntity, "\(forced.json)")

        // Granted by the operator, the access token of the AI client carries the tools.
        let c = try await connect(w, scope: "backup.read backup.run", chosen: ["backup.read", "backup.run"])
        eq(try await toolNames(c.access), ["backup_run", "backup_status"])
    }

    // AK-K7-5: OAuth grants are explicitly selected and must match the role in the chosen tenant.
    func testWebhookScopesRequireExplicitConsentAndTenantPermission() async throws {
        let w = try await world()
        let scope = "tenant.webhook.read tenant.webhook.manage"
        let client = try await register(), p = pkce()
        let start = try await call(app1, .GET, authorizeQuery(client, p, scope: scope))
        let request = try XCTUnwrap(params(start.headers.first(name: .location))["request"])
        let path = "api/v1/auth/oauth/requests/\(request)"
        let consent = try await call(app1, .GET, path, token: w.alice.token)
        let offered = try XCTUnwrap(consent.json["scopes"] as? [[String: Any]])
        eq(offered.compactMap { $0["name"] as? String }.sorted(), ["tenant.webhook.manage", "tenant.webhook.read"])
        eq(offered.compactMap { $0["selected"] as? Bool }, [false, false])
        eq(offered.compactMap { $0["instance"] as? Bool }, [false, false])

        let connected = try await connect(w, scope: scope, chosen: ["tenant.webhook.read"])
        eq(try await toolNames(connected.access), ["webhook_deliveries", "webhook_list"])

        let member = try await addUser("member", handle: "visitor", tenant: w.tenantA, by: w.alice)
        let memberStart = try await call(app1, .GET, authorizeQuery(client, p, scope: scope))
        let memberRequest = try XCTUnwrap(params(memberStart.headers.first(name: .location))["request"])
        let memberPath = "api/v1/auth/oauth/requests/\(memberRequest)"
        let memberConsent = try await call(app1, .GET, memberPath, token: member.token)
        eq((memberConsent.json["scopes"] as? [[String: Any]])?.count, 0)
        let forbidden = try await call(app1, .POST, memberPath + "/decision",
            json: ["approve": true, "tenant_id": w.tenantA, "scopes": ["tenant.webhook.read"]], token: member.token)
        eq(forbidden.status, .forbidden)
    }

    // MARK: AK-OA-4 Scopes, Mandant, Widerruf

    func testAKOA4_scopesNarrowAndAccessTokenWorksOnlyOnMCP() async throws {
        let w = try await world()
        let c = try await connect(w, scope: "dms.read")
        eq(try await toolNames(c.access), ["dms_get_document", "dms_get_document_text", "dms_list_documents", "dms_list_folders", "dms_list_inbox", "dms_list_kinds", "dms_search"])
        let suggest = try await call(app1, .POST, "mcp", json: ["jsonrpc": "2.0", "id": 3, "method": "tools/call", "params": ["name": "dms_suggest", "arguments": [String: Any]()]], token: c.access)
        let error = ((suggest.json["result"] as? [String: Any])?["structuredContent"] as? [String: Any])?["error"] as? [String: Any]
        XCTAssertEqual(error?["code"] as? String, "insufficient_scope")
        // Weniger gewählt als verlangt
        let narrower = try await connect(w, scope: "dms.read dms.suggest", chosen: ["dms.read"])
        eq(try await toolNames(narrower.access).count, 7)
        // Das Zugriffstoken ist keine Sitzung und kein API-Token
        for path in ["api/v1/auth/session", "api/v1/auth/api-tokens", "api/v1/tenants/\(w.tenantA)/dms/share?filename=a.pdf"] {
            let r = try await call(app1, path.contains("share") ? .POST : .GET, path, token: c.access)
            XCTAssertEqual(r.status, .unauthorized, path)
        }
    }

    func testAKOA4_revokeAndTenantBinding() async throws {
        let w = try await world()
        let c = try await connect(w)
        let list = try await call(app1, .GET, "api/v1/auth/oauth/grants", token: w.alice.token)
        let items = list.json["items"] as? [[String: Any]] ?? []
        XCTAssertEqual(items.count, 1)
        XCTAssertEqual((items.first?["tenant_id"] as? String)?.lowercased(), w.tenantA.lowercased())
        XCTAssertEqual(items.first?["client_name"] as? String, "Test Client")
        // Modul im Mandanten aus: Werkzeuge verschwinden, Aufruf scheitert nicht am Token
        try await setModule(w.tenantA, false, by: w.alice)
        eq(try await toolNames(c.access), [])
        try await setModule(w.tenantA, true, by: w.alice)
        // RFC 7009: Widerruf des Zugriffstokens trifft nur dieses Token
        let revoked = try await form("oauth/revoke", ["token": c.access, "client_id": c.client])
        XCTAssertEqual(revoked.status, .ok)
        eq(try await rpc(c.access, "ping").status, .unauthorized)
        let r1 = try await form("oauth/token", ["grant_type": "refresh_token", "client_id": c.client, "refresh_token": c.refresh])
        XCTAssertEqual(r1.status, .ok)
        let access2 = r1.json["access_token"] as? String ?? ""
        eq(try await rpc(access2, "ping").status, .ok)
        // Widerruf der Freigabe in der PWA beendet alles sofort
        let id = items.first?["id"] as? String ?? ""
        eq(try await call(app1, .DELETE, "api/v1/auth/oauth/grants/\(id)", token: w.alice.token).status, .noContent)
        eq(try await rpc(access2, "ping").status, .unauthorized)
        let refreshed = try await form("oauth/token", ["grant_type": "refresh_token", "client_id": c.client, "refresh_token": r1.json["refresh_token"] as? String ?? ""])
        XCTAssertEqual(refreshed.json["error"] as? String, "invalid_grant")
        eq(try await call(app1, .DELETE, "api/v1/auth/oauth/grants/\(id)", token: w.alice.token).status, .noContent)
        eq(try await call(app1, .DELETE, "api/v1/auth/oauth/grants/\(UUID().uuidString)", token: w.alice.token).status, .notFound)
    }

    func testAKOA4_migrationRevertsAndPreparesAgain() async throws {
        let database = app1.db(.psql)
        XCTAssertEqual(CreateOAuth().name, "026_oauth")
        try await CreateOAuth().revert(on: database)
        let gone = try await scalar("SELECT count(*)::bigint AS v FROM information_schema.tables WHERE table_name LIKE 'oauth_%'", as: Int.self)
        XCTAssertEqual(gone, 0)
        try await CreateOAuth().prepare(on: database)
        let back = try await scalar("SELECT count(*)::bigint AS v FROM information_schema.tables WHERE table_name LIKE 'oauth_%'", as: Int.self)
        XCTAssertEqual(back, 5)
    }

    // MARK: AK-OA-5 Aufräumen

    func count(_ from: String) async throws -> Int { try await scalar("SELECT count(*)::bigint AS v FROM \(from)", as: Int.self) }

    func testAKOA5_clientsWithoutGrantExpireAfter30Days() async throws {
        let w = try await world()
        let used = try await register(), unused = try await register(), waiting = try await register()
        let granted = try await connect(w).client
        let young = try await register(), p = pkce()
        for client in [used, waiting, young] { eq(try await call(app1, .GET, authorizeQuery(client, p)).status, .found) }   // setzt last_used_at
        try await db.raw("UPDATE oauth_requests SET expires_at = now() - interval '1 second' WHERE client_id <> \(bind: UUID(uuidString: waiting)!)").run()
        try await db.raw("UPDATE oauth_clients SET created_at = now() - interval '31 days' WHERE id <> \(bind: UUID(uuidString: young)!)").run()
        _ = try await register()   // Auslöser
        for (client, left, what) in [(used, 0, "benutzt, ohne Freigabe"), (unused, 0, "unbenutzt"), (waiting, 1, "offene Anfrage"), (granted, 1, "mit Freigabe"), (young, 1, "jung")] {
            eq(try await count("oauth_clients WHERE id = '\(client)'"), left, what)
        }
        eq(try await count("oauth_requests WHERE expires_at <= now()"), 0, "abgelaufene Anfragen")
    }

    func testAKOA5_expiredCodesAndTokensGoUsedRefreshStaysUntilExpiry() async throws {
        let w = try await world()
        let c = try await connect(w)
        func rotate(_ token: String) async throws -> String {
            let r = try await form("oauth/token", ["grant_type": "refresh_token", "client_id": c.client, "refresh_token": token])
            XCTAssertEqual(r.status, .ok, "\(r.json)")
            return r.json["refresh_token"] as? String ?? ""
        }
        let second = try await rotate(c.refresh)
        let third = try await rotate(second)
        // Abgelaufen: der Code, alle Zugriffstoken und das älteste (verbrauchte) Refresh-Token; das zweite ist verbraucht, aber noch gültig.
        try await db.raw("UPDATE oauth_codes SET expires_at = now() - interval '1 second'").run()
        try await db.raw("UPDATE oauth_tokens SET expires_at = now() - interval '1 second' WHERE kind = 'access' OR token_hash = \(bind: AuthSecrets.hash(c.refresh))").run()
        _ = try await rotate(third)   // Auslöser: der Token-Endpunkt räumt nebenbei auf
        eq(try await count("oauth_codes"), 0, "Codes")
        eq(try await count("oauth_tokens WHERE expires_at <= now()"), 0, "abgelaufene Token")
        eq(try await count("oauth_tokens WHERE token_hash = '\(AuthSecrets.hash(second))' AND used_at IS NOT NULL"), 1, "verbrauchtes Refresh-Token bleibt")
        // Wiederverwendung wird weiter erkannt und widerruft die Freigabe.
        eq(try await form("oauth/token", ["grant_type": "refresh_token", "client_id": c.client, "refresh_token": second]).json["error"] as? String, "invalid_grant")
        eq(try await count("oauth_grants WHERE revoked_at IS NULL"), 0)
    }
}
