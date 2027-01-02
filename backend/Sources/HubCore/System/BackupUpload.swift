import Fluent
import Foundation
import SQLKit
import Vapor

/// Card 2EB68EE8: copies the latest checked backup to the target the operator set (`App backup-upload`, its own service that mounts
/// the backup directory read-only). State lives in the database, so restarts and a second instance are safe. Nothing is deleted at
/// the target by this code, and a plain copy keeps the layout of the local backup, so deploy/restore.sh works on it.
/// With a confirmed repository password (card 79785115) the copy is a restic snapshot instead (BackupRepository.swift).
enum BackupUploadOutcome: Equatable, Sendable { case idle, uploaded(String), failed(String) }

/// Code the operator sees (`upload.failure`): `auth`, `host_key`, `unreachable`, `not_found`, `secret_key`, `local_file`, `error`.
struct BackupUploadFailure: Error {
    let code: String
    let detail: String

    static func of(_ error: any Error) -> BackupUploadFailure {
        if let failure = error as? BackupUploadFailure { return failure }
        if case ObjectStoreError.io(let text) = error {
            let code = if text.hasPrefix("s3 status 401") || text.hasPrefix("s3 status 403") { "auth" }
                else if text.hasPrefix("s3 status 404") { "not_found" }
                else if text.hasPrefix("s3 unreachable") { "unreachable" }
                else { "error" }
            return BackupUploadFailure(code: code, detail: text)
        }
        // Everything about local files is a CocoaError; the log names the reason and the path.
        if let file = error as? CocoaError {
            let posix = file.userInfo[NSUnderlyingErrorKey] as? POSIXError
            let reason = posix.map { String(cString: strerror($0.code.rawValue)) } ?? file.localizedDescription
            return local(reason, path: file.filePath ?? file.url?.path ?? "unknown")
        }
        if case ToolProcessError.launchFailed(let reason) = error {
            return BackupUploadFailure(code: "error", detail: "sftp not started: \(reason)")
        }
        // Errors of the HTTP client and the network below it.
        return BackupUploadFailure(code: "unreachable", detail: "\(type(of: error))")
    }

    static func local(_ reason: String, path: String) -> BackupUploadFailure {
        BackupUploadFailure(code: "local_file", detail: "\(reason): \(path)")
    }
}

struct BackupUploader: Sendable {
    let db: any SQLDatabase
    let directory: URL
    let secretKey: String?
    let logger: Logger
    /// Limit for reaching the repository and looking into it; an unreachable target must not hang the service.
    var targetTimeout: TimeInterval = 120
    /// Limit for a backup or the removal of old copies.
    var transferTimeout: TimeInterval = 12 * 3600
    /// Time limit of removing old copies at the target.
    var removalTimeout: TimeInterval = 12 * 3600

    /// Seconds between signs of life of a running copy; one silent for two minutes may be taken over.
    static let heartbeat = 30

    func runOnce() async throws -> BackupUploadOutcome {
        let settings = try await BackupSettings.load(db)
        guard settings.target != "none" else { return .idle }
        let outcome = try await copyLatest(settings)
        if settings.repositoryConfirmed { try await answerRelease() }
        return outcome
    }

