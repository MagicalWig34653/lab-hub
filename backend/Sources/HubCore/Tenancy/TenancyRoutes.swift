import Vapor
import Foundation

// Routen der Mandanten (WP-K2). Vertrag: contracts/openapi.yaml. Zugriff: Mandantenrouten nur über `TenantRouteBuilder` (Guard + Berechtigung).

private struct CreateTenantBody: Content { let name: String? }
private struct RoleBody: Content { let role: String? }
private struct InvitationBody: Content { let handle: String?; let role: String?; let expires_in_hours: Int? }

/// The one place that shows an invitation token (REST and MCP); without a public address there is no link.
struct InvitationResponse: Content {
    let id, token, expires_at, role: String
    let link: String?
    /// Only when the invitation was meant for an account.
    let handle: String?
    init(_ i: AuthService.CreatedInvitation, role: Role, origin: String) {
        id = i.id.uuidString; token = i.token; expires_at = iso(i.expiresAt); self.role = role.rawValue; handle = i.handle
        link = origin.isEmpty ? nil : "\(origin)/invite/\(i.token)"
    }
}

private func parseRole(_ raw: String?, default fallback: Role? = nil) throws -> Role {
    if let raw {
        guard let role = Role(rawValue: raw) else { throw HubError(.unprocessableEntity, "validation_failed", errors: [FieldError(field: "role", code: "invalid")]) }
        return role
    }
    guard let fallback else { throw HubError(.unprocessableEntity, "validation_failed", errors: [FieldError(field: "role", code: "required")]) }
    return fallback
}

package func registerTenancyRoutes(_ app: Application) {
    let api = app.grouped("api", "v1").grouped(SessionMiddleware())

    // Ohne Mandant in der URL: nur normale Sitzungen
    let normal = api.grouped(RequireSession())
    normal.get("tenants") { req async throws -> Response in
        let list = try await TenancyService.memberships(of: try req.requireAuth().user.id, on: req.db)
        return try jsonResponse(["items": list.map { ["id": $0.tenantID.uuidString, "name": $0.name, "role": $0.role.rawValue] }])
    }
    registerMyInvitationRoutes(normal)
    // The operator at any time; everybody else the first own company (card 093FA4B6). Whoever creates it owns it alone.
    normal.post("tenants") { req async throws -> Response in
        let name = (try? req.content.decode(CreateTenantBody.self))?.name ?? ""
        let company = try await TenancyService.foundCompany(name: name, by: try req.requireAuth().user.id, requestID: req.requestId, on: req.db)
        return try jsonResponse(["id": company.id.uuidString, "name": company.name, "role": Role.owner.rawValue], status: .created)
    }

    // Mit Mandant in der URL: Guard + Berechtigung
    let tenant = TenantRouteBuilder(app, api: api)
    tenant.on(.GET, permission: "tenant.tenant.read") { req async throws -> Response in
        let c = try req.requireTenant()
        guard let name = try await TenancyService.tenantName(c.tenantID, on: req.db) else { throw HubError(.notFound, "not_found") }
        // WP-K2b: Rechte der für den Mandanten wirksamen Module (aktiv UND Rolle berechtigt) zu den Kernrechten
        let registry = req.application.hubModules
        let statuses = try await ModuleService.statuses(registry, tenant: c.tenantID, on: try sql(req.db))
        var permissions = c.permissions
        for st in statuses where st.effective { permissions.formUnion(registry.permissions(of: c.role, module: st.key)) }
        return try jsonResponse(["id": c.tenantID.uuidString, "name": name, "role": c.role.rawValue, "permissions": permissions.sorted()])
    }
    tenant.on(.GET, "members", permission: "tenant.member.read") { req async throws -> Response in
        let list = try await TenancyService.members(of: try req.requireTenant().tenantID, on: req.db)
        return try jsonResponse(["items": list.map { ["user_id": $0.userID.uuidString, "handle": $0.handle, "display_name": $0.displayName,
                                                       "role": $0.role.rawValue, "created_at": iso($0.createdAt)] }])
    }
    tenant.on(.PATCH, "members", ":user", permission: "tenant.member.manage") { req async throws -> Response in
        guard let target = req.parameters.get("user", as: UUID.self) else { throw HubError(.notFound, "not_found") }
        let role = try parseRole((try? req.content.decode(RoleBody.self))?.role)
        try await TenancyService.setRole(tenant: try req.requireTenant().tenantID, target: target, to: role, actor: try req.requireAuth().user.id,
                                         requestID: req.requestId, on: req.db)
        return try jsonResponse(["user_id": target.uuidString, "role": role.rawValue])
    }
    tenant.on(.DELETE, "members", ":user", permission: "tenant.member.manage") { req async throws -> Response in
        guard let target = req.parameters.get("user", as: UUID.self) else { throw HubError(.notFound, "not_found") }
        try await TenancyService.removeMember(tenant: try req.requireTenant().tenantID, target: target, actor: try req.requireAuth().user.id,
                                              requestID: req.requestId, on: req.db)
        return Response(status: .noContent)
    }
    tenant.on(.POST, "invitations", permission: "tenant.member.invite") { req async throws -> Response in
        let body = try? req.content.decode(InvitationBody.self)
        let role = try parseRole(body?.role, default: .member)
        if let hours = body?.expires_in_hours, !(1...720).contains(hours) {
            throw HubError(.unprocessableEntity, "validation_failed", errors: [FieldError(field: "expires_in_hours", code: "invalid")])
        }
        let service = try req.application.authService()
        let inv = try await TenancyService.invite(to: try req.requireTenant().tenantID, handle: body?.handle, role: role, ttlSeconds: body?.expires_in_hours.map { $0 * 3600 },
                                                  by: try req.requireAuth().user.id, auth: service, requestID: req.requestId, on: req.db)
        let response = Response(status: .created)
        try response.content.encode(InvitationResponse(inv, role: role, origin: service.settings.origin))
        return response
    }
    tenant.on(.GET, "invitations", permission: "tenant.member.invite") { req async throws -> Response in
        let response = Response()
        try response.content.encode(["items": try await TenancyService.openInvitations(of: try req.requireTenant().tenantID, on: try sql(req.db))])
        return response
    }
    tenant.on(.DELETE, "invitations", ":invitation", permission: "tenant.member.invite") { req async throws -> Response in
        guard let id = req.parameters.get("invitation", as: UUID.self) else { throw HubError(.notFound, "not_found") }
        try await TenancyService.withdrawInvitation(id, of: try req.requireTenant().tenantID, by: try req.requireAuth().user.id, requestID: req.requestId, on: req.db)
        return Response(status: .noContent)
    }
    // Leaving needs no right beyond being a member.
    tenant.on(.DELETE, "membership", permission: "tenant.tenant.read") { req async throws -> Response in
        try await TenancyService.leave(tenant: try req.requireTenant().tenantID, user: try req.requireAuth().user.id, requestID: req.requestId, on: req.db)
        return Response(status: .noContent)
    }
}
