import Vapor
import Fluent
import SQLKit
import Crypto
import Foundation

// OAuth 2.1 für den MCP-Endpunkt (Karte 7D0C2DE4, Abnahme f-d23b8dbb; Vorbild timetrack-backend `OAuth/*`, Linos Regel vom 4.12.: öffentliche MCPs
// immer mit OAuth). Der Hub ist Autorisierungs- und Ressourcenserver in einem:
// - Metadaten: RFC 9728 (`/.well-known/oauth-protected-resource[/mcp]`) und RFC 8414 (`/.well-known/oauth-authorization-server`);
//   die 401-Antwort von `/mcp` nennt sie als `resource_metadata`.
// - Dynamische Registrierung öffentlicher Clients (RFC 7591, `POST /oauth/register`), nur `https`- oder Loopback-Rückleitungen.
// - Code-Ablauf mit PKCE S256 (Pflicht), `resource` = `<Herkunft>/mcp` (RFC 8707). `GET /oauth/authorize` legt eine Anfrage an und leitet auf die PWA-Seite
//   `/oauth-consent`; dort wählt die angemeldete Person Mandant und Scopes (`POST /api/v1/auth/oauth/requests/{id}/decision`).
// - Token: Zugriff `lho_…` (1 Stunde), Refresh `lhr_…` (30 Tage, Rotation; ein zweites Vorzeigen widerruft die ganze Freigabe). Nur SHA-256 wird gespeichert.
// - Jede Freigabe (`oauth_grants`) ist an Nutzer, Client und genau einen Mandanten gebunden. Zugriffstoken gelten nur für `/mcp`, nie als Sitzung und nie auf
//   anderen Routen (`ApiTokens.authenticate` kennt nur `lhp_`). Die Scopes kommen von den Modulen (`HubModule.tokenScopes` der Module mit `mcpTools`).
// Persönliche API-Tokens (`lhp_`) bleiben als Alternative für Skripte; sie ersetzen OAuth für KI-Clients nicht.

struct CreateOAuth: AsyncMigration {
    let name = "026_oauth"
    func prepare(on db: any Database) async throws {
        try await run(db, [
            """
            CREATE TABLE oauth_clients (id uuid PRIMARY KEY DEFAULT gen_random_uuid(), name text NOT NULL CHECK (char_length(name) BETWEEN 1 AND 100),
              redirect_uris text[] NOT NULL CHECK (cardinality(redirect_uris) BETWEEN 1 AND 5), created_at timestamptz NOT NULL DEFAULT now(), last_used_at timestamptz)
            """,
            """
            CREATE TABLE oauth_requests (id uuid PRIMARY KEY DEFAULT gen_random_uuid(), client_id uuid NOT NULL REFERENCES oauth_clients (id),
              user_id uuid REFERENCES users (id), redirect_uri text NOT NULL, scopes text[] NOT NULL, requested_scopes text[] NOT NULL, state text,
              code_challenge text NOT NULL, resource text NOT NULL, created_at timestamptz NOT NULL DEFAULT now(), expires_at timestamptz NOT NULL, decided_at timestamptz)
            """,
            "CREATE INDEX oauth_requests_expiry ON oauth_requests (expires_at)",
            """
            CREATE TABLE oauth_grants (id uuid PRIMARY KEY DEFAULT gen_random_uuid(), user_id uuid NOT NULL REFERENCES users (id),
              client_id uuid NOT NULL REFERENCES oauth_clients (id), tenant_id uuid NOT NULL REFERENCES tenants (id), scopes text[] NOT NULL,
              created_at timestamptz NOT NULL DEFAULT now(), revoked_at timestamptz, last_used_at timestamptz)
            """,
            "CREATE INDEX oauth_grants_user ON oauth_grants (user_id, created_at)",
            """
            CREATE TABLE oauth_codes (id uuid PRIMARY KEY DEFAULT gen_random_uuid(), code_hash text NOT NULL UNIQUE CHECK (code_hash ~ '^[0-9a-f]{64}$'),
              client_id uuid NOT NULL REFERENCES oauth_clients (id), grant_id uuid NOT NULL REFERENCES oauth_grants (id), scopes text[] NOT NULL,
              redirect_uri text NOT NULL, code_challenge text NOT NULL, resource text NOT NULL,
              created_at timestamptz NOT NULL DEFAULT now(), expires_at timestamptz NOT NULL, consumed_at timestamptz)
            """,
            """
            CREATE TABLE oauth_tokens (id uuid PRIMARY KEY DEFAULT gen_random_uuid(), token_hash text NOT NULL UNIQUE CHECK (token_hash ~ '^[0-9a-f]{64}$'),
              kind text NOT NULL CHECK (kind IN ('access', 'refresh')), grant_id uuid NOT NULL REFERENCES oauth_grants (id), scopes text[] NOT NULL,
              created_at timestamptz NOT NULL DEFAULT now(), expires_at timestamptz NOT NULL, revoked_at timestamptz, used_at timestamptz, parent_id uuid)
            """,
            "CREATE INDEX oauth_tokens_grant ON oauth_tokens (grant_id)"])
    }
    func revert(on db: any Database) async throws {
        try await run(db, ["DROP TABLE oauth_tokens", "DROP TABLE oauth_codes", "DROP TABLE oauth_grants", "DROP TABLE oauth_requests", "DROP TABLE oauth_clients"])
    }
}

/// Fehler nach RFC 6749 5.2 (auch Registrierung und Fehler vor der Rückleitung).
struct OAuthError: Error {
    let status: HTTPResponseStatus
    let code: String
    let description: String
    init(_ code: String, _ description: String, status: HTTPResponseStatus = .badRequest) { self.code = code; self.description = description; self.status = status }
}

enum OAuth {
    static let requestLifetime = 600, codeLifetime = 60, accessLifetime = 3600, refreshLifetime = 30 * 86400
    static let accessPrefix = "lho_", refreshPrefix = "lhr_", tokenLength = 47

    // MARK: Hilfen

