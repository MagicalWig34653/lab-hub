import Foundation
import Vapor

// Card CFEFB4A7: the only instance-wide tools. They belong to the core, not to a module, and need the instance operator
// on top of the token's scope; MCPServer checks `users.is_operator` at every request. The token itself never carries
// operator rights, so no route of the app opens for it. Target and credentials of the backup have no tool.

enum SystemScope {
    static let backupRead = "backup.read", backupRun = "backup.run"
    static let all = [backupRead, backupRun]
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

    init(_ s: BackupStatusResponse) {
        state = s.state; failure = s.failure; interval_hours = s.interval_hours; last_success_at = s.last_success_at
        last_failure_at = s.last_failure_at; requested = s.requested; running = s.running; last_excluded = s.last_excluded
        upload = s.upload
    }
}

/// `intervalHours`: `BACKUP_INTERVAL_HOURS`; `nil` when no backup service runs.
func systemMCPTools(intervalHours: Int?) -> [MCPTool] {
    let schema = #"{"type":"object","properties":{},"additionalProperties":false}"#
    let state: @Sendable (MCPContext) async throws -> Data = { context in
        try mcpResult(BackupToolState(try await loadBackupStatus(hours: intervalHours, on: context.db)))
    }
    return [
        MCPTool(name: "backup_status", title: "Read the backup state",
                description: "State of the instance backup: last checked backup, failures, a pending or running one and the copy to the target. It does not say where the target is.",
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
        }
    ]
}
