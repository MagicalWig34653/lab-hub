import Vapor
import Fluent
import SQLKit
import Crypto
import Foundation

/// Einstellungen der Anmeldung (aus `HubConfig`; Zeiten in Sekunden). Tests dürfen Werte nach `configure` überschreiben.
public struct AuthSettings: Sendable {
    public var rpID: String
    /// Anzeigename im Passkey-Dialog (WP-ST6). Die Bindung der Passkeys hängt nur an `rpID`.
    public var rpName = "LAB hub"
    public var origin: String
    public var setupToken: String?
    public var sessionTTL = 30 * 24 * 3600
    public var recoverySessionTTL = 1800
    public var invitationTTL = 7 * 24 * 3600
    /// Company invitations one person may send per hour.
    public var invitationLimit = 30
    public var rateLimitMax = 20
    public var rateLimitWindow = 60
    /// WP-H6: Proxys, denen `X-Forwarded-For` geglaubt wird (Standard: keine).
    public var trustedProxies: TrustedProxies = .none
    public var secureCookies: Bool { origin.hasPrefix("https://") }

    /// `nil`, wenn weder `PUBLIC_URL` noch `WEBAUTHN_RP_ID` eine Herkunft ergeben (Auth-Routen antworten dann mit 503).
    public static func from(_ c: HubConfig) -> AuthSettings? {
        guard let publicURL = c.publicURL, let url = URL(string: publicURL), let scheme = url.scheme, let host = url.host else { return nil }
        let origin = "\(scheme)://\(host)" + (url.port.map { ":\($0)" } ?? "")
        var s = AuthSettings(rpID: c.webAuthnRPID ?? host, origin: origin)
        s.setupToken = c.setupToken
        s.trustedProxies = c.trustedProxies
        return s
    }
}

package enum SessionKind: String, Sendable { case normal, recovery }

package struct AuthUser: Sendable {
    package let id: UUID
    let handle: String
    let displayName: String
    let isOperator: Bool
    /// May found an own company while belonging to none (card 093FA4B6); tokens never found one.
    var mayCreateCompany = false
}

package struct AuthContext: Sendable {
    let sessionID: UUID
    package let user: AuthUser
    package let kind: SessionKind
    let expiresAt: Date
    let token: String
    let viaCookie: Bool
}

enum AuthSecrets {
    static func token(bytes: Int = 32) -> String { Data((0..<bytes).map { _ in UInt8.random(in: 0...255) }).base64URL }
    static func hash(_ s: String) -> String { SHA256.hash(data: Data(s.utf8)).hexString }
    /// Zeitkonstanter Vergleich.
    static func equal(_ a: String, _ b: String) -> Bool {
        let x = Array(a.utf8), y = Array(b.utf8)
        guard x.count == y.count else { return false }
        return zip(x, y).reduce(0) { $0 | ($1.0 ^ $1.1) } == 0
    }
    static func csrf(_ token: String) -> String { hash("csrf:" + token) }

    static let recoveryAlphabet = Array("ABCDEFGHJKLMNPQRSTUVWXYZ23456789")
    /// `XXXXX-XXXXX-XXXXX` (75 Bit).
    static func recoveryCode() -> String {
        (0..<3).map { _ in String((0..<5).map { _ in recoveryAlphabet.randomElement()! }) }.joined(separator: "-")
    }
    static func recoveryHash(user: UUID, code: String) -> String {
        let normalized = code.uppercased().filter { recoveryAlphabet.contains($0) }
        return hash("recovery:\(user.uuidString):\(normalized)")
    }
}

extension Application {
    private struct SettingsKey: StorageKey { typealias Value = AuthSettings }
    private struct PasskeyKey: StorageKey { typealias Value = any PasskeyService }
    public var authSettings: AuthSettings? {
        get { storage[SettingsKey.self] }
        set { storage[SettingsKey.self] = newValue }
    }
    /// Austauschbar (Tests, Alternativbibliothek); Standard: `WebAuthnPasskeyService` aus den Einstellungen.
    public var passkeyService: (any PasskeyService)? {
        get { storage[PasskeyKey.self] }
        set { storage[PasskeyKey.self] = newValue }
    }

    func authService() throws -> AuthService {
        guard let s = authSettings else { throw HubError(.serviceUnavailable, "service_unavailable") }
        return AuthService(settings: s, passkeys: passkeyService ?? WebAuthnPasskeyService(rpID: s.rpID, rpName: s.rpName, origin: s.origin))
    }
}

/// Datenbank-Transaktion mit SQL-Zugriff.
/// A request that hands out a new access waits here for a running block or sign-out and then asks again: the session was checked
/// before the transaction. Two statements, because the second one has to see what the other transaction committed.
func holdSession(_ session: UUID, of user: UUID, on s: any SQLDatabase) async throws {
    guard try await s.raw("SELECT 1 AS x FROM users WHERE id = \(bind: user) AND disabled_at IS NULL FOR SHARE").first() != nil,
          try await s.raw("SELECT 1 AS x FROM sessions WHERE id = \(bind: session) AND user_id = \(bind: user) AND revoked_at IS NULL").first() != nil
    else { throw HubError(.unauthorized, "unauthorized") }
}