    static func issuer(_ req: Request) throws -> String { try req.application.authService().settings.origin }
    static func resource(_ issuer: String) -> String { issuer + "/mcp" }
    static func resourceMetadataURL(_ issuer: String) -> String { issuer + "/.well-known/oauth-protected-resource/mcp" }

    /// MCP scopes declared by modules or by the core.
    static func mcpScopes(_ registry: ModuleRegistry) -> [String] {
        Set(registry.modules.flatMap { m in m.mcpTools.map(\.scope).filter { m.tokenScopes.contains($0) } })
            .union(SystemScope.all).union(TenantScope.all).sorted()
    }

    /// Module that declares the scope; `nil` for the scopes of the core.
    private static func owner(of scope: String, _ registry: ModuleRegistry) -> ModuleKey? { registry.modules.first { $0.tokenScopes.contains(scope) }?.key }

    /// Access that may be ticked in advance: every tool behind it only reads or only proposes. Anything that changes data is ticked by the person.
    private static func preselectable(_ registry: ModuleRegistry) -> Set<String> {
        let tools = registry.modules.flatMap(\.mcpTools)
        return Set(tools.map(\.scope)).subtracting(tools.filter { !$0.readOnly && !$0.proposesOnly }.map(\.scope))
    }

    static func parseScopes(_ raw: String?) -> [String] {
        var seen = Set<String>()
        return (raw ?? "").split(separator: " ").map(String.init).filter { seen.insert($0).inserted }
    }

    private static func base64URL(_ value: String, count: Int = 43) -> Bool {
        value.utf8.count == count && value.utf8.allSatisfy { ($0 >= 48 && $0 <= 57) || ($0 >= 65 && $0 <= 90) || ($0 >= 97 && $0 <= 122) || $0 == 45 || $0 == 95 }
    }
    private static func verifierOK(_ v: String) -> Bool {
        (43...128).contains(v.utf8.count) && v.utf8.allSatisfy { ($0 >= 48 && $0 <= 57) || ($0 >= 65 && $0 <= 90) || ($0 >= 97 && $0 <= 122) || [45, 46, 95, 126].contains($0) }
    }

    /// https, oder http auf Loopback; ohne Fragment, Zugangsdaten und Platzhalter.
    static func validRedirect(_ raw: String) -> Bool {
        guard raw.count <= 2048, !raw.contains("*"), raw.unicodeScalars.allSatisfy({ $0.value > 32 && $0.value < 127 }),
              let parts = URLComponents(string: raw), let scheme = parts.scheme?.lowercased(), let host = parts.host, !host.isEmpty,
              parts.fragment == nil, parts.user == nil, parts.password == nil else { return false }
        if scheme == "https" { return true }
        return scheme == "http" && ["localhost", "127.0.0.1", "[::1]", "::1"].contains(host.lowercased())
    }

