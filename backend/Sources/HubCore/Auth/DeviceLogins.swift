import Vapor
import Fluent
import SQLKit
import Crypto
import Foundation

// WP-AB1 Geräteanmeldung für Modul-Apps (ROADMAP Phase 10, Konzept der App „docs“ Abschnitt 6; RFC 8252/7636 sinngemäß):
// 1. Die App öffnet die PWA-Seite `/app-login` im System-Browser (Parameter: Modul, PKCE-Challenge S256, Rückleitungsadresse, state, Gerätename).
// 2. Der angemeldete Nutzer wählt den Mandanten und bestätigt; die PWA holt mit seiner Sitzung einen Einmalcode (`POST /auth/device-codes`,
//    gültig 120 s, nur der Hash wird gespeichert) und leitet an die App zurück.
// 3. Die App tauscht Code, Verifier und Rückleitungsadresse gegen ein Gerätetoken (`POST /auth/device-tokens`, ohne Sitzung, rate-limitiert).
//    Jeder Code gilt für genau einen Versuch: der Verbrauch ist ein einzelnes UPDATE (`used_at IS NULL`), daher gewinnt bei gleichzeitigen
//    Versuchen über mehrere Instanzen genau einer; ein falscher Verifier verbraucht den Code ebenfalls.
// 4. Das Gerätetoken (Präfix `lhd_`, 47 Zeichen) gilt nur auf den Modulrouten seines Moduls im gebundenen Mandanten, mit den Rechten der
//    aktuellen Rolle des Inhabers. Es ist keine Sitzung: Kern-, Verwaltungs- und Token-Routen weisen es ab. Prüfung bei jeder Nutzung gegen
//    die Datenbank (kein Cache), Widerruf wirkt sofort auf allen Instanzen.

struct CreateDeviceLogins: AsyncMigration {
    let name = "024_device_logins"
    func prepare(on db: any Database) async throws {
        try await run(db, [
            """
            CREATE TABLE device_auth_codes (id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
              code_hash text NOT NULL UNIQUE CHECK (code_hash ~ '^[0-9a-f]{64}$'),
              user_id uuid NOT NULL REFERENCES users (id), tenant_id uuid NOT NULL REFERENCES tenants (id),
              module text NOT NULL CHECK (module ~ '^[a-z][a-z0-9]{0,31}$'),
              device_name text NOT NULL CHECK (char_length(device_name) BETWEEN 1 AND 80),
              code_challenge text NOT NULL CHECK (code_challenge ~ '^[A-Za-z0-9_-]{43}$'),
              redirect_uri text NOT NULL CHECK (char_length(redirect_uri) BETWEEN 1 AND 300),
              expires_at timestamptz NOT NULL, used_at timestamptz, created_at timestamptz NOT NULL DEFAULT now())
            """,
            "CREATE INDEX device_auth_codes_expiry ON device_auth_codes (expires_at)",
            """
            CREATE TABLE device_tokens (id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
              user_id uuid NOT NULL REFERENCES users (id), tenant_id uuid NOT NULL REFERENCES tenants (id),
              module text NOT NULL CHECK (module ~ '^[a-z][a-z0-9]{0,31}$'),
              device_name text NOT NULL CHECK (char_length(device_name) BETWEEN 1 AND 80),
              token_hash text NOT NULL UNIQUE CHECK (token_hash ~ '^[0-9a-f]{64}$'),
              code_id uuid NOT NULL UNIQUE REFERENCES device_auth_codes (id),
              expires_at timestamptz NOT NULL, revoked_at timestamptz, last_used_at timestamptz,
              created_at timestamptz NOT NULL DEFAULT now())
            """,
            "CREATE INDEX device_tokens_user ON device_tokens (user_id, created_at)"])
    }
    func revert(on db: any Database) async throws { try await run(db, ["DROP TABLE device_tokens", "DROP TABLE device_auth_codes"]) }
}

/// Gerätetoken der laufenden Anfrage (gesetzt von `DeviceTokenMiddleware`).
package struct DeviceTokenContext: Sendable {
    package let id: UUID
    package let tenantID: UUID
    package let module: ModuleKey
    let deviceName: String
}

package struct DeviceTokenKey: StorageKey { package typealias Value = DeviceTokenContext }

enum DeviceLogins {
    static let prefix = "lhd_"
    static let codeSeconds = 120
    static let tokenDays = 365

    // MARK: Prüfungen

