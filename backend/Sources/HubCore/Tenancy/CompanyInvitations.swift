import Fluent
import Foundation
import SQLKit
import Vapor

// Card 093FA4B6: invitations into a company for existing accounts. The company names a handle and always gets the same answer
// (an invitation with a link), whether or not that account exists; the account finds it after signing in and accepts or declines.

/// An open invitation as the company sees it. It never tells whether the account exists, was found or declined.
struct CompanyInvitation: Content { let id: String; let handle: String?; let role, created_at, expires_at: String }
/// The same invitation as the invited account sees it.
struct MyInvitation: Content { let id, company, role, invited_by, expires_at: String }
struct JoinedCompany: Content { let tenant_id, name, role: String }

extension TenancyService {
    private static let inviterRoles = Role.allCases.filter { Permissions.of($0).contains("tenant.member.invite") }.map(\.rawValue)

    // MARK: Company side

    static func invite(to tenant: UUID, handle raw: String?, role: Role, ttlSeconds: Int?, by actor: UUID, auth: AuthService, requestID: String,
                       on db: any Database) async throws -> AuthService.CreatedInvitation {
        let handle = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let handle, handle.range(of: AuthService.handlePattern, options: .regularExpression) == nil { throw HubError.invalid("handle") }
        guard try await RateLimiter(max: auth.settings.invitationLimit, windowSeconds: 3600).hit("invite:" + actor.uuidString, on: db) else {
            throw HubError(.tooManyRequests, "too_many_requests", headers: ["Retry-After": "3600"])
        }
        return try await inTransaction(db) { s in
            guard let handle else { return try await auth.createInvitation(by: actor, tenant: tenant, role: role, ttlSeconds: ttlSeconds, requestID: requestID, on: s) }
            try await s.raw("SELECT id FROM tenants WHERE id = \(bind: tenant) FOR UPDATE").run()
            let account = try await s.raw("SELECT id FROM users WHERE handle = \(bind: handle) AND deleted_at IS NULL").first()?.decode(column: "id", as: UUID.self)
            // Members see each other anyway, so this tells nothing new.
            if let account, try await isMember(account, of: tenant, on: s) { throw HubError(.conflict, "already_member") }
            try await s.raw("UPDATE invitations SET expires_at = now() WHERE tenant_id = \(bind: tenant) AND handle = \(bind: handle) AND used_at IS NULL AND expires_at > now()").run()
            var created = try await auth.createInvitation(by: actor, tenant: tenant, role: role, ttlSeconds: ttlSeconds, requestID: requestID, on: s)
            try await s.raw("UPDATE invitations SET handle = \(bind: handle), user_id = \(bind: account) WHERE id = \(bind: created.id)").run()
            created.handle = handle
            return created
        }
    }

    /// Blocked members do not appear in the member list, so they do not count here either: the answer must not differ from an unknown handle.
    private static func isMember(_ user: UUID, of tenant: UUID, on s: any SQLDatabase) async throws -> Bool {
        try await s.raw("""
            SELECT 1 AS x FROM memberships m JOIN users u ON u.id = m.user_id WHERE m.tenant_id = \(bind: tenant) AND m.user_id = \(bind: user) AND u.disabled_at IS NULL
            """).first() != nil
    }

    static func openInvitations(of tenant: UUID, on s: any SQLDatabase) async throws -> [CompanyInvitation] {
        try await s.raw("""
            SELECT i.id, i.handle, i.role, i.created_at, i.expires_at FROM invitations i
            JOIN memberships m ON m.tenant_id = i.tenant_id AND m.user_id = i.created_by JOIN users u ON u.id = m.user_id
            WHERE i.tenant_id = \(bind: tenant) AND i.used_at IS NULL AND i.expires_at > now() AND u.disabled_at IS NULL AND m.role = ANY (\(bind: inviterRoles)::text[])
            ORDER BY i.created_at DESC, i.id
            """).all().map { r in
            CompanyInvitation(id: try r.decode(column: "id", as: UUID.self).uuidString, handle: try r.decode(column: "handle", as: String?.self), role: try r.decode(column: "role", as: String.self),
                              created_at: iso(try r.decode(column: "created_at", as: Date.self)), expires_at: iso(try r.decode(column: "expires_at", as: Date.self)))
        }
    }