    private func copyLatest(_ settings: BackupSettings) async throws -> BackupUploadOutcome {
        // One statement claims the work: the latest backup is not at this target yet, nobody else is on it, and a failure is either
        // 15 minutes old or older than the latest backup.
        guard let row = try await db.raw("""
            UPDATE backup_status SET upload_running_since = now()
            WHERE latest_name IS NOT NULL AND (upload_name IS DISTINCT FROM latest_name OR upload_revision IS DISTINCT FROM \(bind: settings.revision))
              AND (upload_running_since IS NULL OR upload_running_since < now() - interval '2 minutes')
              AND (upload_failed_at IS NULL OR upload_failed_at < now() - interval '15 minutes' OR upload_failed_at < last_success_at
                   OR upload_failed_at < release_requested_at)
            RETURNING latest_name
            """).first() else { return .idle }
        let name = try row.decode(column: "latest_name", as: String.self)
        let alive = Task { [db] in
            while !Task.isCancelled {
                try await Task.sleep(for: .seconds(Self.heartbeat))
                try await db.raw("UPDATE backup_status SET upload_running_since = now()").run()
            }
        }
        defer { alive.cancel() }
        do {
            if settings.repositoryConfirmed { try await snapshot(name, settings) } else { try await copy(name, settings) }
        } catch {
            let failure = BackupUploadFailure.of(error)
            logger.error("Backup \(name) not copied: \(failure.code) \(failure.detail)")
            // Settings saved meanwhile: that was a failure of the old target, try the new one at once.
            try await db.raw("""
                UPDATE backup_status SET upload_running_since = NULL,
                  upload_failed_at = CASE WHEN (SELECT revision FROM backup_settings) = \(bind: settings.revision) THEN now() END,
                  upload_failure = CASE WHEN (SELECT revision FROM backup_settings) = \(bind: settings.revision) THEN \(bind: failure.code) END
                """).run()
            return .failed(failure.code)
        }
        try await db.raw("""
            UPDATE backup_status SET upload_running_since = NULL, upload_name = \(bind: name), upload_revision = \(bind: settings.revision),
              uploaded_at = now(), upload_failed_at = NULL, upload_failure = NULL
            """).run()
        // No more signs of life: removing old copies is not the copy the app shows as running.
        alive.cancel()
        logger.info("Backup \(name) copied to the \(settings.target) target")
        if settings.repositoryConfirmed, settings.retention.mode == "staged" { try await applyRetention() }
        return .uploaded(name)
    }

    /// One snapshot of the checked backup. Nothing is written while the clock is behind the newest copy: that would sort the new
    /// one behind the old ones and the retention would remove it.
    private func snapshot(_ name: String, _ settings: BackupSettings) async throws {
        guard name.range(of: "^[0-9]{4}-[0-9]{2}-[0-9]{2}_[0-9]{6}$", options: .regularExpression) != nil else {
            throw BackupUploadFailure(code: "error", detail: "unexpected backup name")
        }
        let folder = directory.appendingPathComponent(name).resolvingSymlinksInPath()
        _ = try Self.files(in: folder)
        let repository = try settings.repository(SecretBox(secretKey: secretKey, info: BackupSettings.secretInfo))
        let tag = settings.snapshotTag
        let (_, hostKey) = try await repository.session { restic in
            try await restic.create(timeout: targetTimeout)
            try await restic.unlock(timeout: targetTimeout)
            let existing = try await restic.snapshots(of: tag, timeout: targetTimeout)
            try await checkClock(existing)
            try await suspendRetentionAfterAJump(existing, settings)
            try await restic.run(["backup", "--quiet", "--host", tag, "--tag", tag, "--group-by", "host,tags", folder.path], timeout: transferTimeout)
        }
        try await remember(hostKey, settings)
    }

    /// Five minutes of difference between clocks are normal.
    private func checkClock(_ snapshots: [ResticSnapshot]) async throws {
        guard let row = try await db.raw("SELECT now() AS now").first() else { return }
        let now = min(Date(), try row.decode(column: "now", as: Date.self))
        if let newest = snapshots.compactMap(\.date).max(), newest > now.addingTimeInterval(300) {
            throw BackupUploadFailure(code: "clock", detail: "the clock is behind the newest copy at the target")
        }
    }

    /// Retention counts from the newest copy, so a clock that runs far ahead would make every earlier one look old. A gap that
    /// long before a new copy therefore stops removing until the operator looks at the count and confirms again. Written before
    /// the copy, so an abort in between changes nothing.
    private func suspendRetentionAfterAJump(_ snapshots: [ResticSnapshot], _ settings: BackupSettings) async throws {
        guard settings.retention.mode == "staged", let newest = snapshots.compactMap(\.date).max() else { return }
        let normal = max(7, settings.retention.keep_all_days) * 86_400
        guard Date().timeIntervalSince(newest) > Double(max(normal, 3 * (settings.intervalHours ?? 24) * 3600)) else { return }
        logger.warning("Long gap since the newest copy at the target: retention is switched off until it is confirmed again")
        try await db.raw("UPDATE backup_settings SET retention = 'never'").run()
        try await db.raw("UPDATE backup_status SET retention_failure = 'clock'").run()
        try await AuditLog.record(AuditEvent(action: "backup.retention.suspend", subjectType: "backup"), on: db)
    }

