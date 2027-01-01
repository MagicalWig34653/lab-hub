import Fluent
import Foundation
import SQLKit
import Vapor

// Card 093FA4B6: accounts independent of companies. The operator adds, renames, signs out, blocks and deletes accounts and
// hands out one-time links; of companies the operator learns only their number per account.

/// Expand-only. An account may exist before its first sign-in (`handle` is empty until then). An invitation with `user_id`
/// belongs to that account: without a tenant it is the account's own sign-in link, with a tenant an invitation into the company.
struct CreateUserManagement: AsyncMigration {
    let name = "032_user_management"
    func prepare(on db: any Database) async throws {
        try await run(db, [
            "ALTER TABLE users ALTER COLUMN handle DROP NOT NULL",
            "ALTER TABLE users ADD COLUMN may_create_company boolean NOT NULL DEFAULT true, ADD COLUMN deleted_at timestamptz",
            "ALTER TABLE invitations ADD COLUMN user_id uuid REFERENCES users (id), ADD COLUMN handle text, ADD COLUMN declined_at timestamptz",
            "CREATE INDEX invitations_user ON invitations (user_id) WHERE used_at IS NULL AND user_id IS NOT NULL",
            "CREATE INDEX invitations_tenant ON invitations (tenant_id) WHERE used_at IS NULL",
            "CREATE INDEX audit_log_account ON audit_log (subject_id, id) WHERE subject_type = 'user'"])
    }
    /// Accounts that never signed in cannot exist in the older schema; their links go with them.
    func revert(on db: any Database) async throws {
        try await run(db, [
            "DROP INDEX audit_log_account",
            "DELETE FROM invitations WHERE user_id IS NOT NULL AND tenant_id IS NULL",
            "ALTER TABLE invitations DROP COLUMN user_id, DROP COLUMN handle, DROP COLUMN declined_at",
            "DROP INDEX invitations_tenant",
            "DELETE FROM users WHERE handle IS NULL",
            "ALTER TABLE users DROP COLUMN may_create_company, DROP COLUMN deleted_at",
            "ALTER TABLE users ALTER COLUMN handle SET NOT NULL"])
    }
}

enum UserState: String, Codable { case active, disabled, pending }

struct ManagedUser: Content {
    let id: String
    let display_name: String
    /// Missing until the person has set up the sign-in.
    let handle: String?
    let state: UserState
    let is_operator: Bool
    let may_create_company: Bool
    let company_count: Int
    let last_seen_at: String?
    /// Whether a browser session or an app of the person is still valid; the last activity alone does not tell.
    let signed_in: Bool
    /// Set while a one-time link is still open.
    let link_expires_at: String?
    let created_at: String
}

/// The one place that shows the token of an account link.
struct AccountLinkResponse: Content {
    let id, token, expires_at: String
    let link: String?
    init(user: UUID, _ i: AuthService.CreatedInvitation, origin: String) {
        id = user.uuidString; token = i.token; expires_at = iso(i.expiresAt)
        link = origin.isEmpty ? nil : "\(origin)/invite/\(i.token)"
    }
}

struct UserChanges: Sendable {
    var displayName: String?
    var mayCreateCompany: Bool?
    var disabled: Bool?
    var isOperator: Bool?

    /// Only known keys with the right type, and at least one.
    static func parse(_ body: [String: Any]) throws -> UserChanges {
        let known: Set = ["display_name", "may_create_company", "disabled", "is_operator"]
        for key in body.keys.sorted() where !known.contains(key) { throw HubError.invalid(key, "unknown") }
        guard !body.isEmpty else { throw HubError.invalid("body") }
        func flag(_ key: String) throws -> Bool? {
            guard let raw = body[key] else { return nil }
            guard let value = raw as? Bool else { throw HubError.invalid(key) }
            return value
        }
        return UserChanges(displayName: body["display_name"] == nil ? nil : try UserManagement.name(body["display_name"]),
                           mayCreateCompany: try flag("may_create_company"), disabled: try flag("disabled"), isOperator: try flag("is_operator"))
    }
}

enum UserManagement {
    /// Serializes all changes to accounts, so that two operators cannot remove each other at the same moment.
    private static let lock: Int64 = 0x4C41_4248_5553_52

    private struct Target: Sendable { let id: UUID; let name: String; let mayCreateCompany: Bool; let pending, disabled, isOperator: Bool }

    static func name(_ raw: Any?) throws -> String {
        guard let name = (raw as? String).flatMap(TenancyService.cleanName) else { throw HubError.invalid("display_name") }
        return name
    }