    /// Rückleitung an die App: privates Schema in umgekehrter Domain-Schreibweise (mindestens ein Punkt, RFC 8252 7.1) oder
    /// Loopback-HTTP mit IP-Literal (RFC 8252 7.3). Ohne Fragment, ohne Zugangsdaten, höchstens 300 Zeichen.
    static func validRedirect(_ raw: String) -> Bool {
        guard (1...300).contains(raw.utf8.count), !raw.contains("#"), let c = URLComponents(string: raw), let scheme = c.scheme,
              c.user == nil, c.password == nil else { return false }
        if scheme == "http" {
            guard let host = c.host, ["127.0.0.1", "::1", "[::1]"].contains(host) else { return false }
            return true
        }
        return scheme.range(of: "^[a-z][a-z0-9+-]*(\\.[a-z0-9+-]+)+$", options: .regularExpression) != nil
    }

    static func validChallenge(_ s: String) -> Bool { s.range(of: "^[A-Za-z0-9_-]{43}$", options: .regularExpression) != nil }
    /// RFC 7636 4.1: 43 bis 128 Zeichen aus `[A-Za-z0-9._~-]`.
    static func validVerifier(_ s: String) -> Bool { s.range(of: "^[A-Za-z0-9._~-]{43,128}$", options: .regularExpression) != nil }
    static func challenge(for verifier: String) -> String { Data(SHA256.hash(data: Data(verifier.utf8))).base64URL }

    private static func cleanName(_ raw: Any?) -> String? {
        guard let name = (raw as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), (1...80).contains(name.count),
              !name.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else { return nil }
        return name
    }

    // MARK: Einmalcode

    struct Code { let code: String; let expiresAt: Date; let redirectTo: String }

    /// Stellt mit der Sitzung des Nutzers einen Einmalcode aus. Reihenfolge der Fehler: Eingaben 422, kein Mitglied 404 `not_found`,
    /// Modul im Mandanten nicht wirksam 404 `module_disabled`.
    static func createCode(user: UUID, session: UUID, body: [String: Any], registry: ModuleRegistry, requestID: String, on db: any Database) async throws -> Code {
        let allowed = ["module", "tenant_id", "code_challenge", "code_challenge_method", "redirect_uri", "device_name", "state"]
        for key in body.keys.sorted() where !allowed.contains(key) { throw HubError.invalid(key, "unknown") }
        guard let module = body["module"] as? String, registry.module(module) != nil else { throw HubError.invalid("module") }
        guard let tenant = (body["tenant_id"] as? String).flatMap(UUID.init(uuidString:)) else { throw HubError.invalid("tenant_id") }
        guard let challenge = body["code_challenge"] as? String, validChallenge(challenge) else { throw HubError.invalid("code_challenge") }
        guard body["code_challenge_method"] as? String == "S256" else { throw HubError.invalid("code_challenge_method") }
        guard let redirect = body["redirect_uri"] as? String, validRedirect(redirect), var target = URLComponents(string: redirect) else {
            throw HubError.invalid("redirect_uri")
        }
        guard let deviceName = cleanName(body["device_name"]) else { throw HubError.invalid("device_name") }
        var state: String?
        if let raw = body["state"], !(raw is NSNull) {
            guard let s = raw as? String, s.range(of: "^[A-Za-z0-9._~-]{1,200}$", options: .regularExpression) != nil else { throw HubError.invalid("state") }
            state = s
        }
        let s = try sql(db)
        guard try await TenancyService.role(of: user, in: tenant, on: s) != nil else { throw HubError(.notFound, "not_found") }
        guard try await ModuleService.statuses(registry, tenant: tenant, on: s).first(where: { $0.key == module })?.effective == true else {
            throw HubError(.notFound, "module_disabled")
        }
        let code = AuthSecrets.token()
        let expiresAt: Date = try await inTransaction(db) { s in
            try await holdSession(session, of: user, on: s)
            // Aufräumen: alte, nie eingelöste Codes (eingelöste bleiben als Herkunft ihres Tokens).
            try await s.raw("""
                DELETE FROM device_auth_codes c WHERE c.expires_at < now() - interval '1 day'
                  AND NOT EXISTS (SELECT 1 FROM device_tokens d WHERE d.code_id = c.id)
                """).run()
            guard let row = try await s.raw("""
                INSERT INTO device_auth_codes (code_hash, user_id, tenant_id, module, device_name, code_challenge, redirect_uri, expires_at)
                VALUES (\(bind: AuthSecrets.hash(code)), \(bind: user), \(bind: tenant), \(bind: module), \(bind: deviceName), \(bind: challenge), \(bind: redirect),
                        now() + (\(bind: codeSeconds)::bigint * interval '1 second'))
                RETURNING id, expires_at
                """).first() else { throw Abort(.internalServerError) }
            try await AuditLog.record(AuditEvent(action: "auth.device_code.created", actor: user, tenant: tenant, subjectType: "device_code",
                                                 subjectID: try row.decode(column: "id", as: UUID.self).uuidString, meta: ["module": .safe(module)],
                                                 requestID: requestID), on: s)
            return try row.decode(column: "expires_at", as: Date.self)
        }
        target.queryItems = (target.queryItems ?? []) + [URLQueryItem(name: "code", value: code)] + (state.map { [URLQueryItem(name: "state", value: $0)] } ?? [])
        guard let redirectTo = target.string else { throw HubError.invalid("redirect_uri") }
        return Code(code: code, expiresAt: expiresAt, redirectTo: redirectTo)
    }

