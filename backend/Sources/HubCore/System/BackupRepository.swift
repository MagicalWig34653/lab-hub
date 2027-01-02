import Fluent
import Foundation
import SQLKit
import Vapor

/// Card 79785115: once the operator has confirmed the repository password, the copies to the target are snapshots of a restic
/// repository (encrypted, deduplicated, restic applies the retention). Until then the plain copy of card 2EB68EE8 goes on.
/// Interval and local count are stored here too; `NULL` means the value of the environment. Read by deploy/swarm/backup-service.sh.
struct CreateBackupRepository: AsyncMigration {
    let name = "037_backup_repository"
    /// One SQL script, also applied by scripts/test-backup-service.sh (the lines between the two markers).
    static let schema = """
        --repository-begin
        ALTER TABLE backup_settings ADD COLUMN interval_hours integer CHECK (interval_hours BETWEEN 1 AND 720),
          ADD COLUMN keep_local integer CHECK (keep_local BETWEEN 1 AND 999),
          ADD COLUMN retention text NOT NULL DEFAULT 'never' CHECK (retention IN ('never', 'staged')),
          ADD COLUMN keep_all_days integer NOT NULL DEFAULT 7 CHECK (keep_all_days BETWEEN 1 AND 365),
          ADD COLUMN keep_daily_months integer NOT NULL DEFAULT 1 CHECK (keep_daily_months BETWEEN 1 AND 60),
          ADD COLUMN keep_monthly_years integer NOT NULL DEFAULT 1 CHECK (keep_monthly_years BETWEEN 1 AND 20),
          ADD COLUMN installation_id uuid NOT NULL DEFAULT gen_random_uuid(),
          ADD COLUMN repository_secret text, ADD COLUMN repository_confirmed_at timestamptz;
        ALTER TABLE backup_status ADD COLUMN release_requested_at timestamptz, ADD COLUMN released_at timestamptz,
          ADD COLUMN plain_copy_name text, ADD COLUMN retention_failure text;
        ALTER TABLE backup_status DROP CONSTRAINT backup_status_failure_check,
          ADD CONSTRAINT backup_status_failure_check CHECK (failure IN ('backup', 'verify', 'space', 'clock'));
        --repository-end
        """
    func prepare(on db: any Database) async throws {
        try await run(db, Self.schema.components(separatedBy: ";").map { $0.replacingOccurrences(of: "--repository-begin", with: "")
            .replacingOccurrences(of: "--repository-end", with: "").trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty })
    }
    func revert(on db: any Database) async throws {
        try await run(db, [
            "UPDATE backup_status SET failure = 'backup' WHERE failure = 'clock'",
            """
            ALTER TABLE backup_status DROP COLUMN release_requested_at, DROP COLUMN released_at, DROP COLUMN plain_copy_name,
              DROP COLUMN retention_failure, DROP CONSTRAINT backup_status_failure_check,
              ADD CONSTRAINT backup_status_failure_check CHECK (failure IN ('backup', 'verify', 'space'))
            """,
            """
            ALTER TABLE backup_settings DROP COLUMN interval_hours, DROP COLUMN keep_local, DROP COLUMN retention,
              DROP COLUMN keep_all_days, DROP COLUMN keep_daily_months, DROP COLUMN keep_monthly_years, DROP COLUMN installation_id,
              DROP COLUMN repository_secret, DROP COLUMN repository_confirmed_at
            """])
    }
}

/// `never`: nothing is removed at the target. `staged`: everything of the last days, then one per day, then one per month.
struct BackupRetention: Codable, Equatable, Sendable {
    var mode = "never"
    var keep_all_days = 7
    var keep_daily_months = 1
    var keep_monthly_years = 1

    func checked() throws -> BackupRetention {
        guard mode == "never" || mode == "staged" else { throw HubError.invalid("retention.mode") }
        guard (1...365).contains(keep_all_days) else { throw HubError.invalid("retention.keep_all_days") }
        guard (1...60).contains(keep_daily_months) else { throw HubError.invalid("retention.keep_daily_months") }
        guard (1...20).contains(keep_monthly_years) else { throw HubError.invalid("retention.keep_monthly_years") }
        return self
    }