    private static func cleanName(_ raw: String) -> String {
        let kept = raw.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) && $0 != "<" && $0 != ">" && $0 != "\u{200B}" }
        return String(String.UnicodeScalarView(kept)).split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private static func limit(_ purpose: String, max: Int, ip: String, on db: any Database) async throws {
        guard try await RateLimiter(max: max, windowSeconds: 300).hit(purpose + ":" + AuthSecrets.hash(ip), on: db) else {
            throw OAuthError("temporarily_unavailable", "Too many requests.", status: .tooManyRequests)
        }
    }

    private static func callback(_ base: String, issuer: String, _ items: [(String, String)]) -> String {
        guard var parts = URLComponents(string: base) else { return base }
        parts.queryItems = (parts.queryItems ?? []) + (items + [("iss", issuer)]).map { URLQueryItem(name: $0.0, value: $0.1) }
        return parts.string ?? base
    }

    // MARK: Aufräumen

    /// Die eine Aufräumstelle (Karte 6B2C6C64), nebenbei bei Registrierung, Anfrage und Token-Abruf: abgelaufene Anfragen, Codes und Token sowie
    /// Clients, die nach 30 Tagen keine Freigabe haben. Verbrauchte Refresh-Token bleiben bis zum Ablauf (Wiederverwendungs-Erkennung).
    private static func sweep(on s: any SQLDatabase) async throws {
        for table in ["oauth_requests", "oauth_codes", "oauth_tokens"] {
            try await s.raw("DELETE FROM \(unsafeRaw: table) WHERE expires_at <= now()").run()
        }
        try await s.raw("""
            DELETE FROM oauth_clients c WHERE c.created_at < now() - interval '30 days'
              AND NOT EXISTS (SELECT 1 FROM oauth_requests r WHERE r.client_id = c.id) AND NOT EXISTS (SELECT 1 FROM oauth_grants g WHERE g.client_id = c.id)
            """).run()
    }

    // MARK: Metadaten

    static func protectedResourceMetadata(issuer: String, scopes: [String]) -> [String: Any] {
        ["resource": resource(issuer), "authorization_servers": [issuer], "scopes_supported": scopes, "bearer_methods_supported": ["header"]]
    }
    static func authorizationServerMetadata(issuer: String, scopes: [String]) -> [String: Any] {
        ["issuer": issuer, "authorization_endpoint": issuer + "/oauth/authorize", "token_endpoint": issuer + "/oauth/token",
         "registration_endpoint": issuer + "/oauth/register", "revocation_endpoint": issuer + "/oauth/revoke",
         "response_types_supported": ["code"], "grant_types_supported": ["authorization_code", "refresh_token"],
         "code_challenge_methods_supported": ["S256"], "token_endpoint_auth_methods_supported": ["none"],
         "revocation_endpoint_auth_methods_supported": ["none"], "scopes_supported": scopes, "authorization_response_iss_parameter_supported": true]
    }

    // MARK: Registrierung (RFC 7591)

    static func register(_ body: [String: Any], ip: String, on db: any Database) async throws -> [String: Any] {
        try await limit("oauth_register", max: 20, ip: ip, on: db)
        guard let uris = body["redirect_uris"] as? [String], (1...5).contains(uris.count) else {
            throw OAuthError("invalid_redirect_uri", "redirect_uris must contain 1 to 5 entries.")
        }
        guard uris.allSatisfy(validRedirect) else {
            throw OAuthError("invalid_redirect_uri", "Redirect URIs must be https (or loopback http) without fragment, credentials or wildcard.")
        }
        if let method = body["token_endpoint_auth_method"] as? String, method != "none" {
            throw OAuthError("invalid_client_metadata", "Only public clients (token_endpoint_auth_method none) are supported.")
        }
        if let grants = body["grant_types"] as? [String], grants.isEmpty || !Set(grants).isSubset(of: ["authorization_code", "refresh_token"]) {
            throw OAuthError("invalid_client_metadata", "Unsupported grant_types.")
        }
        if let types = body["response_types"] as? [String], types != ["code"] { throw OAuthError("invalid_client_metadata", "Unsupported response_types.") }
        var name = cleanName(body["client_name"] as? String ?? "")
        if name.count > 100 { throw OAuthError("invalid_client_metadata", "client_name is limited to 100 characters.") }
        let unique = uris.reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
        if name.isEmpty { name = URLComponents(string: unique[0])?.host ?? "Client" }
        let s = try sql(db)
        guard let row = try await s.raw("INSERT INTO oauth_clients (name, redirect_uris) VALUES (\(bind: name), \(bind: unique)::text[]) RETURNING id, created_at").first() else {
            throw Abort(.internalServerError)
        }
        try await sweep(on: s)
        return ["client_id": try row.decode(column: "id", as: UUID.self).uuidString, "client_name": name, "redirect_uris": unique, "token_endpoint_auth_method": "none",
                "grant_types": body["grant_types"] as? [String] ?? ["authorization_code", "refresh_token"], "response_types": ["code"],
                "client_id_issued_at": Int(try row.decode(column: "created_at", as: Date.self).timeIntervalSince1970)]
    }

    // MARK: Autorisierungsanfrage

    /// Liefert die Zieladresse der Weiterleitung. Fehler vor einem gültigen Client/Redirect-Paar werfen (keine Weiterleitung).
    static func authorize(_ q: [String: String], issuer: String, scopes available: [String], ip: String, on db: any Database) async throws -> String {
        try await limit("oauth_authorize", max: 30, ip: ip, on: db)
        let s = try sql(db)
        guard let clientID = q["client_id"].flatMap(UUID.init(uuidString:)),
              let client = try await s.raw("SELECT redirect_uris FROM oauth_clients WHERE id = \(bind: clientID)").first() else {
            throw OAuthError("invalid_client", "Unknown client_id.")
        }
        guard let redirect = q["redirect_uri"], try client.decode(column: "redirect_uris", as: [String].self).contains(redirect) else {
            throw OAuthError("invalid_request", "redirect_uri does not match a registered redirect URI.")
        }
        func fail(_ code: String, _ text: String) -> String {
            callback(redirect, issuer: issuer, [("error", code), ("error_description", text)] + (q["state"].map { [("state", $0)] } ?? []))
        }
        guard q["response_type"] == "code" else { return fail("unsupported_response_type", "response_type must be code.") }
        if let state = q["state"], state.count > 512 { return fail("invalid_request", "state is too long.") }
        guard let challenge = q["code_challenge"], base64URL(challenge), q["code_challenge_method"] == "S256" else {
            return fail("invalid_request", "PKCE with code_challenge_method S256 is required.")
        }
        guard q["resource"] == resource(issuer) else { return fail("invalid_target", "resource must be the MCP resource.") }
        let requested = parseScopes(q["scope"])
        guard requested.allSatisfy(available.contains) else { return fail("invalid_scope", "Unknown scope.") }
        let preselected = requested.isEmpty ? available : requested
        guard let row = try await s.raw("""
            INSERT INTO oauth_requests (client_id, redirect_uri, scopes, requested_scopes, state, code_challenge, resource, expires_at)
            VALUES (\(bind: clientID), \(bind: redirect), \(bind: preselected)::text[], \(bind: requested)::text[], \(bind: q["state"]), \(bind: challenge),
                    \(bind: resource(issuer)), now() + (\(bind: requestLifetime)::bigint * interval '1 second'))
            RETURNING id
            """).first() else { throw Abort(.internalServerError) }
        try await s.raw("UPDATE oauth_clients SET last_used_at = now() WHERE id = \(bind: clientID)").run()
        try await sweep(on: s)
        return issuer + "/oauth-consent?request=" + (try row.decode(column: "id", as: UUID.self).uuidString)
    }

    // MARK: Einwilligung (Sitzung der Person)

    /// Die Anfrage gehört der ersten Person, die sie öffnet; jede andere Sitzung bekommt 404.
    private static func bind(_ id: UUID, user: UUID, on s: any SQLDatabase) async throws -> any SQLRow {
        try await s.raw("UPDATE oauth_requests SET user_id = \(bind: user) WHERE id = \(bind: id) AND user_id IS NULL AND expires_at > now()").run()
        guard let row = try await s.raw("""
            SELECT r.id, r.scopes, r.requested_scopes, r.redirect_uri, r.state, r.code_challenge, r.resource, r.expires_at, r.client_id, c.name
            FROM oauth_requests r JOIN oauth_clients c ON c.id = r.client_id
            WHERE r.id = \(bind: id) AND r.user_id = \(bind: user) AND r.expires_at > now() AND r.decided_at IS NULL
            """).first() else { throw HubError(.notFound, "not_found") }
        return row
    }

    static func consent(_ id: UUID, user: UUID, isOperator: Bool, registry: ModuleRegistry, on db: any Database) async throws -> [String: Any] {
        let s = try sql(db)
        let row = try await bind(id, user: user, on: s)
        let redirect = URLComponents(string: try row.decode(column: "redirect_uri", as: String.self))
        let preselected = Set(try row.decode(column: "scopes", as: [String].self)), requested = try row.decode(column: "requested_scopes", as: [String].self)
        var offered = (requested.isEmpty ? mcpScopes(registry) : requested).filter { isOperator || !SystemScope.all.contains($0) }
<<<<<<< HEAD
        if !TenantScope.all.isDisjoint(with: offered) {
            let memberships = try await TenancyService.memberships(of: user, on: db)
            let permissions = Set(memberships.flatMap { TenantScope.granted(to: $0.role) })
            offered.removeAll { TenantScope.all.contains($0) && !permissions.contains($0) }
        }
        // Access to the instance, webhooks and members requires an explicit choice.
        let scopes: [[String: Any]] = offered.map { scope in
            let instance = SystemScope.all.contains(scope)
            return ["name": scope, "selected": !instance && !TenantScope.all.contains(scope) && preselected.contains(scope), "instance": instance]
=======
        // Where the person can grant each access: the module is effective in the company, webhook access needs the role there.
        var tenants = [String: [String]]()
        for membership in try await TenancyService.memberships(of: user, on: db) {
            let effective = Set(try await ModuleService.statuses(registry, tenant: membership.tenantID, on: s).filter(\.effective).map(\.key))
            let permissions = Permissions.of(membership.role)
            for scope in offered where !SystemScope.all.contains(scope) {
                if owner(of: scope, registry).map(effective.contains) ?? permissions.contains(scope) { tenants[scope, default: []].append(membership.tenantID.uuidString) }
            }
        }
        offered.removeAll { WebhookPermission.all.contains($0) && tenants[$0] == nil }
        // Instance access, webhook access and every change require an explicit choice.
        let harmless = preselectable(registry)
        let scopes: [[String: Any]] = offered.map { scope in
            ["name": scope, "selected": harmless.contains(scope) && preselected.contains(scope), "instance": SystemScope.all.contains(scope), "tenants": tenants[scope] ?? []]
>>>>>>> origin/main
        }
        return ["id": id.uuidString, "client_name": try row.decode(column: "name", as: String.self),
                "redirect_host": (redirect?.host ?? "") + (redirect?.port.map { ":\($0)" } ?? ""), "scopes": scopes,
                "expires_at": iso(try row.decode(column: "expires_at", as: Date.self))]
    }

    /// Antwortet mit der Adresse, an die der Browser zum Client zurückgeleitet wird (Code oder `access_denied`).
    static func decide(_ id: UUID, user: UUID, session: UUID, isOperator: Bool, approve: Bool, scopes: [String]?, tenant: UUID?, issuer: String, registry: ModuleRegistry, requestID: String,
                       on db: any Database) async throws -> String {
        try await inTransaction(db) { s in
            try await holdSession(session, of: user, on: s)
            let row = try await bind(id, user: user, on: s)
            let redirect = try row.decode(column: "redirect_uri", as: String.self), state = try row.decode(column: "state", as: String?.self)
            let stateItem = state.map { [("state", $0)] } ?? []
            let offered = try row.decode(column: "requested_scopes", as: [String].self)
            let allowed = (offered.isEmpty ? mcpScopes(registry) : offered).filter { isOperator || !SystemScope.all.contains($0) }
            var chosen: [String] = [], tenantID: UUID?
            if approve {
                chosen = Array(Set(scopes ?? [])).sorted()
                guard !chosen.isEmpty, chosen.allSatisfy(allowed.contains) else { throw HubError.invalid("scopes") }
                guard let tenant else { throw HubError.invalid("tenant_id") }
                guard let role = try await TenancyService.role(of: user, in: tenant, on: s) else { throw HubError(.notFound, "not_found") }
                guard TenantScope.all.intersection(chosen).isSubset(of: TenantScope.granted(to: role))
                else { throw HubError(.forbidden, "forbidden") }
<<<<<<< HEAD
                // Jeder gewählte Scope braucht sein Modul im Mandanten.
                let effective = try await ModuleService.statuses(registry, tenant: tenant, on: s).filter(\.effective).map(\.key)
                let coreScopes = TenantScope.all.union(SystemScope.all)
                guard chosen.allSatisfy({ scope in coreScopes.contains(scope) || registry.modules.contains { $0.tokenScopes.contains(scope) && effective.contains($0.key) } }) else {
                    throw HubError(.notFound, "module_disabled")
                }
=======
                // Every chosen scope needs its module in the company; the answer names what is missing.
                let effective = Set(try await ModuleService.statuses(registry, tenant: tenant, on: s).filter(\.effective).map(\.key))
                let disabled = chosen.compactMap { scope in owner(of: scope, registry).flatMap { effective.contains($0) ? nil : FieldError(field: scope, code: $0) } }
                guard disabled.isEmpty else { throw HubError(.notFound, "module_disabled", errors: disabled) }
>>>>>>> origin/main
                tenantID = tenant
            }
            guard let consumed = try await s.raw("UPDATE oauth_requests SET decided_at = now() WHERE id = \(bind: id) AND decided_at IS NULL AND expires_at > now() RETURNING id").first(),
                  (try? consumed.decode(column: "id", as: UUID.self)) != nil else { throw HubError(.conflict, "conflict") }
            guard approve, let tenantID else {
                try await AuditLog.record(AuditEvent(action: "auth.oauth.denied", actor: user, subjectType: "oauth_request", subjectID: id.uuidString, requestID: requestID), on: s)
                return callback(redirect, issuer: issuer, [("error", "access_denied"), ("error_description", "The user denied the request.")] + stateItem)
            }
            let clientID = try row.decode(column: "client_id", as: UUID.self)
            let grantID: UUID
            if let existing = try await s.raw("""
                UPDATE oauth_grants SET scopes = \(bind: chosen)::text[] WHERE id = (SELECT id FROM oauth_grants WHERE user_id = \(bind: user) AND client_id = \(bind: clientID)
                  AND tenant_id = \(bind: tenantID) AND revoked_at IS NULL LIMIT 1) RETURNING id
                """).first() {
                grantID = try existing.decode(column: "id", as: UUID.self)
            } else {
                guard let created = try await s.raw("""
                    INSERT INTO oauth_grants (user_id, client_id, tenant_id, scopes) VALUES (\(bind: user), \(bind: clientID), \(bind: tenantID), \(bind: chosen)::text[]) RETURNING id
                    """).first() else { throw Abort(.internalServerError) }
                grantID = try created.decode(column: "id", as: UUID.self)
            }
            let code = AuthSecrets.token()
            try await s.raw("""
                INSERT INTO oauth_codes (code_hash, client_id, grant_id, scopes, redirect_uri, code_challenge, resource, expires_at)
                VALUES (\(bind: AuthSecrets.hash(code)), \(bind: clientID), \(bind: grantID), \(bind: chosen)::text[], \(bind: redirect),
                        \(bind: try row.decode(column: "code_challenge", as: String.self)), \(bind: try row.decode(column: "resource", as: String.self)),
                        now() + (\(bind: codeLifetime)::bigint * interval '1 second'))
                """).run()
            try await AuditLog.record(AuditEvent(action: "auth.oauth.granted", actor: user, tenant: tenantID, subjectType: "oauth_grant", subjectID: grantID.uuidString,
                                                 meta: ["scopes": .number(Int64(chosen.count))], requestID: requestID), on: s)
            return callback(redirect, issuer: issuer, [("code", code)] + stateItem)
        }
    }

    // MARK: Token-Endpunkt

    private static func issue(grant: UUID, scopes: [String], parent: UUID?, on s: any SQLDatabase) async throws -> Data {
        let access = accessPrefix + AuthSecrets.token(), refresh = refreshPrefix + AuthSecrets.token()
        for (value, kind, life) in [(access, "access", accessLifetime), (refresh, "refresh", refreshLifetime)] {
            try await s.raw("""
                INSERT INTO oauth_tokens (token_hash, kind, grant_id, scopes, expires_at, parent_id)
                VALUES (\(bind: AuthSecrets.hash(value)), \(bind: kind), \(bind: grant), \(bind: scopes)::text[], now() + (\(bind: life)::bigint * interval '1 second'),
                        \(bind: kind == "refresh" ? parent : nil))
                """).run()
        }
        try await s.raw("UPDATE oauth_grants SET last_used_at = now() WHERE id = \(bind: grant)").run()
        return try JSONSerialization.data(withJSONObject: ["access_token": access, "token_type": "Bearer", "expires_in": accessLifetime, "refresh_token": refresh,
                                                           "scope": scopes.joined(separator: " ")] as [String: Any])
    }

    private static func revokeGrant(_ id: UUID, on s: any SQLDatabase) async throws {
        try await s.raw("UPDATE oauth_grants SET revoked_at = now() WHERE id = \(bind: id) AND revoked_at IS NULL").run()
        try await s.raw("UPDATE oauth_tokens SET revoked_at = now() WHERE grant_id = \(bind: id) AND revoked_at IS NULL").run()
    }

    /// Eine Freigabe ist nutzbar, solange sie nicht widerrufen ist, die Person aktiv bleibt und noch Mitglied des Mandanten ist.
    private static func grantActive(_ id: UUID, on s: any SQLDatabase) async throws -> Bool {
        try await s.raw("""
            SELECT 1 AS ok FROM oauth_grants g JOIN users u ON u.id = g.user_id
            WHERE g.id = \(bind: id) AND g.revoked_at IS NULL AND u.disabled_at IS NULL
              AND EXISTS (SELECT 1 FROM memberships m WHERE m.user_id = g.user_id AND m.tenant_id = g.tenant_id)
            """).first() != nil
    }

    /// `form` sind die Formularfelder des Token-Endpunkts.
    static func token(_ form: [String: String], issuer: String, ip: String, on db: any Database) async throws -> Data {
        try await limit("oauth_token", max: 1200, ip: ip, on: db)
        guard let clientID = form["client_id"].flatMap(UUID.init(uuidString:)) else { throw OAuthError("invalid_client", "Unknown client_id.") }
        guard try await RateLimiter(max: 120, windowSeconds: 300).hit("oauth_token_pair:" + AuthSecrets.hash(ip + clientID.uuidString), on: db) else {
            throw OAuthError("temporarily_unavailable", "Too many token requests.", status: .tooManyRequests)
        }
        try await sweep(on: try sql(db))
        guard try await sql(db).raw("SELECT 1 AS ok FROM oauth_clients WHERE id = \(bind: clientID)").first() != nil else { throw OAuthError("invalid_client", "Unknown client_id.") }
        if let value = form["resource"], value != resource(issuer) { throw OAuthError("invalid_target", "resource must be the MCP resource.") }
        switch form["grant_type"] {
        case "authorization_code": return try await exchange(form, client: clientID, issuer: issuer, on: db)
        case "refresh_token": return try await refresh(form, client: clientID, on: db)
        default: throw OAuthError("unsupported_grant_type", "grant_type must be authorization_code or refresh_token.")
        }
    }

    private static func exchange(_ form: [String: String], client: UUID, issuer: String, on db: any Database) async throws -> Data {
        guard let code = form["code"], let redirect = form["redirect_uri"], let verifier = form["code_verifier"] else {
            throw OAuthError("invalid_request", "code, redirect_uri and code_verifier are required.")
        }
        let invalid = OAuthError("invalid_grant", "The authorization code is invalid, expired or already used.")
        guard verifierOK(verifier), base64URL(code) else { throw invalid }
        let hash = AuthSecrets.hash(code)
        let result: Data? = try await inTransaction(db) { s in
            guard let row = try await s.raw("""
                SELECT id, client_id, grant_id, scopes, redirect_uri, code_challenge, resource, expires_at > now() AS live, consumed_at IS NOT NULL AS used
                FROM oauth_codes WHERE code_hash = \(bind: hash) FOR UPDATE
                """).first() else { return nil }
            let grant = try row.decode(column: "grant_id", as: UUID.self)
            guard try row.decode(column: "client_id", as: UUID.self) == client, try row.decode(column: "redirect_uri", as: String.self) == redirect,
                  try row.decode(column: "resource", as: String.self) == resource(issuer), try row.decode(column: "live", as: Bool.self) else { return nil }
            if try row.decode(column: "used", as: Bool.self) { try await revokeGrant(grant, on: s); return nil }   // zweites Einlösen: Freigabe widerrufen
            let challenge = Data(SHA256.hash(data: Data(verifier.utf8))).base64URL
            guard AuthSecrets.equal(challenge, try row.decode(column: "code_challenge", as: String.self)) else { return nil }
            try await s.raw("UPDATE oauth_codes SET consumed_at = now() WHERE id = \(bind: try row.decode(column: "id", as: UUID.self))").run()
            guard try await grantActive(grant, on: s) else { return nil }
            return try await issue(grant: grant, scopes: try row.decode(column: "scopes", as: [String].self), parent: nil, on: s)
        }
        guard let result else { throw invalid }
        return result
    }

    private static func refresh(_ form: [String: String], client: UUID, on db: any Database) async throws -> Data {
        let invalid = OAuthError("invalid_grant", "The refresh token is invalid, expired or revoked.")
        guard let presented = form["refresh_token"], presented.hasPrefix(refreshPrefix), presented.utf8.count == tokenLength else { throw invalid }
        let narrowed = form["scope"].map { parseScopes($0) }
        let hash = AuthSecrets.hash(presented)
        let outcome: Result<Data, OAuthError> = try await inTransaction(db) { s in
            guard let row = try await s.raw("""
                SELECT t.id, t.grant_id, t.scopes, t.used_at IS NOT NULL AS used, t.revoked_at IS NOT NULL AS revoked, t.expires_at > now() AS live,
                       g.client_id, g.scopes AS grant_scopes
                FROM oauth_tokens t JOIN oauth_grants g ON g.id = t.grant_id WHERE t.token_hash = \(bind: hash) AND t.kind = 'refresh' FOR UPDATE OF t
                """).first(), try row.decode(column: "client_id", as: UUID.self) == client else { return .failure(invalid) }
            let grant = try row.decode(column: "grant_id", as: UUID.self)
            // Ein bereits getauschtes Refresh-Token zeigt Wiederverwendung: die ganze Freigabe fällt.
            if try row.decode(column: "used", as: Bool.self) { try await revokeGrant(grant, on: s); return .failure(invalid) }
            guard !(try row.decode(column: "revoked", as: Bool.self)), try row.decode(column: "live", as: Bool.self), try await grantActive(grant, on: s) else { return .failure(invalid) }
            var scopes = Array(Set(try row.decode(column: "scopes", as: [String].self)).intersection(try row.decode(column: "grant_scopes", as: [String].self))).sorted()
            if let narrowed, !narrowed.isEmpty {
                guard narrowed.allSatisfy(scopes.contains) else { return .failure(OAuthError("invalid_scope", "scope exceeds the original grant.")) }
                scopes = narrowed
            }
            let id = try row.decode(column: "id", as: UUID.self)
            try await s.raw("UPDATE oauth_tokens SET used_at = now() WHERE id = \(bind: id)").run()
            return .success(try await issue(grant: grant, scopes: scopes, parent: id, on: s))
        }
        return try outcome.get()
    }

    /// RFC 7009: ein Refresh-Token beendet die ganze Freigabe, ein Zugriffstoken nur sich selbst. Unbekanntes wird still ignoriert.
    static func revoke(token: String, clientID: String?, on db: any Database) async throws {
        guard token.utf8.count == tokenLength else { return }
        try await inTransaction(db) { s in
            guard let row = try await s.raw("""
                SELECT t.id, t.kind, t.grant_id, g.client_id FROM oauth_tokens t JOIN oauth_grants g ON g.id = t.grant_id WHERE t.token_hash = \(bind: AuthSecrets.hash(token))
                """).first() else { return }
            if let clientID { guard UUID(uuidString: clientID) == (try row.decode(column: "client_id", as: UUID.self)) else { return } }
            if try row.decode(column: "kind", as: String.self) == "refresh" { try await revokeGrant(try row.decode(column: "grant_id", as: UUID.self), on: s) }
            else { try await s.raw("UPDATE oauth_tokens SET revoked_at = now() WHERE id = \(bind: try row.decode(column: "id", as: UUID.self)) AND revoked_at IS NULL").run() }
        }
    }

    // MARK: Zugriffstoken am MCP-Endpunkt

    /// Prüft ein Zugriffstoken bei jeder Nutzung gegen die Datenbank (kein Cache: Widerruf wirkt sofort). `tokenID` der Identität ist die Freigabe.
    static func authenticate(_ bearer: String, registry: ModuleRegistry, on db: any Database) async throws -> TokenIdentity? {
        guard bearer.hasPrefix(accessPrefix), bearer.utf8.count == tokenLength else { return nil }
        let s = try sql(db)
        guard let row = try await s.raw("""
            SELECT g.id AS grant_id, g.tenant_id, g.scopes AS grant_scopes, t.scopes, t.expires_at, u.id AS user_id, u.handle, u.display_name
            FROM oauth_tokens t JOIN oauth_grants g ON g.id = t.grant_id JOIN users u ON u.id = g.user_id
            WHERE t.token_hash = \(bind: AuthSecrets.hash(bearer)) AND t.kind = 'access' AND t.revoked_at IS NULL AND t.expires_at > now()
              AND g.revoked_at IS NULL AND u.disabled_at IS NULL
            """).first() else { return nil }
        let grant = try row.decode(column: "grant_id", as: UUID.self)
        try await s.raw("UPDATE oauth_grants SET last_used_at = now() WHERE id = \(bind: grant) AND (last_used_at IS NULL OR last_used_at < now() - interval '60 seconds')").run()
        // Eine später eingeschränkte Freigabe wirkt sofort auch auf ausgestellte Token.
        let scopes = Set(try row.decode(column: "scopes", as: [String].self)).intersection(try row.decode(column: "grant_scopes", as: [String].self)).intersection(mcpScopes(registry))
        let user = AuthUser(id: try row.decode(column: "user_id", as: UUID.self), handle: try row.decode(column: "handle", as: String.self),
                            displayName: try row.decode(column: "display_name", as: String.self), isOperator: false)
        return TokenIdentity(context: AuthContext(sessionID: grant, user: user, kind: .normal, expiresAt: try row.decode(column: "expires_at", as: Date.self), token: "", viaCookie: false),
                             tokenID: grant, tenant: try row.decode(column: "tenant_id", as: UUID.self), scopes: scopes)
    }

    // MARK: Freigaben der Person

    static func grants(user: UUID, on db: any Database) async throws -> [[String: Any]] {
        try await sql(db).raw("""
            SELECT g.id, c.name AS client_name, g.tenant_id, t.name AS tenant_name, g.scopes, g.created_at, g.last_used_at
            FROM oauth_grants g JOIN oauth_clients c ON c.id = g.client_id JOIN tenants t ON t.id = g.tenant_id
            WHERE g.user_id = \(bind: user) AND g.revoked_at IS NULL ORDER BY g.created_at DESC, g.id
            """).all().map { r in
            ["id": try r.decode(column: "id", as: UUID.self).uuidString, "client_name": try r.decode(column: "client_name", as: String.self),
             "tenant_id": try r.decode(column: "tenant_id", as: UUID.self).uuidString, "tenant_name": try r.decode(column: "tenant_name", as: String.self),
             "scopes": try r.decode(column: "scopes", as: [String].self), "created_at": iso(try r.decode(column: "created_at", as: Date.self)),
             "last_used_at": try r.decode(column: "last_used_at", as: Date?.self).map(iso) as Any? ?? NSNull()]
        }
    }

    static func revokeGrant(_ id: UUID, user: UUID, requestID: String, on db: any Database) async throws -> Bool {
        try await inTransaction(db) { s in
            guard let row = try await s.raw("SELECT tenant_id, revoked_at FROM oauth_grants WHERE id = \(bind: id) AND user_id = \(bind: user) FOR UPDATE").first() else { return false }
            if try row.decode(column: "revoked_at", as: Date?.self) == nil {
                try await revokeGrant(id, on: s)
                try await AuditLog.record(AuditEvent(action: "auth.oauth.revoked", actor: user, tenant: try row.decode(column: "tenant_id", as: UUID.self),
                                                     subjectType: "oauth_grant", subjectID: id.uuidString, requestID: requestID), on: s)
            }
            return true
        }
    }

    /// Takes single rights away from a connection and returns what is left; `nil` if the person has no such active connection. It can only narrow: more
    /// access needs a new consent. Issued tokens and codes lose the right too, so that connecting again does not bring it back to them.
    static func withdraw(_ scopes: [String], from id: UUID, user: UUID, requestID: String, on db: any Database) async throws -> [String]? {
        try await inTransaction(db) { s in
            guard let row = try await s.raw("SELECT tenant_id, scopes FROM oauth_grants WHERE id = \(bind: id) AND user_id = \(bind: user) AND revoked_at IS NULL FOR UPDATE").first()
            else { return nil }
            let current = try row.decode(column: "scopes", as: [String].self), left = current.filter { !scopes.contains($0) }
            if left == current { return current }
            if left.isEmpty { try await revokeGrant(id, on: s) }
            else {
                try await s.raw("UPDATE oauth_grants SET scopes = \(bind: left)::text[] WHERE id = \(bind: id)").run()
                for table in ["oauth_codes", "oauth_tokens"] {
                    try await s.raw("""
                        UPDATE \(unsafeRaw: table) SET scopes = ARRAY(SELECT x FROM unnest(scopes) x WHERE x <> ALL (\(bind: scopes)::text[]))
                        WHERE grant_id = \(bind: id) AND scopes && \(bind: scopes)::text[]
                        """).run()
                }
            }
            try await AuditLog.record(AuditEvent(action: left.isEmpty ? "auth.oauth.revoked" : "auth.oauth.narrowed", actor: user,
                                                 tenant: try row.decode(column: "tenant_id", as: UUID.self), subjectType: "oauth_grant", subjectID: id.uuidString,
                                                 meta: ["scopes": .number(Int64(left.count))], requestID: requestID), on: s)
            return left
        }
    }
}