    // MARK: Reading

    static func list(only id: UUID? = nil, on s: any SQLDatabase) async throws -> [ManagedUser] {
        try await s.raw("""
            SELECT u.id, u.display_name, u.handle, u.is_operator, u.may_create_company, u.disabled_at IS NOT NULL AS disabled, u.created_at,
              (SELECT count(*)::bigint FROM memberships m JOIN tenants t ON t.id = m.tenant_id WHERE m.user_id = u.id AND t.disabled_at IS NULL) AS companies,
              (SELECT max(s.last_seen_at) FROM sessions s WHERE s.user_id = u.id) AS seen,
              (EXISTS (SELECT 1 FROM sessions s WHERE s.user_id = u.id AND s.revoked_at IS NULL AND s.expires_at > now())
                OR EXISTS (SELECT 1 FROM device_tokens d WHERE d.user_id = u.id AND d.revoked_at IS NULL AND d.expires_at > now())) AS signed_in,
              (SELECT max(i.expires_at) FROM invitations i WHERE i.user_id = u.id AND i.tenant_id IS NULL AND i.used_at IS NULL AND i.expires_at > now()) AS link
            FROM users u WHERE u.deleted_at IS NULL AND (\(bind: id)::uuid IS NULL OR u.id = \(bind: id)::uuid)
            ORDER BY lower(u.display_name), u.id
            """).all().map { r in
            let handle = try r.decode(column: "handle", as: String?.self)
            let state: UserState = try r.decode(column: "disabled", as: Bool.self) ? .disabled : handle == nil ? .pending : .active
            return ManagedUser(id: try r.decode(column: "id", as: UUID.self).uuidString, display_name: try r.decode(column: "display_name", as: String.self), handle: handle,
                               state: state, is_operator: try r.decode(column: "is_operator", as: Bool.self),
                               may_create_company: try r.decode(column: "may_create_company", as: Bool.self),
                               company_count: Int(try r.decode(column: "companies", as: Int64.self)),
                               last_seen_at: try r.decode(column: "seen", as: Date?.self).map(iso), signed_in: try r.decode(column: "signed_in", as: Bool.self),
                               link_expires_at: try r.decode(column: "link", as: Date?.self).map(iso),
                               created_at: iso(try r.decode(column: "created_at", as: Date.self)))
        }
    }

    private static func one(_ id: UUID, on s: any SQLDatabase) async throws -> ManagedUser {
        guard let user = try await list(only: id, on: s).first else { throw HubError(.notFound, "not_found") }
        return user
    }

    /// What the operator did to the own account, newest first. At most five of a kind, so that nothing pushes a sign-in link out of view.
    static func events(of user: UUID, on s: any SQLDatabase) async throws -> [[String: Any]] {
        try await s.raw("""
            SELECT action, at FROM (SELECT id, action, at, row_number() OVER (PARTITION BY action ORDER BY id DESC) AS n FROM audit_log WHERE subject_type = 'user' AND subject_id = \(bind: user.uuidString) AND action LIKE 'user.%'
              AND action <> 'user.created') e WHERE n <= 5 ORDER BY id DESC LIMIT 50
            """).all().map { ["action": try $0.decode(column: "action", as: String.self), "at": iso(try $0.decode(column: "at", as: Date.self))] }
    }

    // MARK: Changing

    /// Locks in the order of the membership changes (companies, then the account) and checks the operator again inside the lock.
    private static func change<T: Sendable>(_ id: UUID, by actor: UUID, on db: any Database, _ body: @escaping @Sendable (any SQLDatabase, Target) async throws -> T) async throws -> T {
        try await inTransaction(db) { s in
            try await s.raw("SELECT pg_advisory_xact_lock(\(bind: lock))").run()
            guard try await isInstanceOperator(actor, on: s) else { throw HubError(.forbidden, "forbidden") }
            let locked = try await s.raw("SELECT id FROM tenants WHERE id IN (SELECT tenant_id FROM memberships WHERE user_id = \(bind: id)) ORDER BY id FOR UPDATE").all()
                .map { try $0.decode(column: "id", as: UUID.self) }
            guard let row = try await s.raw("""
                SELECT display_name, may_create_company, handle IS NULL AS pending, disabled_at IS NOT NULL AS disabled, is_operator FROM users WHERE id = \(bind: id) AND deleted_at IS NULL FOR UPDATE
                """).first() else { throw HubError(.notFound, "not_found") }
            // Joined another company in between: its last owner would be counted without its lock. Trying again is enough.
            guard try await s.raw("SELECT 1 AS x FROM memberships WHERE user_id = \(bind: id) AND NOT (tenant_id = ANY (\(bind: locked)::uuid[])) LIMIT 1").first() == nil
            else { throw HubError(.conflict, "conflict") }
            return try await body(s, Target(id: id, name: try row.decode(column: "display_name", as: String.self), mayCreateCompany: try row.decode(column: "may_create_company", as: Bool.self),
                                            pending: try row.decode(column: "pending", as: Bool.self), disabled: try row.decode(column: "disabled", as: Bool.self),
                                            isOperator: try row.decode(column: "is_operator", as: Bool.self)))
        }
    }

