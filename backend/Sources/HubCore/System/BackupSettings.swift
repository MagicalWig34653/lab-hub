import Fluent
import SQLKit
import Vapor

/// Card 2EB68EE8 (review 18.12.): the operator sets in the PWA where checked backups are copied to (S3 or SFTP), what a backup
/// contains, and starts one. The backup itself stays the service of the stack (deploy/swarm/backup-service.sh); it reads
/// `excluded` and `requested_at` from here. The copy to the target is done by `App backup-upload` (BackupUpload.swift).
struct CreateBackupSettings: AsyncMigration {
    let name = "028_backup_settings"
    /// One SQL script, also applied by scripts/test-backup-service.sh (the lines between the two markers).
    static let schema = """
        --settings-begin
        CREATE TABLE backup_settings (id boolean PRIMARY KEY DEFAULT true CHECK (id), excluded text NOT NULL DEFAULT '',
          target text NOT NULL DEFAULT 'none' CHECK (target IN ('none', 's3', 'sftp')), config text NOT NULL DEFAULT '{}',
          secret text, host_key text, revision integer NOT NULL DEFAULT 0);
        INSERT INTO backup_settings DEFAULT VALUES;
        ALTER TABLE backup_status ADD COLUMN requested_at timestamptz, ADD COLUMN running_since timestamptz,
          ADD COLUMN latest_name text, ADD COLUMN latest_excluded text NOT NULL DEFAULT '',
          ADD COLUMN upload_name text, ADD COLUMN upload_revision integer, ADD COLUMN uploaded_at timestamptz,
          ADD COLUMN upload_failed_at timestamptz, ADD COLUMN upload_failure text, ADD COLUMN upload_running_since timestamptz;
        --settings-end
        """
    func prepare(on db: any Database) async throws {
        try await run(db, Self.schema.components(separatedBy: ";").map { $0.replacingOccurrences(of: "--settings-begin", with: "")
            .replacingOccurrences(of: "--settings-end", with: "").trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty })
    }
    func revert(on db: any Database) async throws {
        try await run(db, [
            "DROP TABLE backup_settings",
            """
            ALTER TABLE backup_status DROP COLUMN requested_at, DROP COLUMN running_since, DROP COLUMN latest_name,
              DROP COLUMN latest_excluded, DROP COLUMN upload_name, DROP COLUMN upload_revision, DROP COLUMN uploaded_at,
              DROP COLUMN upload_failed_at, DROP COLUMN upload_failure, DROP COLUMN upload_running_since
            """])
    }
}

struct BackupS3Target: Codable, Equatable, Sendable {
    var endpoint, region, bucket, prefix, access_key: String
}

struct BackupSFTPTarget: Codable, Equatable, Sendable {
    var host: String
    var port: Int
    var user: String
    var path: String
    /// `password` or `key` (private key without passphrase).
    var auth: String
}

struct BackupTargetConfig: Codable, Equatable, Sendable {
    var s3: BackupS3Target?
    var sftp: BackupSFTPTarget?
}

/// The one row of `backup_settings`: content and target, read by the app, the uploader and (the content) the backup service.
struct BackupSettings: Sendable {
    var excluded: [String]
    var target: String
    var config: BackupTargetConfig
    var secret: String?
    var hostKey: String?
    var revision: Int
    var intervalHours: Int?
    var keepLocal: Int?
    var retention = BackupRetention()
    var installationID = ""
    var repositorySecret: String?
    var repositoryConfirmed = false

    static let secretInfo = "backup-target v1"
    static let secretAAD = Data("backup-target".utf8)