func inTransaction<T: Sendable>(_ db: any Database, _ body: @escaping @Sendable (any SQLDatabase) async throws -> T) async throws -> T {
    try await db.transaction { tx in try await body(try sql(tx)) }
}

/// Rate-Limit in der Datenbank (instanzübergreifend, Zeit aus DB-`now()`). Ein Advisory-Lock je Schlüssel macht die Prüfung exakt.
struct RateLimiter: Sendable {
    /// No limit may look back further: older events are removed by `TableRetention`.
    static let longestWindowSeconds = 3600
    let max: Int
    let windowSeconds: Int

    init(max: Int, windowSeconds: Int) {
        precondition(windowSeconds <= Self.longestWindowSeconds, "rate limit window too long")
        self.max = max; self.windowSeconds = windowSeconds
    }

    /// `true`, wenn der Schlüssel sein Limit schon erreicht hat (ohne zu zählen).
    func isLimited(_ key: String, on db: any Database) async throws -> Bool {
        let row = try await sql(db).raw("""
            SELECT count(*)::bigint AS n FROM rate_limit_events WHERE key = \(bind: key) AND occurred_at >= now() - (\(bind: windowSeconds)::bigint * interval '1 second')
            """).first()
        return try (row?.decode(column: "n", as: Int64.self) ?? 0) >= Int64(max)
    }

    /// `true`, wenn der Aufruf zählt und erlaubt ist; `false`, wenn das Limit erreicht ist.
    func hit(_ key: String, on db: any Database) async throws -> Bool {
        let max = self.max, window = self.windowSeconds
        return try await inTransaction(db) { s in
            try await s.raw("SELECT pg_advisory_xact_lock(hashtextextended(\(bind: key), 0))").run()
            try await s.raw("DELETE FROM rate_limit_events WHERE key = \(bind: key) AND occurred_at < now() - (\(bind: window)::bigint * interval '1 second')").run()
            let row = try await s.raw("SELECT count(*)::bigint AS n FROM rate_limit_events WHERE key = \(bind: key)").first()
            let n = try row?.decode(column: "n", as: Int64.self) ?? 0
            guard n < Int64(max) else { return false }
            try await s.raw("INSERT INTO rate_limit_events (key) VALUES (\(bind: key))").run()
            return true
        }
    }
}

/// Zählt Anfragen an die Anmeldungs-Routen je Client-Adresse. `X-Forwarded-For` zählt nur von vertrauten Proxys (`TRUSTED_PROXIES`, WP-H6), sonst die Verbindungsadresse.
struct AuthRateLimitMiddleware: AsyncMiddleware {
    func respond(to request: Request, chainingTo next: any AsyncResponder) async throws -> Response {
        let service = try request.application.authService()
        let client = request.clientAddress
        let limiter = RateLimiter(max: service.settings.rateLimitMax, windowSeconds: service.settings.rateLimitWindow)
        guard try await limiter.hit("auth:" + AuthSecrets.hash(client), on: request.db) else {
            throw HubError(.tooManyRequests, "too_many_requests", headers: ["Retry-After": String(service.settings.rateLimitWindow)])
        }
        return try await next.respond(to: request)
    }
}

struct AuthContextKey: StorageKey { typealias Value = AuthContext }

extension Request {
    var authContext: AuthContext? { storage[AuthContextKey.self] }
    package func requireAuth() throws -> AuthContext {
        guard let c = authContext else { throw HubError(.unauthorized, "unauthorized") }
        return c
    }
}

let sessionCookieName = "lh_session"

/// Liest Sitzungstoken (Bearer oder Cookie) und prüft ihn gegen die Datenbank (jede Instanz, kein Cache: Widerruf wirkt sofort).
/// Cookie-Sitzungen brauchen bei schreibenden Methoden den Header `X-CSRF-Token`.
struct SessionMiddleware: AsyncMiddleware {
    func respond(to request: Request, chainingTo next: any AsyncResponder) async throws -> Response {
        var token: String?, viaCookie = false
        if let bearer = request.headers.bearerAuthorization?.token { token = bearer }
        else if let cookie = request.cookies[sessionCookieName]?.string { token = cookie; viaCookie = true }
        if let token, token.utf8.count == 43 {
            let service = try request.application.authService()
            if let context = try await service.authenticate(token, viaCookie: viaCookie, on: request.db) {
                if viaCookie, ![.GET, .HEAD, .OPTIONS].contains(request.method) {
                    guard let header = request.headers.first(name: "X-CSRF-Token"), AuthSecrets.equal(header, AuthSecrets.csrf(token)) else {
                        throw HubError(.forbidden, "csrf_invalid")
                    }
                }
                request.storage[AuthContextKey.self] = context
            }
        }
        return try await next.respond(to: request)
    }
}

/// Verlangt eine gültige Sitzung. Notfall-Sitzungen (Recovery-Code) sind standardmäßig ausgeschlossen (Default-Deny).
struct RequireSession: AsyncMiddleware {
    var allowRecovery = false
    var `operator` = false
    func respond(to request: Request, chainingTo next: any AsyncResponder) async throws -> Response {
        let c = try request.requireAuth()
        if c.kind == .recovery, !allowRecovery { throw HubError(.forbidden, "recovery_session_restricted") }
        if `operator`, !c.user.isOperator { throw HubError(.forbidden, "forbidden") }
        return try await next.respond(to: request)
    }
}