    // MARK: Tausch gegen das Gerätetoken

    struct Issued { let id: UUID; let token: String; let module: String; let tenantID: UUID; let deviceName: String; let expiresAt: Date }

    private enum Outcome { case issued(Issued), rejected }

    /// Ein Versuch je Code. Unbekannt, verbraucht, abgelaufen, falscher Verifier oder andere Rückleitungsadresse: 400 `invalid_grant`.
    static func exchange(body: [String: Any], requestID: String, on db: any Database) async throws -> Issued {
        for key in body.keys.sorted() where !["code", "code_verifier", "redirect_uri"].contains(key) { throw HubError.invalid(key, "unknown") }
        guard let code = body["code"] as? String, (1...100).contains(code.utf8.count) else { throw HubError.invalid("code") }
        guard let verifier = body["code_verifier"] as? String else { throw HubError.invalid("code_verifier") }
        guard let redirect = body["redirect_uri"] as? String else { throw HubError.invalid("redirect_uri") }
        let outcome: Outcome = try await inTransaction(db) { s in
            // Verbrauch zuerst und unbedingt: ein abgefangener Code lässt sich nicht durch Raten des Verifiers ausprobieren.
            guard let row = try await s.raw("""
                UPDATE device_auth_codes SET used_at = now() WHERE code_hash = \(bind: AuthSecrets.hash(code)) AND used_at IS NULL
                RETURNING id, user_id, tenant_id, module, device_name, code_challenge, redirect_uri, expires_at > now() AS live
                """).first() else {
                if let used = try await s.raw("SELECT id, tenant_id FROM device_auth_codes WHERE code_hash = \(bind: AuthSecrets.hash(code))").first() {
                    try await AuditLog.record(AuditEvent(action: "auth.device_code.rejected", tenant: try used.decode(column: "tenant_id", as: UUID.self),
                                                         subjectType: "device_code", subjectID: try used.decode(column: "id", as: UUID.self).uuidString,
                                                         meta: ["reason": .token("reused")], requestID: requestID), on: s)
                }
                return .rejected
            }
            let codeID = try row.decode(column: "id", as: UUID.self), user = try row.decode(column: "user_id", as: UUID.self)
            let tenant = try row.decode(column: "tenant_id", as: UUID.self)
            let live = try row.decode(column: "live", as: Bool.self), stored = try row.decode(column: "code_challenge", as: String.self)
            let storedRedirect = try row.decode(column: "redirect_uri", as: String.self)
            let reason: String? = if !live { "expired" }
                else if !validVerifier(verifier) || !AuthSecrets.equal(challenge(for: verifier), stored) { "verifier" }
                else if !AuthSecrets.equal(redirect, storedRedirect) { "redirect_uri" }
                else { nil }
            if let reason {
                try await AuditLog.record(AuditEvent(action: "auth.device_code.rejected", actor: user, tenant: tenant, subjectType: "device_code",
                                                     subjectID: codeID.uuidString, meta: ["reason": .token(reason)], requestID: requestID), on: s)
                return .rejected
            }
            let token = prefix + AuthSecrets.token()
            let module = try row.decode(column: "module", as: String.self), deviceName = try row.decode(column: "device_name", as: String.self)
            guard let inserted = try await s.raw("""
                INSERT INTO device_tokens (user_id, tenant_id, module, device_name, token_hash, code_id, expires_at)
                SELECT \(bind: user), \(bind: tenant), \(bind: module), \(bind: deviceName), \(bind: AuthSecrets.hash(token)), \(bind: codeID),
                       now() + (\(bind: tokenDays)::bigint * interval '1 day')
                FROM users u WHERE u.id = \(bind: user) AND u.disabled_at IS NULL
                RETURNING id, expires_at
                """).first() else { return .rejected }
            let id = try inserted.decode(column: "id", as: UUID.self)
            try await AuditLog.record(AuditEvent(action: "auth.device_token.created", actor: user, tenant: tenant, subjectType: "device_token",
                                                 subjectID: id.uuidString, meta: ["module": .safe(module)], requestID: requestID), on: s)
            return .issued(Issued(id: id, token: token, module: module, tenantID: tenant, deviceName: deviceName,
                                  expiresAt: try inserted.decode(column: "expires_at", as: Date.self)))
        }
        guard case .issued(let issued) = outcome else { throw HubError(.badRequest, "invalid_grant") }
        return issued
    }