    static func load(_ db: any SQLDatabase, forUpdate: Bool = false) async throws -> BackupSettings {
        let lock: SQLQueryString = forUpdate ? "FOR UPDATE" : ""
        guard let row = try await db.raw("SELECT excluded, target, config, secret, host_key, revision, interval_hours, keep_local, retention, keep_all_days, keep_daily_months, keep_monthly_years, installation_id::text AS installation_id, repository_secret, repository_confirmed_at IS NOT NULL AS confirmed FROM backup_settings \(lock)").first() else {
            throw HubError(.internalServerError, "internal_error")
        }
        return BackupSettings(excluded: try row.decode(column: "excluded", as: String.self).split(separator: ",").map(String.init),
                              target: try row.decode(column: "target", as: String.self),
                              config: try JSONDecoder().decode(BackupTargetConfig.self, from: Data(try row.decode(column: "config", as: String.self).utf8)),
                              secret: try row.decode(column: "secret", as: String?.self), hostKey: try row.decode(column: "host_key", as: String?.self),
                              revision: try row.decode(column: "revision", as: Int.self),
                              intervalHours: try row.decode(column: "interval_hours", as: Int?.self), keepLocal: try row.decode(column: "keep_local", as: Int?.self),
                              retention: BackupRetention(mode: try row.decode(column: "retention", as: String.self),
                                                         keep_all_days: try row.decode(column: "keep_all_days", as: Int.self),
                                                         keep_daily_months: try row.decode(column: "keep_daily_months", as: Int.self),
                                                         keep_monthly_years: try row.decode(column: "keep_monthly_years", as: Int.self)),
                              installationID: try row.decode(column: "installation_id", as: String.self),
                              repositorySecret: try row.decode(column: "repository_secret", as: String?.self),
                              repositoryConfirmed: try row.decode(column: "confirmed", as: Bool.self))
    }
}

struct BackupSettingsResponse: Content {
    let exclude: [String]
    let target: String
    let s3: BackupS3Target?
    let sftp: BackupSFTPTarget?
    let secret_set: Bool
    /// Hours between backups; `nil` when no backup service runs.
    let interval_hours: Int?
    /// Backups kept on the server without a target; with a repository it is always one.
    let keep_local: Int
    let retention: BackupRetention
    /// `off`, `pending` (password created, not confirmed) or `active`.
    let repository: String

    init(_ s: BackupSettings, application: Application) {
        exclude = s.excluded; target = s.target; s3 = s.config.s3; sftp = s.config.sftp; secret_set = s.secret != nil
        interval_hours = application.backupIntervalHours.map { s.intervalHours ?? $0 }
        keep_local = s.keepLocal ?? application.backupKeep
        retention = s.retention
        repository = s.repositoryState
    }
}

struct BackupSettingsInput: Content {
    var target: String
    var exclude: [String]
    var s3: BackupS3Target?
    var sftp: BackupSFTPTarget?
    /// S3 secret key, SFTP password or private key. Left out: the stored one stays (same destination only).
    var secret: String?
    /// Left out: the stored value stays.
    var interval_hours: Int?
    var keep_local: Int?
    var retention: BackupRetention?
    /// Needed to turn on or change a staged retention: the person has seen how many copies it removes.
    var retention_confirmed: Bool?

