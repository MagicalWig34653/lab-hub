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
    /// Which step failed last (only with `state: failed`): `backup`, `verify` (test restore), `space` (not started, see
    /// `space`), `clock` (the clock is behind the newest backup) or `upload` (copy to the target).
    let failure: String?
    let interval_hours: Int?
    let last_success_at: String?
    let last_failure_at: String?
    /// A backup asked for in the app and not started yet.
    var requested = false
    var running = false
    /// What the latest checked backup was saved without (`files` or module keys).
    var last_excluded: [String] = []
    var target = "none"
    var upload = BackupUploadState()
    var space: BackupSpace?
    var keep_local: Int?
    var retention: BackupRetention?
    /// `off`, `pending` or `active`.
    var repository = "off"
    /// Name of the last plain copy made before the switch to the repository; it stays at the target.
    var earlier_copy: String?
    /// Set when the last removal of old copies failed, same codes as `upload.failure`.
    var retention_failure: String?
}

struct BackupUploadState: Content {
    /// `none` (no target or nothing to copy), `pending`, `running`, `done`, `failed`.
    var state = "none"
    /// Only with `failed`: `auth`, `host_key`, `unreachable`, `secret_key`, `local_file`, `clock`, `wrong_password`, `locked`, `error`.
    var failure: String?
    /// When the latest backup arrived (`done`) or the copy failed.
    var at: String?
}

/// The state the app (route below) and the MCP tool `backup_status` both show.
func loadBackupStatus(hours: Int?, keepLocal: Int = 14, on db: any Database) async throws -> BackupStatusResponse {
    // Ages are judged by the database clock, the same for every instance. A run or copy older than six hours counts as dead.
    guard let initialHours = hours, let s = db as? any SQLDatabase, let row = try await s.raw("""
        SELECT since, last_success_at, last_failure_at, failure, requested_at IS NOT NULL AS requested,
          coalesce(running_since > now() - interval '6 hours', false) AS running, latest_name, latest_excluded,
          space_free_bytes, space_needed_bytes, space_place, space_low,
          coalesce(upload_running_since > now() - interval '2 minutes', false) AS uploading,
          coalesce(upload_name = latest_name AND upload_revision = s.revision, false) AS copied, uploaded_at, upload_failed_at, upload_failure, s.target,
          s.interval_hours, s.keep_local, s.retention, s.keep_all_days, s.keep_daily_months, s.keep_monthly_years, s.repository_secret IS NOT NULL AS has_password,
          s.repository_confirmed_at IS NOT NULL AS confirmed, plain_copy_name, retention_failure
        FROM backup_status, backup_settings s
        """).first() else {
        return BackupStatusResponse(state: .off, failure: nil, interval_hours: nil, last_success_at: nil, last_failure_at: nil)
    }
    func date(_ column: String) throws -> Date? { try row.decode(column: column, as: Date?.self) }
    func flag(_ column: String) throws -> Bool { try row.decode(column: column, as: Bool.self) }
    // The stored interval wins; the environment is only the value it starts with.
    let hours: Int? = try row.decode(column: "interval_hours", as: Int?.self) ?? initialHours
    let success = try date("last_success_at")
    let failed = try date("last_failure_at")
    var state = BackupState.of(intervalHours: hours, since: try row.decode(column: "since", as: Date.self),
                               lastSuccess: success, lastFailure: failed, now: Date())
    var failure = state == .failed ? try row.decode(column: "failure", as: String?.self) : nil
    let target = try row.decode(column: "target", as: String.self)
    var upload = BackupUploadState()
    if target != "none", try row.decode(column: "latest_name", as: String?.self) != nil {
        if try flag("uploading") {
            upload.state = "running"
        } else if let at = try date("upload_failed_at") {
            upload = BackupUploadState(state: "failed", failure: try row.decode(column: "upload_failure", as: String?.self), at: iso(at))
            if state == .ok { state = .failed; failure = "upload" }
        } else if try flag("copied") {
            upload = BackupUploadState(state: "done", failure: nil, at: try date("uploaded_at").map(iso))
        } else {
            upload.state = "pending"
        }
    }
    var space: BackupSpace?
    let short = failure == "space"
    if try short || flag("space_low"), let place = try row.decode(column: "space_place", as: String?.self),
       let free = try row.decode(column: "space_free_bytes", as: Int64?.self),
       let needed = try row.decode(column: "space_needed_bytes", as: Int64?.self) {
        space = BackupSpace(state: short ? "short" : "low", place: place, free_bytes: free, needed_bytes: needed)
    }
    return BackupStatusResponse(state: state, failure: failure, interval_hours: hours, last_success_at: success.map(iso),
                                last_failure_at: failed.map(iso), requested: try flag("requested"), running: try flag("running"),
                                last_excluded: try row.decode(column: "latest_excluded", as: String.self).split(separator: ",").map(String.init),
                                target: target, upload: upload, space: space,
                                keep_local: try row.decode(column: "keep_local", as: Int?.self) ?? keepLocal,
                                retention: BackupRetention(mode: try row.decode(column: "retention", as: String.self),
                                                           keep_all_days: try row.decode(column: "keep_all_days", as: Int.self),
                                                           keep_daily_months: try row.decode(column: "keep_daily_months", as: Int.self),
                                                           keep_monthly_years: try row.decode(column: "keep_monthly_years", as: Int.self)),
                                repository: try flag("confirmed") ? "active" : try flag("has_password") ? "pending" : "off",
                                earlier_copy: try row.decode(column: "plain_copy_name", as: String?.self),
                                retention_failure: try row.decode(column: "retention_failure", as: String?.self))
}

/// `GET /api/v1/system/backup`, instance operator only. No paths or error texts of the server: those stay in the service log.
public func registerBackupStatusRoute(_ app: Application) {
    app.grouped("api", "v1", "system").grouped(SessionMiddleware(), RequireSession(operator: true)).get("backup") { req async throws -> BackupStatusResponse in
        try await loadBackupStatus(hours: req.application.backupIntervalHours, keepLocal: req.application.backupKeep, on: req.db(.psql))
    }
}

extension Application {
    private struct BackupKeepKey: StorageKey { typealias Value = Int }
    /// `BACKUP_KEEP`, the initial value of "keep on the server".
    public var backupKeep: Int {
        get { storage[BackupKeepKey.self] ?? 14 }
        set { storage[BackupKeepKey.self] = newValue }
    }
    private struct BackupIntervalKey: StorageKey { typealias Value = Int }
    /// `BACKUP_INTERVAL_HOURS` as set for the app when the stack runs a backup service; `nil`: no scheduled backup.
    public var backupIntervalHours: Int? {
        get { storage[BackupIntervalKey.self] }
        set { storage[BackupIntervalKey.self] = newValue }
    }
}
