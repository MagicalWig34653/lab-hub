import Foundation
import SQLKit
import Vapor

// Card CFEFB4A7 (backup) and 2197CF55 (companies): the only instance-wide tools. They belong to the core, not to a module, and need the instance operator
// on top of the token's scope; MCPServer checks `users.is_operator` at every request. The token itself never carries
// operator rights, so no route of the app opens for it. Target and credentials of the backup have no tool.

enum SystemScope {
    static let backupRead = "backup.read", backupRun = "backup.run"
    /// Card 2197CF55: create a company with an invitation for its owner, and leave one.
    static let companyManage = "company.manage"
    /// Card 093FA4B6: the accounts of the installation.
    static let userRead = "user.read", userManage = "user.manage"
    static let all = [backupRead, backupRun, companyManage, userRead, userManage]
}

/// What an AI client learns about the backup: its state, never where it is copied to (`BackupStatusResponse.target`).
private struct BackupToolState: Encodable {
    let state: BackupState
    let failure: String?
    let interval_hours: Int?
    let last_success_at: String?
    let last_failure_at: String?
    let requested, running: Bool
    let last_excluded: [String]
    let upload: BackupUploadState
    let space: BackupSpace?
    let keep_local: Int?
    let retention: BackupRetention?
    let repository: String
    let earlier_copy, retention_failure: String?

    init(_ s: BackupStatusResponse) {
        state = s.state; failure = s.failure; interval_hours = s.interval_hours; last_success_at = s.last_success_at
        last_failure_at = s.last_failure_at; requested = s.requested; running = s.running; last_excluded = s.last_excluded
        upload = s.upload; space = s.space
        keep_local = s.keep_local; retention = s.retention; repository = s.repository; earlier_copy = s.earlier_copy
        retention_failure = s.retention_failure
    }
}

private struct CreatedCompany: Encodable {
    let id, name: String
    let owner_invitation: InvitationResponse
}

/// `intervalHours`: `BACKUP_INTERVAL_HOURS`; `nil` when no backup service runs. `auth` creates the owner's invitation;
/// it is `nil` only where the tools are listed, not called.
func systemMCPTools(intervalHours: Int?, keepLocal: Int = 14, auth: AuthService? = nil) -> [MCPTool] {
    let schema = #"{"type":"object","properties":{},"additionalProperties":false}"#
    let state: @Sendable (MCPContext) async throws -> Data = { context in
        try mcpResult(BackupToolState(try await loadBackupStatus(hours: intervalHours, keepLocal: keepLocal, on: context.db)))
    }
    return [
        MCPTool(name: "backup_status", title: "Read the backup state",
                description: "State of the instance backup: last checked backup, failures, a pending or running one, too little disk space for it and the copy to the target, how often backups run and how long copies are kept. It does not say where the target is. Retention cannot be changed over MCP.",
                scope: SystemScope.backupRead, permission: "", readOnly: true, inputSchema: schema) { context, arguments in
            try arguments.only([])
            return try await state(context)
        },
        MCPTool(name: "backup_run", title: "Start a backup now",
                description: "Asks the backup service to back up now; content and target stay as set in the app. Returns the state; follow it with backup_status.",
                scope: SystemScope.backupRun, permission: "", readOnly: false, inputSchema: schema) { context, arguments in
            try arguments.only([])
            try await requestBackup(hours: intervalHours, actor: context.user, requestID: context.requestID, on: context.db)
            return try await state(context)
        },
        MCPTool(name: "company_create", title: "Create a company",
                description: "Creates a new, empty company in this installation and returns a one-time invitation link for its owner. The operator owns it until they leave it. "
                    + "Show the link only to the person who asked; whoever opens it first becomes the owner. This token still works only in its own company.",
                scope: SystemScope.companyManage, permission: "", readOnly: false,
                inputSchema: #"{"type":"object","properties":{"name":{"type":"string","minLength":1,"maxLength":80,"description":"Name of the company"}},"required":["name"],"additionalProperties":false}"#) { context, arguments in
            try arguments.only(["name"])
            guard let auth else { throw Abort(.internalServerError) }
            let name = try arguments.requiredString("name", max: 80)
            return try await inTransaction(context.db) { s in
                let company = try await TenancyService.createTenant(name: name, owner: context.user, requestID: context.requestID, on: s)
                let invitation = try await auth.createInvitation(by: context.user, tenant: company.id, role: .owner, ttlSeconds: nil, requestID: context.requestID, on: s)
                return try mcpResult(CreatedCompany(id: company.id.uuidString, name: company.name, owner_invitation: InvitationResponse(invitation, role: .owner, origin: auth.settings.origin)))
            }
        },
        MCPTool(name: "company_leave", title: "Leave this company",
                description: "Ends the operator's own membership in the company this token belongs to. Access ends at once, also for this token, and cannot be taken back. "
                    + "Refused while no other owner is left. Ask the person before calling it and pass the name of the company they confirmed.",
                scope: SystemScope.companyManage, permission: "", readOnly: false, destructive: true,
                inputSchema: #"{"type":"object","properties":{"company_name":{"type":"string","description":"Name of the company to leave, exactly as shown in the app"}},"required":["company_name"],"additionalProperties":false}"#) { context, arguments in
            try arguments.only(["company_name"])
            let name = try arguments.requiredString("company_name", max: 80)
            guard let s = context.db as? any SQLDatabase else { throw Abort(.internalServerError) }
            guard try await s.raw("SELECT 1 AS x FROM tenants WHERE id = \(bind: context.tenant) AND name = \(bind: name)").first() != nil else {
                throw HubError.invalid("company_name")
            }
            try await TenancyService.leave(tenant: context.tenant, user: context.user, requestID: context.requestID, on: context.db)
            return try mcpResult(["left": true])
        }
    ]
}