    /// `--keep-within*` counts from the newest snapshot, not from the clock of the server, so a wrong clock cannot empty the repository.
    var arguments: [String] {
        ["--keep-within", "\(keep_all_days)d", "--keep-within-daily", "\(keep_daily_months)m", "--keep-within-monthly", "\(keep_monthly_years)y"]
    }
}

struct ResticSnapshot: Decodable, Sendable {
    let short_id: String
    let time: String
    let paths: [String]

    /// restic writes nanoseconds, which the ISO parser does not take: the fraction is dropped.
    var date: Date? {
        ISO8601DateFormatter().date(from: time.replacingOccurrences(of: #"\.[0-9]+"#, with: "", options: .regularExpression))
    }
}

/// The repository at the target, through the `restic` program. One folder of its own below the folder of the operator, so plain
/// copies stay untouched. Every snapshot carries the id of this installation as host and tag; only those are ever removed.
struct ResticRepository: Sendable {
    static let folder = "lab-hub-repository"

    var target: String
    var config: BackupTargetConfig
    var secret: String
    var password: String
    var hostKey: String?

    /// Gives `body` a function that runs restic with access to the target; the key files live as long as the call.
    func session<T>(_ body: (ResticSession) async throws -> T) async throws -> (T, hostKey: String?) {
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("lh-restic-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: work) }
        var environment = ["RESTIC_PASSWORD": password, "HOME": work.path, "TMPDIR": work.path]
        var options: [String] = []
        let repository: String
        var knownHosts: URL?
        if let t = config.s3, target == "s3" {
            repository = "s3:\(t.endpoint.hasSuffix("/") ? String(t.endpoint.dropLast()) : t.endpoint)/\([t.bucket, t.prefix, Self.folder].filter { !$0.isEmpty }.joined(separator: "/"))"
            environment["AWS_ACCESS_KEY_ID"] = t.access_key
            environment["AWS_SECRET_ACCESS_KEY"] = secret
            environment["AWS_DEFAULT_REGION"] = t.region
        } else if let t = config.sftp, target == "sftp" {
            let ssh = try BackupSFTP(target: t, secret: secret, hostKey: hostKey).connection(in: work)
            environment.merge(ssh.environment) { $1 }
            knownHosts = ssh.knownHosts
            // restic splits this like a shell; host and user are checked for blanks and quotes when saved, the paths are ours.
            // `-o` itself is read as comma separated values, so the whole option is quoted (the password methods contain a comma).
            let command = ["ssh"] + ssh.arguments + ["-p", "\(t.port)", "-l", t.user, "-s", "--", t.host, "sftp"]
            options = ["-o", "\"sftp.command=" + command.map { "'\($0)'" }.joined(separator: " ") + "\""]
            repository = "sftp:target:" + (t.path.isEmpty ? Self.folder : "\(t.path)/\(Self.folder)")
        } else {
            throw BackupUploadFailure(code: "error", detail: "target incomplete")
        }
        let session = ResticSession(repository: repository, options: options, environment: environment, workDir: work)
        let value = try await body(session)
        return (value, knownHosts.flatMap { try? String(contentsOf: $0, encoding: .utf8) })
    }
}

struct ResticSession: Sendable {
    let repository: String
    let options: [String]
    let environment: [String: String]
    let workDir: URL

    /// Standard output; a failure is thrown with its code. The time limit matters: restic retries an unreachable S3 for minutes.
    @discardableResult
    func run(_ arguments: [String], timeout: TimeInterval, allow: Set<Int32> = []) async throws -> (out: String, code: Int32) {
        let result = try await ToolProcess.run("restic", ["--no-cache", "-r", repository] + options + arguments, workDir: workDir,
                                               timeout: timeout, environment: environment, inheritEnvironment: false, maxCapture: 32 << 20)
        if !result.timedOut, result.exitCode == 0 || allow.contains(result.exitCode) { return (result.stdout, result.exitCode) }
        if result.timedOut { throw BackupUploadFailure(code: "unreachable", detail: "no answer within \(Int(timeout)) s") }
        throw Self.failure(result.exitCode, result.stderr)
    }

    static func failure(_ exitCode: Int32, _ stderr: String) -> BackupUploadFailure {
        let detail = String(stderr.split(separator: "\n").suffix(4).joined(separator: " | ").suffix(500))
        func has(_ needles: String...) -> Bool { needles.contains { stderr.localizedCaseInsensitiveContains($0) } }
        let code: String
        if exitCode == 12 || has("wrong password or no key found") { code = "wrong_password" }
        else if exitCode == 11 { code = "locked" }
        else if has("Access Denied", "AccessDenied", "InvalidAccessKeyId", "SignatureDoesNotMatch", "403 Forbidden", "No such key") { code = "auth" }
        else if has("NoSuchBucket", "bucket does not exist") { code = "not_found" }
        else if has("dial tcp", "no such host", "i/o timeout") { code = "unreachable" }
        else { code = BackupSFTP.failure(stderr).code }
        return BackupUploadFailure(code: code, detail: detail)
    }

    /// Exit code 10: there is no repository at this place yet.
    func create(timeout: TimeInterval) async throws {
        if try await run(["cat", "config"], timeout: timeout, allow: [10]).code == 10 {
            try await run(["init"], timeout: timeout)
        }
    }

    /// Removes only locks whose process is gone (same host) or that are older than 30 minutes.
    func unlock(timeout: TimeInterval) async throws {
        try await run(["unlock"], timeout: timeout)
    }

    func snapshots(of tag: String, timeout: TimeInterval) async throws -> [ResticSnapshot] {
        let out = try await run(["snapshots", "--json", "--host", tag, "--tag", tag], timeout: timeout).out
        return try JSONDecoder().decode([ResticSnapshot].self, from: Data(out.utf8))
    }

    private struct ForgetGroup: Decodable { let keep: [ResticSnapshot]?; let remove: [ResticSnapshot]? }

    private func forgetArguments(_ tag: String, _ retention: BackupRetention) -> [String] {
        ["forget", "--json", "--host", tag, "--tag", tag, "--group-by", "host,tags"] + retention.arguments
    }

    /// What `forget` would keep and remove.
    func preview(of tag: String, _ retention: BackupRetention, timeout: TimeInterval) async throws -> (keep: [ResticSnapshot], remove: [ResticSnapshot]) {
        let out = try await run(forgetArguments(tag, retention) + ["--dry-run", "--no-lock"], timeout: timeout).out
        let line = out.split(separator: "\n").first { $0.hasPrefix("[") }.map(String.init) ?? "[]"
        let groups = try JSONDecoder().decode([ForgetGroup].self, from: Data(line.utf8))
        return (groups.flatMap { $0.keep ?? [] }, groups.flatMap { $0.remove ?? [] })
    }

    /// restic removes the snapshots and the data only they used.
    func forget(of tag: String, _ retention: BackupRetention, timeout: TimeInterval) async throws {
        try await run(forgetArguments(tag, retention) + ["--prune"], timeout: timeout)
    }
}

extension BackupSettings {
    static let repositoryAAD = Data("backup-repository".utf8)

    /// `off`: no password yet; `pending`: created, not confirmed; `active`: copies go into the repository.
    var repositoryState: String { repositoryConfirmed ? "active" : repositorySecret == nil ? "off" : "pending" }

    /// Host and tag of the snapshots of this installation.
    var snapshotTag: String { "lh-" + installationID.lowercased() }

    func repository(_ box: SecretBox?) throws -> ResticRepository {
        guard let box, let sealedTarget = secret, let sealed = repositorySecret,
              let targetSecret = try? box.open(sealedTarget, aad: Self.secretAAD), let password = try? box.open(sealed, aad: Self.repositoryAAD) else {
            throw BackupUploadFailure(code: "secret_key", detail: "stored secret cannot be opened with SECRET_KEY")
        }
        return ResticRepository(target: target, config: config, secret: targetSecret, password: password, hostKey: hostKey)
    }
}

/// `POST /api/v1/system/backup/repository`: the password of the repository, generated here and shown until it is confirmed.
struct BackupRepositoryPassword: Content { var password: String }

struct BackupRetentionPreview: Content {
    /// Copies at the target that the retention would remove at the next backup, and how many stay.
    let remove: Int
    let keep: Int
}

func registerBackupRepositoryRoutes(_ system: any RoutesBuilder) {
    system.post("repository") { req async throws -> Response in
        guard let box = req.application.backupSecretBox else { throw HubError.invalid("secret", "secret_key_missing") }
        let actor = try req.requireAuth().user.id
        let shown = try await req.db(.psql).transaction { tx -> BackupRepositoryPassword in
            let db = try sql(tx)
            let settings = try await BackupSettings.load(db, forUpdate: true)
            guard !settings.repositoryConfirmed else { throw HubError(.conflict, "backup_repository_active") }
            if let sealed = settings.repositorySecret, let password = try? box.open(sealed, aad: BackupSettings.repositoryAAD) {
                return BackupRepositoryPassword(password: password)
            }
            // 160 random bits in groups of letters and digits that are easy to type.
            let alphabet = Array("abcdefghijkmnpqrstuvwxyz23456789")
            var generator = SystemRandomNumberGenerator()
            let password = (0..<6).map { _ in String((0..<6).map { _ in alphabet.randomElement(using: &generator)! }) }.joined(separator: "-")
            try await db.raw("UPDATE backup_settings SET repository_secret = \(bind: try box.seal(password, aad: BackupSettings.repositoryAAD))").run()
            try await AuditLog.record(AuditEvent(action: "backup.repository.create", actor: actor, subjectType: "backup", requestID: req.requestId), on: db)
            return BackupRepositoryPassword(password: password)
        }
        let response = try await shown.encodeResponse(for: req)
        response.headers.replaceOrAdd(name: .cacheControl, value: "no-store")
        return response
    }
    system.post("repository", "confirm") { req async throws -> BackupSettingsResponse in
        guard let box = req.application.backupSecretBox else { throw HubError.invalid("secret", "secret_key_missing") }
        let input = try req.content.decode(BackupRepositoryPassword.self)
        let actor = try req.requireAuth().user.id
        return try await req.db(.psql).transaction { tx in
            let db = try sql(tx)
            var settings = try await BackupSettings.load(db, forUpdate: true)
            guard let sealed = settings.repositorySecret, let password = try? box.open(sealed, aad: BackupSettings.repositoryAAD),
                  password == input.password.trimmingCharacters(in: .whitespacesAndNewlines) else { throw HubError.invalid("password") }
            if !settings.repositoryConfirmed {
                // A new revision: the latest backup goes into the repository. The plain copies made so far stay where they are.
                try await db.raw("UPDATE backup_status SET plain_copy_name = upload_name, upload_failed_at = NULL, upload_failure = NULL").run()
                try await db.raw("UPDATE backup_settings SET repository_confirmed_at = now(), revision = revision + 1").run()
                try await AuditLog.record(AuditEvent(action: "backup.repository.confirm", actor: actor, subjectType: "backup", requestID: req.requestId), on: db)
                settings = try await BackupSettings.load(db)
            }
            return BackupSettingsResponse(settings, application: req.application)
        }
    }
    system.post("retention", "preview") { req async throws -> BackupRetentionPreview in
        let retention = try req.content.decode(BackupRetention.self).checked()
        let settings = try await BackupSettings.load(try sql(req.db(.psql)))
        guard settings.repositoryConfirmed, settings.target != "none", retention.mode == "staged" else { return BackupRetentionPreview(remove: 0, keep: 0) }
        do {
            let repository = try settings.repository(req.application.backupSecretBox)
            let (result, _) = try await repository.session { restic -> BackupRetentionPreview in
                // Nothing copied yet: nothing to remove.
                if try await restic.run(["cat", "config"], timeout: 60, allow: [10]).code == 10 { return BackupRetentionPreview(remove: 0, keep: 0) }
                let plan = try await restic.preview(of: settings.snapshotTag, retention, timeout: 60)
                return BackupRetentionPreview(remove: plan.remove.count, keep: plan.keep.count)
            }
            return result
        } catch let failure as BackupUploadFailure {
            req.logger.error("Retention preview: \(failure.code) \(failure.detail)")
            throw HubError(.badGateway, "backup_target_failed")
        }
    }
}