    /// Trust on first use: the server key of the first successful login is required from then on.
    private func remember(_ hostKey: String?, _ settings: BackupSettings) async throws {
        guard let hostKey, !hostKey.isEmpty else { return }
        try await db.raw("UPDATE backup_settings SET host_key = \(bind: hostKey) WHERE host_key IS NULL AND revision = \(bind: settings.revision)").run()
    }

    /// Runs only after a copy that arrived, with the settings as they are now. Each removal is written down before restic does it.
    private func applyRetention() async throws {
        let settings = try await BackupSettings.load(db)
        guard settings.retention.mode == "staged" else { return }
        do {
            let repository = try settings.repository(SecretBox(secretKey: secretKey, info: BackupSettings.secretInfo))
            let tag = settings.snapshotTag
            _ = try await repository.session { restic in
                try await restic.unlock(timeout: targetTimeout)
                try await checkClock(restic.snapshots(of: tag, timeout: targetTimeout))
                let plan = try await restic.preview(of: tag, settings.retention, timeout: targetTimeout)
                // A retention never takes the last copy.
                guard !plan.remove.isEmpty, !plan.keep.isEmpty else { return }
                for old in plan.remove {
                    let taken = old.date.map(iso) ?? old.time
                    logger.info("Removing the copy \(old.short_id) of \(taken) at the target (retention)")
                    try await AuditLog.record(AuditEvent(action: "backup.copy.remove", subjectType: "backup", subjectID: old.short_id,
                                                         meta: ["taken_at": .safe(taken)]), on: db)
                }
                try await restic.forget(of: tag, settings.retention, timeout: removalTimeout)
            }
            try await db.raw("UPDATE backup_status SET retention_failure = NULL").run()
        } catch {
            let failure = BackupUploadFailure.of(error)
            logger.error("Old copies not removed: \(failure.code) \(failure.detail)")
            try await db.raw("UPDATE backup_status SET retention_failure = \(bind: failure.code)").run()
        }
    }

    /// The backup service wants to remove the backup on the server before it writes the next one. It may, when the latest one
    /// is a snapshot at the target that answers right now.
    private func answerRelease() async throws {
        let settings = try await BackupSettings.load(db)
        guard settings.repositoryConfirmed, let row = try await db.raw("""
            SELECT latest_name FROM backup_status
            WHERE release_requested_at > coalesce(released_at, '-infinity') AND upload_name = latest_name
              AND upload_revision = \(bind: settings.revision)
            """).first() else { return }
        let name = try row.decode(column: "latest_name", as: String.self)
        do {
            let repository = try settings.repository(SecretBox(secretKey: secretKey, info: BackupSettings.secretInfo))
            let (found, _) = try await repository.session { restic in
                try await restic.snapshots(of: settings.snapshotTag, timeout: targetTimeout).contains { $0.paths.contains { $0.hasSuffix("/" + name) } }
            }
            guard found else {
                // Removed or never there: copy it again.
                try await db.raw("UPDATE backup_status SET upload_name = NULL").run()
                return
            }
            try await db.raw("UPDATE backup_status SET released_at = now() WHERE latest_name = \(bind: name)").run()
        } catch {
            let failure = BackupUploadFailure.of(error)
            logger.warning("Copy at the target not confirmed: \(failure.code) \(failure.detail)")
        }
    }