    /// Checked and trimmed target; only the chosen one is kept. The values reach `sftp` arguments and batch commands, hence the rules.
    func targetConfig() throws -> BackupTargetConfig {
        func plain(_ value: String, _ field: String, max: Int = 255, empty: Bool = false, forbidden: String = " ") throws -> String {
            let v = value.trimmingCharacters(in: .whitespaces)
            guard empty || !v.isEmpty else { throw HubError.invalid(field, "required") }
            guard v.utf8.count <= max, !v.hasPrefix("-"), !v.unicodeScalars.contains(where: { $0.value < 32 || $0.value == 127 }),
                  !v.contains(where: forbidden.contains) else { throw HubError.invalid(field) }
            return v
        }
        switch target {
        case "none":
            return BackupTargetConfig()
        case "s3":
            guard let t = s3 else { throw HubError.invalid("s3.endpoint", "required") }
            let endpoint = try plain(t.endpoint, "s3.endpoint")
            guard S3Config(endpoint: endpoint, bucket: "b", accessKey: "a", secretKey: "s").origin != nil else { throw HubError.invalid("s3.endpoint") }
            let bucket = try plain(t.bucket, "s3.bucket", max: 63)
            guard bucket.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == ".") }) else { throw HubError.invalid("s3.bucket") }
            let prefix = try plain(t.prefix.trimmingCharacters(in: CharacterSet(charactersIn: "/ ")), "s3.prefix", empty: true, forbidden: "")
            guard !prefix.split(separator: "/").contains("..") else { throw HubError.invalid("s3.prefix") }
            let region = t.region.trimmingCharacters(in: .whitespaces)
            return BackupTargetConfig(s3: BackupS3Target(endpoint: endpoint, region: region.isEmpty ? "us-east-1" : try plain(region, "s3.region", max: 63, forbidden: " /"),
                                                         bucket: bucket, prefix: prefix, access_key: try plain(t.access_key, "s3.access_key", forbidden: " /")))
        case "sftp":
            guard let t = sftp else { throw HubError.invalid("sftp.host", "required") }
            let host = try plain(t.host, "sftp.host", max: 253)
            guard host.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || ".-_:".contains($0)) }) else { throw HubError.invalid("sftp.host") }
            guard (1...65535).contains(t.port) else { throw HubError.invalid("sftp.port") }
            guard t.auth == "password" || t.auth == "key" else { throw HubError.invalid("sftp.auth") }
            return BackupTargetConfig(sftp: BackupSFTPTarget(host: host, port: t.port, user: try plain(t.user, "sftp.user", max: 64, forbidden: " @/\\\"'"),
                                                             path: try plain(t.path, "sftp.path", empty: true, forbidden: "\"'\\*?[]{}"), auth: t.auth))
        default:
            throw HubError.invalid("target")
        }
    }
}

extension Application {
    private struct BackupSecretBoxKey: StorageKey { typealias Value = SecretBox }
    var backupSecretBox: SecretBox? {
        get { storage[BackupSecretBoxKey.self] }
        set { storage[BackupSecretBoxKey.self] = newValue }
    }
}

/// The key the app seals the target's secret with (`SECRET_KEY`); without one, no secret can be saved.
public func configureBackupSecret(_ app: Application, environment: [String: String]) {
    app.backupSecretBox = SecretBox.fromEnvironment(environment, info: BackupSettings.secretInfo)
}

/// Who gets the stored secret. A changed value needs the secret again, so nobody can point it at another server and have it sent there.
private func credentialDestination(_ target: String, _ c: BackupTargetConfig) -> String {
    switch target {
    case "s3": "s3|\(c.s3?.endpoint ?? "")|\(c.s3?.access_key ?? "")"
    case "sftp": "sftp|\(c.sftp?.host ?? "")|\(c.sftp?.port ?? 0)|\(c.sftp?.user ?? "")|\(c.sftp?.auth ?? "")"
    default: "none"
    }
}

