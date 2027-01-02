import Foundation
import SQLKit
import Vapor

// Card 093FA4B6: accounts, members and invitations over MCP. Deleting an account and granting operator rights exist in the app only.

/// Scopes of the core that depend on the role in the token's company (as opposed to `SystemScope`, which needs the operator).
enum TenantScope {
    static let memberRead = "tenant.member.read", memberInvite = "tenant.member.invite"
    static let contactRead = "contact.contact.read", contactWrite = "contact.contact.update"
    /// Concerns the own account only, so every role may grant it.
    static let answerInvitation = "account.invitation.answer"
    static let all = WebhookPermission.all.union([memberRead, memberInvite, answerInvitation, contactRead, contactWrite])
    static func granted(to role: Role) -> Set<String> { all.intersection(Permissions.of(role)).union([answerInvitation]) }
}

private struct MemberItem: Encodable { let user_id, handle, display_name, role, created_at: String }
private struct Items<T: Encodable>: Encodable { let items: [T] }

private func schema(_ properties: String = "", required: [String] = []) -> String {
    let list = required.map { "\"\($0)\"" }.joined(separator: ",")
    return "{\"type\":\"object\",\"properties\":{\(properties)},\"required\":[\(list)],\"additionalProperties\":false}"
}

func userMCPTools(auth: AuthService?) -> [MCPTool] {
    @Sendable func service() throws -> AuthService {
        guard let auth else { throw Abort(.internalServerError) }
        return auth
    }
    let userID = #""user_id":{"type":"string","format":"uuid"}"#
    let name = #""display_name":{"type":"string","minLength":1,"maxLength":80}"#
    let newID = #""id":{"type":"string","format":"uuid","description":"Chosen by you. Send the same one again if the answer got lost: nobody is added twice, and the new link replaces the first"}"#
    let allowed = #""may_create_company":{"type":"boolean","description":"Whether the person may found an own company while belonging to none"}"#
    /// Tools with the account as their only argument.
    func onUser(_ tool: String, _ title: String, _ description: String, destructive: Bool = false,
                _ run: @escaping @Sendable (MCPContext, UUID) async throws -> Data) -> MCPTool {
        MCPTool(name: tool, title: title, description: description, scope: SystemScope.userManage, permission: "", readOnly: false, destructive: destructive,
                inputSchema: schema(userID, required: ["user_id"])) { context, arguments in
            try arguments.only(["user_id"])
            return try await run(context, try arguments.requiredUUID("user_id"))
        }
    }
    func setBlocked(_ blocked: Bool) -> @Sendable (MCPContext, UUID) async throws -> Data {
        { context, id in try mcpResult(try await UserManagement.update(id, UserChanges(disabled: blocked), by: context.user, forOperators: false, requestID: context.requestID, on: context.db)) }
    }
    return [
        MCPTool(name: "user_list", title: "List the accounts of this installation",
                description: "Name, handle, state, number of companies and last activity of every account. It never names companies or their content.",
                scope: SystemScope.userRead, permission: "", readOnly: true, inputSchema: schema()) { context, arguments in
            try arguments.only([])
            return try mcpResult(Items(items: try await UserManagement.list(on: try sql(context.db))))
        },
        MCPTool(name: "user_add", title: "Add a person",
                description: "Adds an account without a company and returns a one-time link with which the person sets up the sign-in. Show the link only to the person who asked.",
                scope: SystemScope.userManage, permission: "", readOnly: false, inputSchema: schema("\(newID),\(name),\(allowed)", required: ["display_name"])) { context, arguments in
            try arguments.only(["id", "display_name", "may_create_company"])
            return try mcpResult(try await UserManagement.add(id: try arguments.uuid("id"), name: try UserManagement.name(try arguments.requiredString("display_name", max: 80)),
                                                              mayCreateCompany: try arguments.bool("may_create_company") ?? true, by: context.user, auth: try service(),
                                                              requestID: context.requestID, on: context.db))
        },
        MCPTool(name: "user_update", title: "Change an account",
                description: "Changes the name or whether the person may found an own company. Operator rights are given in the app only.",
                scope: SystemScope.userManage, permission: "", readOnly: false, inputSchema: schema("\(userID),\(name),\(allowed)", required: ["user_id"])) { context, arguments in
            try arguments.only(["user_id", "display_name", "may_create_company"])
            let id = try arguments.requiredUUID("user_id")
            let changes = UserChanges(displayName: try arguments.string("display_name", max: 80).map { try UserManagement.name($0) }, mayCreateCompany: try arguments.bool("may_create_company"))
            guard changes.displayName != nil || changes.mayCreateCompany != nil else { throw HubError.invalid("display_name", "required") }
            return try mcpResult(try await UserManagement.update(id, changes, by: context.user, requestID: context.requestID, on: context.db))
        },
        onUser("user_block", "Block an account", "Ends all sessions, apps, tokens and AI connections of the person at once and refuses new sign-ins. Ask the person you work for before calling it.",
               destructive: true, setBlocked(true)),
        onUser("user_unblock", "Unblock an account", "Lets the person sign in again. Ended sessions, apps and tokens stay ended. Operators are unblocked in the app only.", setBlocked(false)),
        onUser("user_new_link", "Create a new sign-in link", "One-time link with which the person adds a new passkey. Ends all current sessions and apps of the person, who sees this in the own account. "
               + "Show the link only to the person who asked. Links for operators are created in the app only.", destructive: true) { context, id in
            try mcpResult(try await UserManagement.newLink(id, by: context.user, forOperators: false, auth: try service(), requestID: context.requestID, on: context.db))
        },
        onUser("user_sign_out", "Sign a person out everywhere", "Ends all sessions, apps, tokens and AI connections. The person can sign in again at once.", destructive: true) { context, id in
            try await UserManagement.signOut(id, by: context.user, requestID: context.requestID, on: context.db)
            return try mcpResult(["signed_out": true])
        }
    ]
}