    static func withdrawInvitation(_ id: UUID, of tenant: UUID, by actor: UUID, requestID: String, on db: any Database) async throws {
        try await inTransaction(db) { s in
            guard try await s.raw("""
                UPDATE invitations SET expires_at = now() WHERE id = \(bind: id) AND tenant_id = \(bind: tenant) AND used_at IS NULL AND expires_at > now() RETURNING id
                """).first() != nil else { throw HubError(.notFound, "not_found") }
            try await AuditLog.record(AuditEvent(action: "auth.invitation_withdrawn", actor: actor, tenant: tenant, subjectType: "invitation", subjectID: id.uuidString, requestID: requestID), on: s)
        }
    }

    // MARK: Account side

    static func invitations(for user: UUID, on s: any SQLDatabase) async throws -> [MyInvitation] {
        try await s.raw("""
            SELECT i.id, t.name, i.role, u.display_name, i.expires_at FROM invitations i JOIN tenants t ON t.id = i.tenant_id
            JOIN memberships m ON m.tenant_id = i.tenant_id AND m.user_id = i.created_by JOIN users u ON u.id = m.user_id
            WHERE i.user_id = \(bind: user) AND i.used_at IS NULL AND i.declined_at IS NULL AND i.expires_at > now() AND t.disabled_at IS NULL
              AND u.disabled_at IS NULL AND m.role = ANY (\(bind: inviterRoles)::text[])
            ORDER BY i.created_at, i.id
            """).all().map { r in
            MyInvitation(id: try r.decode(column: "id", as: UUID.self).uuidString, company: try r.decode(column: "name", as: String.self), role: try r.decode(column: "role", as: String.self),
                         invited_by: try r.decode(column: "display_name", as: String.self), expires_at: iso(try r.decode(column: "expires_at", as: Date.self)))
        }
    }

    static func acceptInvitation(_ id: UUID, user: UUID, requestID: String, on db: any Database) async throws -> JoinedCompany {
        try await inTransaction(db) { s in
            guard let row = try await s.raw("""
                SELECT created_by, tenant_id, role FROM invitations WHERE id = \(bind: id) AND user_id = \(bind: user) AND tenant_id IS NOT NULL
                  AND used_at IS NULL AND declined_at IS NULL AND expires_at > now()
                """).first(), let role = Role(rawValue: try row.decode(column: "role", as: String.self)) else { throw HubError(.gone, "invitation_invalid") }
            return try await join(try row.decode(column: "tenant_id", as: UUID.self), as: role, invitation: id, invitedBy: try row.decode(column: "created_by", as: UUID.self),
                                  user: user, requestID: requestID, on: s)
        }
    }

    /// The company link, opened while signed in.
    static func joinByLink(_ token: String, user: UUID, auth: AuthService, requestID: String, on db: any Database) async throws -> JoinedCompany {
        try await inTransaction(db) { s in
            let open = try await auth.openInvitation(token, on: s)
            guard case .company(let tenant, let role) = open.purpose else { throw HubError(.gone, "invitation_invalid") }
            return try await join(tenant, as: role, invitation: open.id, invitedBy: open.createdBy, user: user, requestID: requestID, on: s)
        }
    }