// MARK: Routen

private func machine(_ req: Request, _ body: () async throws -> Response) async throws -> Response {
    let response: Response
    do { response = try await body() }
    catch let e as OAuthError { response = try oauthErrorResponse(e) }
    catch {
        guard let abort = error as? any AbortError, abort.status.code < 500, abort.status != .tooManyRequests else { throw error }
        response = try oauthErrorResponse(OAuthError("invalid_request", "Malformed request."))
    }
    response.headers.replaceOrAdd(name: .cacheControl, value: "no-store")
    response.headers.replaceOrAdd(name: .pragma, value: "no-cache")
    // Vorbild timetrack-backend `OAuthRoutes.swift`: Browser-Clients (MCP Inspector) rufen diese Adressen aus dem Browser auf.
    response.headers.replaceOrAdd(name: .accessControlAllowOrigin, value: "*")
    return response
}

@Sendable private func preflight(_ req: Request) -> Response {
    let response = Response(status: .noContent)
    response.headers.replaceOrAdd(name: .accessControlAllowOrigin, value: "*")
    response.headers.replaceOrAdd(name: .accessControlAllowMethods, value: "GET, POST, OPTIONS")
    response.headers.replaceOrAdd(name: .accessControlAllowHeaders, value: "Content-Type, Authorization, MCP-Protocol-Version")
    response.headers.replaceOrAdd(name: .accessControlMaxAge, value: "600")
    return response
}