    private static func record(_ action: String, _ id: UUID, by actor: UUID, meta: [String: AuditValue] = [:], requestID: String, on s: any SQLDatabase) async throws {
        try await AuditLog.record(AuditEvent(action: action, actor: actor, subjectType: "user", subjectID: id.uuidString, meta: meta, requestID: requestID), on: s)
    }

    private static func requireAnotherOperator(than t: Target, actor: UUID, on s: any SQLDatabase) async throws {
        if t.isOperator, !t.disabled, try await s.raw("SELECT 1 AS x FROM users WHERE is_operator AND disabled_at IS NULL AND id <> \(bind: t.id) LIMIT 1").first() == nil {
            throw HubError(.conflict, "last_operator")
        }
        if t.id == actor { throw HubError(.conflict, "own_account") }
    }

    /// Refused while a company would be left without an owner who can sign in. `detail` names only companies the actor belongs to.
    private static func requireAnotherOwner(than t: Target, actor: UUID, on s: any SQLDatabase) async throws {
        let rows = try await s.raw("""
            SELECT t.name, EXISTS (SELECT 1 FROM memberships a WHERE a.tenant_id = t.id AND a.user_id = \(bind: actor)) AS visible
            FROM memberships m JOIN tenants t ON t.id = m.tenant_id
            WHERE m.user_id = \(bind: t.id) AND m.role = 'owner' AND t.disabled_at IS NULL AND NOT EXISTS (
              SELECT 1 FROM memberships o JOIN users u ON u.id = o.user_id
              WHERE o.tenant_id = t.id AND o.role = 'owner' AND o.user_id <> \(bind: t.id) AND u.disabled_at IS NULL)
            ORDER BY t.name
            """).all()
        guard !rows.isEmpty else { return }
        let names = try rows.filter { try $0.decode(column: "visible", as: Bool.self) }.map { try $0.decode(column: "name", as: String.self) }
        throw HubError(.conflict, "user_last_owner", detail: names.isEmpty ? nil : names.joined(separator: ", "))
    }

    /// Ends sessions and apps; with `tokens` also personal tokens and AI connections. Nothing of it comes back.
    private static func endAccess(_ id: UUID, tokens: Bool, on s: any SQLDatabase) async throws {
        var statements: [SQLQueryString] = [
            "UPDATE sessions SET revoked_at = now() WHERE user_id = \(bind: id) AND revoked_at IS NULL",
            "UPDATE device_auth_codes SET used_at = now() WHERE user_id = \(bind: id) AND used_at IS NULL",
            "UPDATE device_tokens SET revoked_at = now() WHERE user_id = \(bind: id) AND revoked_at IS NULL"]
        if tokens {
            statements += [
                "UPDATE api_tokens SET revoked_at = now() WHERE user_id = \(bind: id) AND revoked_at IS NULL",
                "UPDATE oauth_tokens SET revoked_at = now() WHERE revoked_at IS NULL AND grant_id IN (SELECT id FROM oauth_grants WHERE user_id = \(bind: id))",
                "UPDATE oauth_grants SET revoked_at = now() WHERE user_id = \(bind: id) AND revoked_at IS NULL"]
        }
        for statement in statements { try await s.raw(statement).run() }
    }