/// `parts`: what can be switched off, i.e. the data of each module (its tables carry its key as prefix) and the files. The base
/// data (accounts, companies, contacts, settings) is always in a backup. deploy/backup.sh knows the same names (`--without`).
private func save(_ input: BackupSettingsInput, parts: [String], actor: UUID, requestID: String, box: SecretBox?,
                  on db: any SQLDatabase) async throws -> BackupSettings {
    let wanted = Set(input.exclude)
    guard wanted.isSubset(of: parts) else { throw HubError.invalid("exclude") }
    let config = try input.targetConfig()
    let old = try await BackupSettings.load(db, forUpdate: true)
    var new = old
    new.target = input.target
    new.config = config
    new.excluded = parts.filter(wanted.contains)
    if let hours = input.interval_hours {
        guard (1...720).contains(hours) else { throw HubError.invalid("interval_hours") }
        new.intervalHours = hours
    }
    if let keep = input.keep_local {
        guard (1...999).contains(keep) else { throw HubError.invalid("keep_local") }
        new.keepLocal = keep
    }
    if let retention = try input.retention?.checked(), retention != old.retention {
        guard retention.mode == "never" || input.retention_confirmed == true else { throw HubError(.conflict, "backup_retention_unconfirmed") }
        new.retention = retention
    }
    let moved = credentialDestination(old.target, old.config) != credentialDestination(new.target, new.config)
    let secret = input.secret.flatMap { $0.isEmpty ? nil : $0 }
    if new.target == "none" {
        new.secret = nil
    } else if let secret {
        guard secret.utf8.count <= 16_384 else { throw HubError.invalid("secret") }
        if config.sftp?.auth == "key", !secret.contains("PRIVATE KEY") { throw HubError.invalid("secret", "invalid_key") }
        guard let box else { throw HubError.invalid("secret", "secret_key_missing") }
        new.secret = try box.seal(secret, aad: BackupSettings.secretAAD)
    } else if moved || old.secret == nil {
        throw HubError.invalid("secret", "required")
    }
    let sameServer = old.config.sftp?.host == config.sftp?.host && old.config.sftp?.port == config.sftp?.port
    if !sameServer { new.hostKey = nil }
    // A new revision copies the latest backup again; changing only the content does not.
    if moved || secret != nil || old.config != new.config { new.revision += 1 }
    let json = String(decoding: try JSONEncoder().encode(new.config), as: UTF8.self)
    try await db.raw("""
        UPDATE backup_settings SET excluded = \(bind: new.excluded.joined(separator: ",")), target = \(bind: new.target), config = \(bind: json),
          secret = \(bind: new.secret), host_key = \(bind: new.hostKey), revision = \(bind: new.revision),
          interval_hours = \(bind: new.intervalHours), keep_local = \(bind: new.keepLocal), retention = \(bind: new.retention.mode),
          keep_all_days = \(bind: new.retention.keep_all_days), keep_daily_months = \(bind: new.retention.keep_daily_months),
          keep_monthly_years = \(bind: new.retention.keep_monthly_years)
        """).run()
    // Saving is also the way to say "try again now".
    try await db.raw("UPDATE backup_status SET upload_failed_at = NULL, upload_failure = NULL").run()
    try await AuditLog.record(AuditEvent(action: "backup.settings.update", actor: actor, subjectType: "backup",
                                         meta: ["target": .safe(new.target)], requestID: requestID), on: db)
    return new
}

/// "Back up now", from the app and from the MCP tool `backup_run`.
func requestBackup(hours: Int?, actor: UUID, requestID: String, on db: any Database) async throws {
    guard hours != nil else { throw HubError(.conflict, "backup_off") }
    try await db.transaction { tx in
        let db = try sql(tx)
        // The backup service looks for this every few seconds and clears it when it starts.
        try await db.raw("UPDATE backup_status SET requested_at = coalesce(requested_at, now())").run()
        try await AuditLog.record(AuditEvent(action: "backup.run.request", actor: actor, subjectType: "backup", requestID: requestID), on: db)
    }
}

/// `GET`/`PUT /api/v1/system/backup/settings` and `POST /api/v1/system/backup/run`, instance operator only.
public func registerBackupSettingsRoutes(_ app: Application) {
    let system = app.grouped("api", "v1", "system", "backup").grouped(SessionMiddleware(), RequireSession(operator: true))
    system.get("settings") { req async throws -> BackupSettingsResponse in
        BackupSettingsResponse(try await BackupSettings.load(try sql(req.db(.psql))), application: req.application)
    }
    system.put("settings") { req async throws -> BackupSettingsResponse in
        let input = try req.content.decode(BackupSettingsInput.self)
        let actor = try req.requireAuth().user.id
        let box = req.application.backupSecretBox
        let parts = req.application.hubModules.modules.map(\.key) + ["files"]
        let saved = try await req.db(.psql).transaction { tx in
            try await save(input, parts: parts, actor: actor, requestID: req.requestId, box: box, on: try sql(tx))
        }
        return BackupSettingsResponse(saved, application: req.application)
    }
    system.post("run") { req async throws -> HTTPStatus in
        try await requestBackup(hours: req.application.backupIntervalHours, actor: try req.requireAuth().user.id, requestID: req.requestId, on: req.db(.psql))
        return .accepted
    }
    registerBackupRepositoryRoutes(system)
}