func memberMCPTools(auth: AuthService?) -> [MCPTool] {
    let invitationID = #""invitation_id":{"type":"string","format":"uuid"}"#
    let roles = Role.allCases.map { "\"\($0.rawValue)\"" }.joined(separator: ",")
    func onInvitation(_ tool: String, _ title: String, _ description: String, scope: String, permission: String = "", destructive: Bool = false,
                      _ run: @escaping @Sendable (MCPContext, UUID) async throws -> Data) -> MCPTool {
        MCPTool(name: tool, title: title, description: description, scope: scope, permission: permission, readOnly: false, destructive: destructive,
                inputSchema: schema(invitationID, required: ["invitation_id"])) { context, arguments in
            try arguments.only(["invitation_id"])
            return try await run(context, try arguments.requiredUUID("invitation_id"))
        }
    }
    return [
        MCPTool(name: "member_list", title: "List the members of this company", description: "Name, handle and role of every member of the company this token belongs to.",
                scope: TenantScope.memberRead, permission: TenantScope.memberRead, readOnly: true, inputSchema: schema()) { context, arguments in
            try arguments.only([])
            return try mcpResult(Items(items: try await TenancyService.members(of: context.tenant, on: context.db).map {
                MemberItem(user_id: $0.userID.uuidString, handle: $0.handle, display_name: $0.displayName, role: $0.role.rawValue, created_at: iso($0.createdAt)) }))
        },
        MCPTool(name: "member_invite", title: "Invite a person into this company",
                description: "With a handle, an existing account finds the invitation after signing in. The answer always contains a one-time link for a person without an account and never tells whether the "
                    + "account exists. Show the link only to the person who asked. The number per hour is limited.",
                scope: TenantScope.memberInvite, permission: TenantScope.memberInvite, readOnly: false,
                inputSchema: schema("\"handle\":{\"type\":\"string\",\"minLength\":3,\"maxLength\":32},\"role\":{\"type\":\"string\",\"enum\":[\(roles)],\"default\":\"member\"}")) { context, arguments in
            try arguments.only(["handle", "role"])
            guard let auth else { throw Abort(.internalServerError) }
            guard let role = Role(rawValue: try arguments.string("role") ?? "member") else { throw HubError.invalid("role") }
            let created = try await TenancyService.invite(to: context.tenant, handle: try arguments.string("handle"), role: role, ttlSeconds: nil, by: context.user, auth: auth,
                                                          requestID: context.requestID, on: context.db)
            return try mcpResult(InvitationResponse(created, role: role, origin: auth.settings.origin))
        },
        MCPTool(name: "member_invitation_list", title: "List open invitations of this company", description: "Handle (if one was given), role and expiry of the invitations that are still open.",
                scope: TenantScope.memberInvite, permission: TenantScope.memberInvite, readOnly: true, inputSchema: schema()) { context, arguments in
            try arguments.only([])
            return try mcpResult(Items(items: try await TenancyService.openInvitations(of: context.tenant, on: try sql(context.db))))
        },
        onInvitation("member_invitation_withdraw", "Withdraw an invitation", "The invitation and its link stop working at once.",
                     scope: TenantScope.memberInvite, permission: TenantScope.memberInvite, destructive: true) { context, id in
            try await TenancyService.withdrawInvitation(id, of: context.tenant, by: context.user, requestID: context.requestID, on: context.db)
            return try mcpResult(["withdrawn": true])
        },
        MCPTool(name: "my_invitations", title: "List invitations for the own account", description: "Companies that invite the account this token belongs to.",
                scope: TenantScope.answerInvitation, permission: "", readOnly: true, inputSchema: schema()) { context, arguments in
            try arguments.only([])
            return try mcpResult(Items(items: try await TenancyService.invitations(for: context.user, on: try sql(context.db))))
        },
        onInvitation("my_invitation_accept", "Accept an invitation", "Joins the company with the own account. This token keeps working only in its own company. Ask the person before calling it.",
                     scope: TenantScope.answerInvitation) { context, id in
            try mcpResult(try await TenancyService.acceptInvitation(id, user: context.user, requestID: context.requestID, on: context.db))
        },
        onInvitation("my_invitation_decline", "Decline an invitation", "Removes the invitation from the own account. The company is not told. Ask the person before calling it.",
                     scope: TenantScope.answerInvitation, destructive: true) { context, id in
            try await TenancyService.declineInvitation(id, user: context.user, on: try sql(context.db))
            return try mcpResult(["declined": true])
        }
    ]
}