    // MARK: Nutzung, Liste, Widerruf

    /// Prüft das Token gegen die Datenbank (jede Instanz, kein Cache). `nil` bei unbekannt, widerrufen, abgelaufen oder deaktiviertem Nutzer.
    static func authenticate(_ bearer: String, on db: any Database) async throws -> (AuthContext, DeviceTokenContext)? {
        guard bearer.hasPrefix(prefix), bearer.utf8.count == prefix.utf8.count + 43 else { return nil }
        let s = try sql(db)
        guard let row = try await s.raw("""
            SELECT d.id, d.tenant_id, d.module, d.device_name, d.expires_at, u.id AS user_id, u.handle, u.display_name
            FROM device_tokens d JOIN users u ON u.id = d.user_id
            WHERE d.token_hash = \(bind: AuthSecrets.hash(bearer)) AND d.revoked_at IS NULL AND d.expires_at > now() AND u.disabled_at IS NULL
            """).first() else { return nil }
        let id = try row.decode(column: "id", as: UUID.self)
        try await s.raw("UPDATE device_tokens SET last_used_at = now() WHERE id = \(bind: id) AND (last_used_at IS NULL OR last_used_at < now() - interval '60 seconds')").run()
        let user = AuthUser(id: try row.decode(column: "user_id", as: UUID.self), handle: try row.decode(column: "handle", as: String.self),
                            displayName: try row.decode(column: "display_name", as: String.self), isOperator: false)   // nie Betreiberrechte über ein Gerät
        let context = AuthContext(sessionID: id, user: user, kind: .normal, expiresAt: try row.decode(column: "expires_at", as: Date.self), token: "", viaCookie: false)
        return (context, DeviceTokenContext(id: id, tenantID: try row.decode(column: "tenant_id", as: UUID.self),
                                            module: try row.decode(column: "module", as: String.self), deviceName: try row.decode(column: "device_name", as: String.self)))
    }

    /// Aktive Geräte des Nutzers (nicht widerrufen, nicht abgelaufen), neueste zuerst; ohne Token-Klartext.
    static func list(user: UUID, on s: any SQLDatabase) async throws -> [[String: Any]] {
        try await s.raw("""
            SELECT d.id, d.device_name, d.module, d.tenant_id, t.name AS tenant_name, d.created_at, d.last_used_at, d.expires_at
            FROM device_tokens d JOIN tenants t ON t.id = d.tenant_id
            WHERE d.user_id = \(bind: user) AND d.revoked_at IS NULL AND d.expires_at > now()
            ORDER BY d.created_at DESC, d.id
            """).all().map { r in
            [
                "id": try r.decode(column: "id", as: UUID.self).uuidString, "device_name": try r.decode(column: "device_name", as: String.self),
                "module": try r.decode(column: "module", as: String.self), "tenant_id": try r.decode(column: "tenant_id", as: UUID.self).uuidString,
                "tenant_name": try r.decode(column: "tenant_name", as: String.self), "created_at": iso(try r.decode(column: "created_at", as: Date.self)),
                "last_used_at": try r.decode(column: "last_used_at", as: Date?.self).map(iso) as Any? ?? NSNull(),
                "expires_at": iso(try r.decode(column: "expires_at", as: Date.self))
            ]
        }
    }

    /// Widerruf; idempotent. Fremdes oder unbekanntes Gerät: `false` (404).
    static func revoke(_ id: UUID, user: UUID, requestID: String, on db: any Database) async throws -> Bool {
        try await inTransaction(db) { s in
            guard let row = try await s.raw("SELECT revoked_at, tenant_id FROM device_tokens WHERE id = \(bind: id) AND user_id = \(bind: user) FOR UPDATE").first() else { return false }
            if try row.decode(column: "revoked_at", as: Date?.self) == nil {
                try await s.raw("UPDATE device_tokens SET revoked_at = now() WHERE id = \(bind: id)").run()
                try await AuditLog.record(AuditEvent(action: "auth.device_token.revoked", actor: user, tenant: try row.decode(column: "tenant_id", as: UUID.self),
                                                     subjectType: "device_token", subjectID: id.uuidString, requestID: requestID), on: s)
            }
            return true
        }
    }
}