private func oauthErrorResponse(_ e: OAuthError) throws -> Response {
    var headers = HTTPHeaders()
    if e.status == .tooManyRequests { headers.replaceOrAdd(name: "Retry-After", value: "300") }
    let response = try jsonResponse(["error": e.code, "error_description": e.description], status: e.status)
    for (k, v) in headers { response.headers.replaceOrAdd(name: k, value: v) }
    return response
}

private struct OAuthFormBody: Decodable {
    let values: [String: String]
    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        var out = [String: String]()
        for key in c.allKeys { if let v = try? c.decode(String.self, forKey: key) { out[key.stringValue] = v } }
        values = out
    }
    struct AnyKey: CodingKey {
        var stringValue: String; var intValue: Int? { nil }
        init?(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }
}

package func registerOAuthRoutes(_ app: Application) {
    @Sendable func scopes(_ req: Request) -> [String] { OAuth.mcpScopes(req.application.hubModules) }
    for path in ["oauth-protected-resource", "oauth-protected-resource/mcp"] {
        let components = [PathComponent(stringLiteral: ".well-known")] + path.split(separator: "/").map { PathComponent(stringLiteral: String($0)) }
        app.get(components) { req in
            try await machine(req) { try jsonResponse(OAuth.protectedResourceMetadata(issuer: try OAuth.issuer(req), scopes: scopes(req))) }
        }
    }
    app.get(".well-known", "oauth-authorization-server") { req in
        try await machine(req) { try jsonResponse(OAuth.authorizationServerMetadata(issuer: try OAuth.issuer(req), scopes: scopes(req))) }
    }
    for path: [PathComponent] in [[".well-known", "oauth-protected-resource"], [".well-known", "oauth-protected-resource", "mcp"],
                                  [".well-known", "oauth-authorization-server"], ["oauth", "register"], ["oauth", "token"], ["oauth", "revoke"]] {
        app.on(.OPTIONS, path, use: preflight)
    }
    app.on(.POST, "oauth", "register", body: .collect(maxSize: "16kb")) { req in
        try await machine(req) {
            guard let buffer = req.body.data, let body = StrictJSON.object(Data(buffer: buffer)) else { throw OAuthError("invalid_client_metadata", "Body must be a JSON object.") }
            return try jsonResponse(try await OAuth.register(body, ip: req.clientAddress, on: req.db), status: .created)
        }
    }
    // Fehler vor einem gültigen Client/Redirect-Paar als JSON, alle anderen als Weiterleitung zum Client.
    app.get("oauth", "authorize") { req async throws -> Response in
        try await machine(req) {
            var query = [String: String]()
            // Formularkodierung: "+" ist ein Leerzeichen (MCP-Clients senden scope=a+b); ein echtes Plus kommt als %2B.
            let raw = (req.url.query ?? "").replacingOccurrences(of: "+", with: "%20")
            for item in URLComponents(string: "?" + raw)?.queryItems ?? [] { if query[item.name] == nil, let v = item.value { query[item.name] = v } }
            let location = try await OAuth.authorize(query, issuer: try OAuth.issuer(req), scopes: scopes(req), ip: req.clientAddress, on: req.db)
            let response = Response(status: .found)
            response.headers.replaceOrAdd(name: .location, value: location)
            response.headers.replaceOrAdd(name: "Referrer-Policy", value: "no-referrer")
            return response
        }
    }
    app.on(.POST, "oauth", "token", body: .collect(maxSize: "16kb")) { req in
        try await machine(req) {
            let form = try req.content.decode(OAuthFormBody.self).values
            let data = try await OAuth.token(form, issuer: try OAuth.issuer(req), ip: req.clientAddress, on: req.db)
            var headers = HTTPHeaders(); headers.contentType = .json
            return Response(status: .ok, headers: headers, body: .init(data: data))
        }
    }
    app.on(.POST, "oauth", "revoke", body: .collect(maxSize: "16kb")) { req in
        try await machine(req) {
            let form = try req.content.decode(OAuthFormBody.self).values
            if let token = form["token"] { try await OAuth.revoke(token: token, clientID: form["client_id"], on: req.db) }
            return try jsonResponse([String: String]())
        }
    }

    // Einwilligung und Freigaben: nur Sitzungen (kein Token, keine Notfall-Sitzung)
    let session = app.grouped("api", "v1").grouped(SessionMiddleware()).grouped(RequireSession()).grouped("auth", "oauth")
    session.get("requests", ":id") { req async throws -> Response in
        guard let id = req.parameters.get("id", as: UUID.self) else { throw HubError(.notFound, "not_found") }
        let user = try req.requireAuth().user
        return try jsonResponse(try await OAuth.consent(id, user: user.id, isOperator: user.isOperator, registry: req.application.hubModules, on: req.db))
    }
    session.post("requests", ":id", "decision") { req async throws -> Response in
        guard let id = req.parameters.get("id", as: UUID.self) else { throw HubError(.notFound, "not_found") }
        guard let buffer = req.body.data, let body = StrictJSON.object(Data(buffer: buffer)), let approve = body["approve"] as? Bool else { throw HubError.invalid("approve") }
        for key in body.keys where !["approve", "scopes", "tenant_id"].contains(key) { throw HubError.invalid(key, "unknown") }
        let tenant = (body["tenant_id"] as? String).flatMap(UUID.init(uuidString:))
        let user = try req.requireAuth().user
        let location = try await OAuth.decide(id, user: user.id, session: try req.requireAuth().sessionID, isOperator: user.isOperator, approve: approve, scopes: body["scopes"] as? [String], tenant: tenant,
                                              issuer: try OAuth.issuer(req), registry: req.application.hubModules, requestID: req.requestId, on: req.db)
        return try jsonResponse(["redirect_to": location])
    }
    session.get("grants") { req async throws -> Response in
        try jsonResponse(["items": try await OAuth.grants(user: try req.requireAuth().user.id, on: req.db)])
    }
    session.patch("grants", ":id") { req async throws -> Response in
        guard let id = req.parameters.get("id", as: UUID.self) else { throw HubError(.notFound, "not_found") }
        guard let buffer = req.body.data, let body = StrictJSON.object(Data(buffer: buffer)) else { throw HubError.invalid("body") }
        for key in body.keys where key != "withdraw_scopes" { throw HubError.invalid(key, "unknown") }
        guard let scopes = body["withdraw_scopes"] as? [String], (1...64).contains(scopes.count) else { throw HubError.invalid("withdraw_scopes") }
        guard let left = try await OAuth.withdraw(scopes, from: id, user: try req.requireAuth().user.id, requestID: req.requestId, on: req.db) else {
            throw HubError(.notFound, "not_found")
        }
        return try jsonResponse(["scopes": left])
    }
    session.delete("grants", ":id") { req async throws -> Response in
        guard let id = req.parameters.get("id", as: UUID.self), try await OAuth.revokeGrant(id, user: try req.requireAuth().user.id, requestID: req.requestId, on: req.db) else {
            throw HubError(.notFound, "not_found")
        }
        return Response(status: .noContent)
    }
}