    /// `id`, chosen by the caller, makes a second try safe when the answer got lost: the same account, and a fresh link that ends the first one.
    static func add(id: UUID? = nil, name: String, mayCreateCompany: Bool, by actor: UUID, auth: AuthService, requestID: String, on db: any Database) async throws -> AccountLinkResponse {
        let id = id ?? UUID()
        let added = try await inTransaction(db) { s -> AccountLinkResponse? in
            guard try await isInstanceOperator(actor, on: s) else { throw HubError(.forbidden, "forbidden") }
            guard try await s.raw("""
                INSERT INTO users (id, display_name, may_create_company) VALUES (\(bind: id), \(bind: name), \(bind: mayCreateCompany)) ON CONFLICT (id) DO NOTHING RETURNING id
                """).first() != nil else { return nil }
            try await record("user.created", id, by: actor, requestID: requestID, on: s)
            return AccountLinkResponse(user: id, try await auth.createAccountLink(for: id, by: actor, on: s), origin: auth.settings.origin)
        }
        if let added { return added }
        return try await change(id, by: actor, on: db) { s, target in
            guard target.pending, !target.disabled, target.name == name, target.mayCreateCompany == mayCreateCompany else { throw HubError(.conflict, "conflict") }
            try await record("user.login_link_created", id, by: actor, requestID: requestID, on: s)
            return AccountLinkResponse(user: id, try await auth.createAccountLink(for: id, by: actor, on: s), origin: auth.settings.origin)
        }
    }

    /// `forOperators: false` (MCP): unblocking an operator would give the right back.
    static func update(_ id: UUID, _ changes: UserChanges, by actor: UUID, forOperators: Bool = true, requestID: String, on db: any Database) async throws -> ManagedUser {
        try await change(id, by: actor, on: db) { s, target in
            if let name = changes.displayName, name != target.name {
                try await s.raw("UPDATE users SET display_name = \(bind: name) WHERE id = \(bind: id)").run()
                try await record("user.renamed", id, by: actor, requestID: requestID, on: s)
            }
            if let allowed = changes.mayCreateCompany, allowed != target.mayCreateCompany {
                try await s.raw("UPDATE users SET may_create_company = \(bind: allowed) WHERE id = \(bind: id)").run()
                try await record(allowed ? "user.company_allowed" : "user.company_denied", id, by: actor, requestID: requestID, on: s)
            }
            if let isOperator = changes.isOperator, isOperator != target.isOperator {
                if isOperator {
                    if target.pending { throw HubError(.conflict, "account_pending") }
                    if target.disabled { throw HubError(.conflict, "account_disabled") }
                    try await AuthService.voidAccountLinks(of: id, on: s)  // whoever holds an older link must not become operator with it
                } else { try await requireAnotherOperator(than: target, actor: actor, on: s) }
                try await s.raw("UPDATE users SET is_operator = \(bind: isOperator) WHERE id = \(bind: id)").run()
                try await record(isOperator ? "user.operator_granted" : "user.operator_revoked", id, by: actor, requestID: requestID, on: s)
            }
            if let disabled = changes.disabled, disabled != target.disabled {
                if !disabled, target.isOperator, !forOperators { throw HubError(.forbidden, "forbidden") }
                if disabled {
                    try await requireAnotherOperator(than: target, actor: actor, on: s)
                    try await requireAnotherOwner(than: target, actor: actor, on: s)
                    try await s.raw("UPDATE users SET disabled_at = now() WHERE id = \(bind: id)").run()
                    try await endAccess(id, tokens: true, on: s)
                    try await AuthService.voidAccountLinks(of: id, on: s)
                } else { try await s.raw("UPDATE users SET disabled_at = NULL WHERE id = \(bind: id)").run() }
                try await record(disabled ? "user.blocked" : "user.unblocked", id, by: actor, requestID: requestID, on: s)
            }
            return try await one(id, on: s)
        }
    }

    /// Ends the sessions at once and voids an older link. The person adds a new passkey with it; the existing ones stay.
    /// `forOperators: false` (MCP) refuses operators: the link signs in as its account, so it would pass on the operator right.
    static func newLink(_ id: UUID, by actor: UUID, forOperators: Bool = true, auth: AuthService, requestID: String, on db: any Database) async throws -> AccountLinkResponse {
        try await change(id, by: actor, on: db) { s, target in
            if id == actor { throw HubError(.conflict, "own_account") }
            if target.isOperator, !forOperators { throw HubError(.forbidden, "forbidden") }
            if target.disabled { throw HubError(.conflict, "account_disabled") }
            try await endAccess(id, tokens: false, on: s)
            try await record("user.login_link_created", id, by: actor, requestID: requestID, on: s)
            return AccountLinkResponse(user: id, try await auth.createAccountLink(for: id, by: actor, on: s), origin: auth.settings.origin)
        }
    }

    static func signOut(_ id: UUID, by actor: UUID, requestID: String, on db: any Database) async throws {
        try await change(id, by: actor, on: db) { s, _ in
            if id == actor { throw HubError(.conflict, "own_account") }
            try await endAccess(id, tokens: true, on: s)
            try await record("user.signed_out", id, by: actor, requestID: requestID, on: s)
        }
    }