    /// Everything is checked again under the lock of the company, which every membership change takes first.
    private static func join(_ tenant: UUID, as role: Role, invitation: UUID, invitedBy creator: UUID, user: UUID, requestID: String, on s: any SQLDatabase) async throws -> JoinedCompany {
        let invalid = HubError(.gone, "invitation_invalid")
        guard let name = try await s.raw("SELECT name FROM tenants WHERE id = \(bind: tenant) AND disabled_at IS NULL FOR UPDATE").first()?.decode(column: "name", as: String.self),
              try await s.raw("SELECT 1 AS x FROM users WHERE id = \(bind: creator) AND disabled_at IS NULL").first() != nil,
              let inviter = try await Self.role(of: creator, in: tenant, on: s), Permissions.of(inviter).contains("tenant.member.invite"),
              try await s.raw("SELECT 1 AS x FROM users WHERE id = \(bind: user) AND disabled_at IS NULL FOR SHARE").first() != nil else { throw invalid }
        guard try await s.raw("INSERT INTO memberships (tenant_id, user_id, role) VALUES (\(bind: tenant), \(bind: user), \(bind: role.rawValue)) ON CONFLICT DO NOTHING RETURNING user_id").first() != nil
        else { throw HubError(.conflict, "already_member") }
        // clock_timestamp: now() is the start of this transaction, and the invitation may have been withdrawn while it waited.
        guard try await s.raw("UPDATE invitations SET used_at = now(), used_by = \(bind: user) WHERE id = \(bind: invitation) AND used_at IS NULL AND expires_at > clock_timestamp() RETURNING id").first() != nil
        else { throw invalid }
        // No older invitation may let the account back in after it left.
        try await s.raw("UPDATE invitations SET expires_at = now() WHERE tenant_id = \(bind: tenant) AND user_id = \(bind: user) AND used_at IS NULL AND expires_at > now()").run()
        try await AuditLog.record(AuditEvent(action: "tenant.member_joined", actor: user, tenant: tenant, subjectType: "user", subjectID: user.uuidString,
                                             meta: ["role": .safe(role.rawValue), "invited_by": .safe(creator.uuidString)], requestID: requestID), on: s)
        return JoinedCompany(tenant_id: tenant.uuidString, name: name, role: role.rawValue)
    }

    /// Only the invited account learns of it; for the company the invitation stays open until it expires.
    static func declineInvitation(_ id: UUID, user: UUID, on s: any SQLDatabase) async throws {
        guard try await s.raw("""
            UPDATE invitations SET declined_at = now() WHERE id = \(bind: id) AND user_id = \(bind: user) AND tenant_id IS NOT NULL AND used_at IS NULL
              AND declined_at IS NULL AND expires_at > now() RETURNING id
            """).first() != nil else { throw HubError(.notFound, "not_found") }
    }

    // MARK: Own company, leaving

    /// The operator always, everybody else only while belonging to no company and if the operator allows it.
    static func foundCompany(name: String, by user: UUID, requestID: String, on db: any Database) async throws -> (id: UUID, name: String) {
        try await inTransaction(db) { s in
            // The row lock makes two simultaneous requests one after the other: the second one finds the first company.
            guard let row = try await s.raw("SELECT is_operator, may_create_company FROM users WHERE id = \(bind: user) AND disabled_at IS NULL FOR UPDATE").first()
            else { throw HubError(.forbidden, "forbidden") }
            if try !row.decode(column: "is_operator", as: Bool.self) {
                guard try row.decode(column: "may_create_company", as: Bool.self),
                      try await s.raw("SELECT 1 AS x FROM memberships m JOIN tenants t ON t.id = m.tenant_id WHERE m.user_id = \(bind: user) AND t.disabled_at IS NULL LIMIT 1").first() == nil
                else { throw HubError(.forbidden, "forbidden") }
            }
            return try await createTenant(name: name, owner: user, requestID: requestID, on: s)
        }
    }
}

package func registerMyInvitationRoutes(_ api: any RoutesBuilder) {
    let mine = api.grouped("me", "invitations")
    @Sendable func invitation(_ req: Request, else error: HubError) throws -> UUID {
        guard let id = req.parameters.get("invitation", as: UUID.self) else { throw error }
        return id
    }
    mine.get { req async throws -> [String: [MyInvitation]] in
        ["items": try await TenancyService.invitations(for: try req.requireAuth().user.id, on: try sql(req.db))]
    }
    mine.post("join") { req async throws -> JoinedCompany in
        guard let buffer = req.body.data, let token = StrictJSON.object(Data(buffer: buffer))?["invite_token"] as? String else { throw HubError.invalid("invite_token") }
        return try await TenancyService.joinByLink(token, user: try req.requireAuth().user.id, auth: try req.application.authService(), requestID: req.requestId, on: req.db)
    }
    mine.post(":invitation", "accept") { req async throws -> JoinedCompany in
        try await TenancyService.acceptInvitation(try invitation(req, else: HubError(.gone, "invitation_invalid")), user: try req.requireAuth().user.id, requestID: req.requestId, on: req.db)
    }
    mine.post(":invitation", "decline") { req async throws -> HTTPStatus in
        try await TenancyService.declineInvitation(try invitation(req, else: HubError(.notFound, "not_found")), user: try req.requireAuth().user.id, on: try sql(req.db))
        return .noContent
    }
}