/// Nimmt ein Gerätetoken an, wenn noch keine Sitzung erkannt ist. `module`: nur Tokens dieses Moduls (Modulrouten); `nil`: jedes Modul
/// (nur für `/auth/device-tokens/current`). Ein Token eines anderen Moduls bleibt unerkannt; `RequireSession` antwortet dann 401.
struct DeviceTokenMiddleware: AsyncMiddleware {
    let module: ModuleKey?
    func respond(to request: Request, chainingTo next: any AsyncResponder) async throws -> Response {
        if request.authContext == nil, let bearer = request.headers.bearerAuthorization?.token, bearer.hasPrefix(DeviceLogins.prefix),
           let (context, device) = try await DeviceLogins.authenticate(bearer, on: request.db), module == nil || device.module == module {
            request.storage[AuthContextKey.self] = context
            request.storage[DeviceTokenKey.self] = device
        }
        return try await next.respond(to: request)
    }
}

package func registerDeviceLoginRoutes(_ app: Application) {
    let v1 = app.grouped("api", "v1")
    // Einmalcode und Geräteliste: nur Sitzungen (keine Notfall-Sitzung, kein Token).
    let session = v1.grouped(SessionMiddleware()).grouped(RequireSession()).grouped("auth")
    session.post("device-codes") { req async throws -> Response in
        guard let buffer = req.body.data, let body = StrictJSON.object(Data(buffer: buffer)) else { throw HubError.invalid("body") }
        let code = try await DeviceLogins.createCode(user: try req.requireAuth().user.id, session: try req.requireAuth().sessionID, body: body, registry: req.application.hubModules,
                                                     requestID: req.requestId, on: req.db)
        return try jsonResponse(["code": code.code, "expires_at": iso(code.expiresAt), "redirect_to": code.redirectTo], status: .created)
    }
    session.get("devices") { req async throws -> Response in
        try jsonResponse(["items": try await DeviceLogins.list(user: try req.requireAuth().user.id, on: try sql(req.db))])
    }
    session.delete("devices", ":device") { req async throws -> Response in
        guard let id = req.parameters.get("device", as: UUID.self),
              try await DeviceLogins.revoke(id, user: try req.requireAuth().user.id, requestID: req.requestId, on: req.db) else { throw HubError(.notFound, "not_found") }
        return Response(status: .noContent)
    }
    // Tausch: ohne Sitzung, rate-limitiert wie die übrigen öffentlichen Anmelderouten.
    v1.grouped("auth").grouped(AuthRateLimitMiddleware()).post("device-tokens") { req async throws -> Response in
        guard let buffer = req.body.data, let body = StrictJSON.object(Data(buffer: buffer)) else { throw HubError.invalid("body") }
        let issued = try await DeviceLogins.exchange(body: body, requestID: req.requestId, on: req.db)
        return try jsonResponse(["id": issued.id.uuidString, "token": issued.token, "module": issued.module, "tenant_id": issued.tenantID.uuidString,
                                 "device_name": issued.deviceName, "expires_at": iso(issued.expiresAt)], status: .created)
    }
    // Die App selbst: eigenes Token lesen und abmelden (nur Gerätetoken).
    let current = v1.grouped("auth", "device-tokens", "current").grouped(DeviceTokenMiddleware(module: nil))
    current.get { req async throws -> Response in
        guard let device = req.storage[DeviceTokenKey.self], let auth = req.authContext else { throw HubError(.unauthorized, "unauthorized") }
        return try jsonResponse(["id": device.id.uuidString, "module": device.module, "tenant_id": device.tenantID.uuidString, "device_name": device.deviceName,
                                 "expires_at": iso(auth.expiresAt),
                                 "user": ["id": auth.user.id.uuidString, "handle": auth.user.handle, "display_name": auth.user.displayName]])
    }
    current.delete { req async throws -> Response in
        guard let device = req.storage[DeviceTokenKey.self], let auth = req.authContext else { throw HubError(.unauthorized, "unauthorized") }
        _ = try await DeviceLogins.revoke(device.id, user: auth.user.id, requestID: req.requestId, on: req.db)
        return Response(status: .noContent)
    }
}