    /// The row stays with name and handle, so that documents and logs remain readable for the retention period; the handle is not given out again.
    static func delete(_ id: UUID, by actor: UUID, requestID: String, on db: any Database) async throws {
        try await change(id, by: actor, on: db) { s, target in
            try await requireAnotherOperator(than: target, actor: actor, on: s)
            try await requireAnotherOwner(than: target, actor: actor, on: s)
            try await endAccess(id, tokens: true, on: s)
            try await AuthService.voidAccountLinks(of: id, on: s)
            for row in try await s.raw("DELETE FROM memberships WHERE user_id = \(bind: id) RETURNING tenant_id, role").all() {
                try await AuditLog.record(AuditEvent(action: "tenant.member_removed", actor: actor, tenant: try row.decode(column: "tenant_id", as: UUID.self), subjectType: "user",
                                                     subjectID: id.uuidString, meta: ["role": .safe(try row.decode(column: "role", as: String.self))], requestID: requestID), on: s)
            }
            try await s.raw("DELETE FROM passkey_credentials WHERE user_id = \(bind: id)").run()
            try await s.raw("DELETE FROM recovery_codes WHERE user_id = \(bind: id)").run()
            try await s.raw("UPDATE users SET deleted_at = now(), disabled_at = coalesce(disabled_at, now()), is_operator = false WHERE id = \(bind: id)").run()
            try await record("user.deleted", id, by: actor, requestID: requestID, on: s)
        }
    }
}

// MARK: Routes

package func registerUserRoutes(_ app: Application) {
    let api = app.grouped("api", "v1").grouped(SessionMiddleware())
    let users = api.grouped(RequireSession(operator: true)).grouped("operator", "users")

    @Sendable func body(_ req: Request) throws -> [String: Any] {
        guard let buffer = req.body.data, let body = StrictJSON.object(Data(buffer: buffer)) else { throw HubError.invalid("body") }
        return body
    }
    @Sendable func target(_ req: Request) throws -> UUID {
        guard let id = req.parameters.get("user", as: UUID.self) else { throw HubError(.notFound, "not_found") }
        return id
    }
    @Sendable func created(_ link: AccountLinkResponse) throws -> Response {
        let response = Response(status: .created)
        try response.content.encode(link)
        response.headers.replaceOrAdd(name: .cacheControl, value: "no-store")
        return response
    }

    users.get { req async throws -> [String: [ManagedUser]] in ["items": try await UserManagement.list(on: try sql(req.db))] }
    users.on(.POST) { req async throws -> Response in
        let b = try body(req)
        for key in b.keys.sorted() where !["id", "display_name", "may_create_company"].contains(key) { throw HubError.invalid(key, "unknown") }
        let allowed = b["may_create_company"] ?? true
        guard let allowed = allowed as? Bool else { throw HubError.invalid("may_create_company") }
        let id = (b["id"] as? String).flatMap(UUID.init(uuidString:))
        guard b["id"] == nil || id != nil else { throw HubError.invalid("id") }
        return try created(try await UserManagement.add(id: id, name: try UserManagement.name(b["display_name"]), mayCreateCompany: allowed, by: try req.requireAuth().user.id,
                                                        auth: try req.application.authService(), requestID: req.requestId, on: req.db))
    }
    users.patch(":user") { req async throws -> ManagedUser in
        try await UserManagement.update(try target(req), try UserChanges.parse(try body(req)), by: try req.requireAuth().user.id, requestID: req.requestId, on: req.db)
    }
    users.delete(":user") { req async throws -> HTTPStatus in
        try await UserManagement.delete(try target(req), by: try req.requireAuth().user.id, requestID: req.requestId, on: req.db)
        return .noContent
    }
    users.post(":user", "link") { req async throws -> Response in
        try created(try await UserManagement.newLink(try target(req), by: try req.requireAuth().user.id, auth: try req.application.authService(), requestID: req.requestId, on: req.db))
    }
    users.post(":user", "sign-out") { req async throws -> HTTPStatus in
        try await UserManagement.signOut(try target(req), by: try req.requireAuth().user.id, requestID: req.requestId, on: req.db)
        return .noContent
    }

    api.grouped(RequireSession()).get("me", "account-events") { req async throws -> Response in
        try jsonResponse(["items": try await UserManagement.events(of: try req.requireAuth().user.id, on: try sql(req.db))])
    }
}