    /// Files of a backup, relative paths; the two manifest files last, so their presence means the copy is complete.
    static func files(in folder: URL) throws -> [String] {
        let root = folder.standardizedFileURL.resolvingSymlinksInPath()
        guard let all = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey]) else {
            throw BackupUploadFailure.local("backup directory not readable", path: root.path)
        }
        var out: [String] = []
        for case let url as URL in all where try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true {
            out.append(String(url.resolvingSymlinksInPath().path.dropFirst(root.path.count + 1)))
        }
        guard out.contains("db.dump") else { throw BackupUploadFailure(code: "error", detail: "no db.dump in the backup directory") }
        return out.sorted { (($0.hasPrefix("manifest.") ? 1 : 0), $0) < (($1.hasPrefix("manifest.") ? 1 : 0), $1) }
    }

    private func copy(_ name: String, _ settings: BackupSettings) async throws {
        guard name.range(of: "^[0-9]{4}-[0-9]{2}-[0-9]{2}_[0-9]{6}$", options: .regularExpression) != nil else {
            throw BackupUploadFailure(code: "error", detail: "unexpected backup name")
        }
        guard let box = SecretBox(secretKey: secretKey, info: BackupSettings.secretInfo), let sealed = settings.secret,
              let secret = try? box.open(sealed, aad: BackupSettings.secretAAD) else {
            throw BackupUploadFailure(code: "secret_key", detail: "stored secret cannot be opened with SECRET_KEY")
        }
        let folder = directory.appendingPathComponent(name)
        let files = try Self.files(in: folder)
        if let t = settings.config.s3, settings.target == "s3" {
            let store = S3ObjectStore(S3Config(endpoint: t.endpoint, region: t.region, bucket: t.bucket, accessKey: t.access_key, secretKey: secret))
            for file in files {
                try await store.upload(file: folder.appendingPathComponent(file), to: [t.prefix, name, file].filter { !$0.isEmpty }.joined(separator: "/"))
            }
        } else if let t = settings.config.sftp, settings.target == "sftp" {
            let base = t.path.isEmpty ? name : "\(t.path)/\(name)"
            var folders = Set<String>()
            for path in files.map({ "\(base)/\($0)" }) {
                var parts = path.split(separator: "/", omittingEmptySubsequences: false).dropLast()
                while let last = parts.last, !last.isEmpty { folders.insert(parts.joined(separator: "/")); parts = parts.dropLast() }
            }
            // `-`: a folder that exists already is fine.
            var commands = folders.sorted().map { "-mkdir \"\($0)\"" }
            for file in files {
                let local = folder.appendingPathComponent(file).path
                guard !"\(local)\(file)".contains(where: "\"\\*?[]{}\n\r".contains) else { throw BackupUploadFailure(code: "error", detail: "unexpected file name") }
                commands.append("put \"\(local)\" \"\(base)/\(file)\"")
            }
            let hostKey = try await BackupSFTP(target: t, secret: secret, hostKey: settings.hostKey).run(commands)
            // Trust on first use: the server key of the first successful login is required from then on.
            try await db.raw("UPDATE backup_settings SET host_key = \(bind: hostKey) WHERE host_key IS NULL AND revision = \(bind: settings.revision)").run()
        } else {
            throw BackupUploadFailure(code: "error", detail: "target incomplete")
        }
    }
}

/// One `sftp` batch (OpenSSH, its own process). Password through SSH_ASKPASS, a key as a file that lives as long as the call.
struct BackupSFTP: Sendable {
    let target: BackupSFTPTarget
    let secret: String
    /// known_hosts lines; `nil`: accept the key of this first connection.
    let hostKey: String?

    /// In the image (/tmp is mounted noexec there); elsewhere a copy next to the other work files.
    private static let askpass = "/usr/local/bin/labhub-askpass"

