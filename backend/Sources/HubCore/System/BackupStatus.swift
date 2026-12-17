import Fluent
import SQLKit
import Vapor

/// Card 2EB68EE8. The backup service (deploy/swarm/backup-service.sh) writes into `backup_status` when a backup or its test
/// restore succeeded or failed. The app reads it for the instance operator, so a failed backup shows up without reading logs.
struct CreateBackupStatus: AsyncMigration {
    let name = "027_backup_status"
    func prepare(on db: any Database) async throws {
        try await run(db, [
            """
            CREATE TABLE backup_status (id boolean PRIMARY KEY DEFAULT true CHECK (id), since timestamptz NOT NULL DEFAULT now(),
              last_success_at timestamptz, last_failure_at timestamptz, failure text CHECK (failure IN ('backup', 'verify')))
            """,
            "INSERT INTO backup_status DEFAULT VALUES"])
    }
    func revert(on db: any Database) async throws {
        try await run(db, ["DROP TABLE backup_status"])
    }
}

enum BackupState: String, Codable, Sendable {
    case off, ok, failed, overdue

    /// `failed`: the last attempt failed. `overdue`: no checked backup for two intervals (plus 1 h), or never one although the
    /// service had 2 h since `since` (it writes the first one right after its start).
    static func of(intervalHours: Int?, since: Date, lastSuccess: Date?, lastFailure: Date?, now: Date) -> BackupState {
        guard let hours = intervalHours, hours > 0 else { return .off }
        if let lastFailure, lastFailure > lastSuccess ?? .distantPast { return .failed }
        let limit = lastSuccess.map { $0.addingTimeInterval(Double(2 * hours + 1) * 3600) } ?? since.addingTimeInterval(2 * 3600)
        return now > limit ? .overdue : .ok
    }
}

struct BackupStatusResponse: Content {
    let state: BackupState
    /// Which step failed last (only with `state: failed`): `backup` or `verify` (test restore).
    let failure: String?
    let interval_hours: Int?
    let last_success_at: String?
    let last_failure_at: String?
}

/// `GET /api/v1/system/backup`, instance operator only. No paths or error texts of the server: those stay in the service log.
public func registerBackupStatusRoute(_ app: Application) {
    app.grouped("api", "v1", "system").grouped(SessionMiddleware(), RequireSession(operator: true)).get("backup") { req async throws -> BackupStatusResponse in
        let hours = req.application.backupIntervalHours
        guard hours != nil, let db = req.db(.psql) as? any SQLDatabase,
              let row = try await db.raw("SELECT since, last_success_at, last_failure_at, failure FROM backup_status").first() else {
            return BackupStatusResponse(state: .off, failure: nil, interval_hours: nil, last_success_at: nil, last_failure_at: nil)
        }
        let success = try row.decode(column: "last_success_at", as: Date?.self)
        let failed = try row.decode(column: "last_failure_at", as: Date?.self)
        let state = BackupState.of(intervalHours: hours, since: try row.decode(column: "since", as: Date.self),
                                   lastSuccess: success, lastFailure: failed, now: Date())
        let format = ISO8601DateFormatter()
        return BackupStatusResponse(state: state, failure: state == .failed ? try row.decode(column: "failure", as: String?.self) : nil,
                                    interval_hours: hours, last_success_at: success.map(format.string(from:)), last_failure_at: failed.map(format.string(from:)))
    }
}

extension Application {
    private struct BackupIntervalKey: StorageKey { typealias Value = Int }
    /// `BACKUP_INTERVAL_HOURS` as set for the app when the stack runs a backup service; `nil`: no scheduled backup.
    public var backupIntervalHours: Int? {
        get { storage[BackupIntervalKey.self] }
        set { storage[BackupIntervalKey.self] = newValue }
    }
}