    /// Returns the known_hosts lines of the server.
    @discardableResult
    func run(_ commands: [String]) async throws -> String {
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("lh-sftp-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: work) }
        let ssh = try connection(in: work)
        let batch = work.appendingPathComponent("batch").path
        guard FileManager.default.createFile(atPath: batch, contents: Data((commands.joined(separator: "\n") + "\n").utf8)) else {
            throw BackupUploadFailure.local("work directory not writable", path: batch)
        }
        let host = target.host.contains(":") ? "[\(target.host)]" : target.host
        // -o before -b: ssh keeps the first value, and -b would switch password prompts off.
        let arguments = ssh.arguments + ["-P", "\(target.port)", "-b", batch, "--", "\(target.user)@\(host)"]
        let result = try await ToolProcess.run("sftp", arguments, workDir: work, timeout: 12 * 3600, environment: ssh.environment, inheritEnvironment: false)
        guard result.exitCode == 0, !result.timedOut else { throw Self.failure(result.stderr) }
        return (try? String(contentsOf: ssh.knownHosts, encoding: .utf8)) ?? ""
    }

    /// Options and environment that `sftp` and `ssh` (for restic) share; the files go into `work`.
    func connection(in work: URL) throws -> (arguments: [String], environment: [String: String], knownHosts: URL) {
        func write(_ name: String, _ content: String, mode: Int = 0o600) throws -> String {
            let path = work.appendingPathComponent(name).path
            guard FileManager.default.createFile(atPath: path, contents: Data(content.utf8), attributes: [.posixPermissions: mode]) else {
                throw BackupUploadFailure.local("work directory not writable", path: path)
            }
            return path
        }
        let knownHosts = try write("known_hosts", hostKey ?? "")
        var options = ["BatchMode=no", "StrictHostKeyChecking=\(hostKey == nil ? "accept-new" : "yes")", "UserKnownHostsFile=\(knownHosts)",
                       "GlobalKnownHostsFile=/dev/null", "HashKnownHosts=no", "UpdateHostKeys=no", "ConnectTimeout=20", "ServerAliveInterval=15",
                       "ServerAliveCountMax=4", "NumberOfPasswordPrompts=1", "IdentityAgent=none"]
        var environment: [String: String] = [:]
        var identity: [String] = []
        if target.auth == "key" {
            let key = try write("key", secret.replacingOccurrences(of: "\r\n", with: "\n").trimmingCharacters(in: .whitespacesAndNewlines) + "\n")
            identity = ["-i", key]
            options += ["PreferredAuthentications=publickey", "IdentitiesOnly=yes", "PasswordAuthentication=no", "KbdInteractiveAuthentication=no"]
        } else {
            let script = FileManager.default.isExecutableFile(atPath: Self.askpass) ? Self.askpass
                : try write("askpass", "#!/bin/sh\nprintf '%s\\n' \"$LH_SSH_SECRET\"\n", mode: 0o700)
            environment = ["SSH_ASKPASS": script, "SSH_ASKPASS_REQUIRE": "force", "DISPLAY": "none", "LH_SSH_SECRET": secret]
            options += ["PreferredAuthentications=password,keyboard-interactive", "PubkeyAuthentication=no"]
        }
        return (["-F", "/dev/null"] + options.flatMap { ["-o", $0] } + identity, environment, URL(fileURLWithPath: knownHosts))
    }

    static func failure(_ stderr: String) -> BackupUploadFailure {
        let detail = String(stderr.split(separator: "\n").suffix(3).joined(separator: " | ").suffix(500))
        func has(_ needles: String...) -> Bool { needles.contains { stderr.localizedCaseInsensitiveContains($0) } }
        // `open local` and `stat local`: sftp itself could not read a file of the backup.
        let code = if has("open local", "stat local") { "local_file" }
            else if has("Host key verification failed", "REMOTE HOST IDENTIFICATION HAS CHANGED") { "host_key" }
            else if has("Permission denied (", "Authentication failed", "Too many authentication failures", "Load key") { "auth" }
            else if has("Connection refused", "Could not resolve", "timed out", "No route to host", "Network is unreachable", "Connection closed", "Connection reset") { "unreachable" }
            else if has("No such file or directory") { "not_found" }
            else { "error" }
        return BackupUploadFailure(code: code, detail: detail)
    }
}

/// `backup-upload [--once]`: waits for checked backups in `BACKUP_DIR` (/backups) and copies them to the configured target.
public struct BackupUploadCommand: AsyncCommand {
    public struct Signature: CommandSignature {
        @Flag(name: "once", help: "One pass, then exit (exit code 1 if the copy failed)")
        var once: Bool
        public init() {}
    }
    public var help: String { "Copies checked backups to the target set in the app." }
    public init() {}

    public func run(using context: CommandContext, signature: Signature) async throws {
        let app = context.application
        guard app.hubConfig != nil else { context.console.error("Database is not configured (DB_HOST)"); exit(1) }
        let env = ProcessInfo.processInfo.environment
        let secretKey = try HubConfig.value("SECRET_KEY", env)
        let uploader = BackupUploader(db: try sql(app.db(.psql)), directory: URL(fileURLWithPath: env["BACKUP_DIR"] ?? "/backups"),
                                      secretKey: secretKey, logger: app.logger)
        if signature.once {
            if case .failed = try await uploader.runOnce() { exit(1) }
            return
        }
        app.logger.info("backup-upload: waiting for backups in \(uploader.directory.path)")
        while !Task.isCancelled {
            // A database that is down or not migrated yet is no reason to end the service.
            do { _ = try await uploader.runOnce() } catch { app.logger.warning("backup-upload: \(String(reflecting: type(of: error)))") }
            try await Task.sleep(for: .seconds(10))
        }
    }
}
