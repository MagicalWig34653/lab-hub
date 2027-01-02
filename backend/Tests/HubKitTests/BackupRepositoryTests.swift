import Foundation
import SQLKit
import Vapor
import XCTest
@testable import HubCore
@testable import HubKit

/// Card 79785115: copies to the target go into a restic repository once the operator has confirmed its password; interval and
/// retention are stored settings. Runs against real servers (scripts/test-sftp-server.sh, scripts/test-s3-server.sh) and the
/// restic binary (PATH or LH_TEST_RESTIC_DIR is not needed: restic must be installed); skips visibly without them.
final class BackupRepositoryTests: AuthTestCase, @unchecked Sendable {
    static let secretKey = String(repeating: "k", count: 40)
    static let name = "2026-12-18_101010"
    static let files = ["db.dump": "dump-bytes", "objects/ab/cd/one": "first file", "manifest.hash": "abc", "manifest.sha256": "list"]
    var directory: URL!
    private var session: TestSession?

    override class func makeEnv() -> [String: String] {
        var env = super.makeEnv()
        env["SECRET_KEY"] = secretKey
        env["BACKUP_INTERVAL_HOURS"] = "24"
        env["BACKUP_KEEP"] = "14"
        return env
    }

    override func setUp() async throws {
        try await super.setUp()
        directory = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("lh-repo-\(UUID().uuidString)")
        try writeBackup(Self.name)
        try await db.raw("UPDATE backup_status SET last_success_at = now(), latest_name = \(bind: Self.name), latest_excluded = ''").run()
    }

    override func tearDown() async throws {
        if let directory { try? FileManager.default.removeItem(at: directory) }
        try await super.tearDown()
    }

    private func writeBackup(_ name: String, extra: Data? = nil) throws {
        for (path, content) in Self.files {
            let url = directory.appendingPathComponent(name).appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(content.utf8).write(to: url)
        }
        if let extra { try extra.write(to: directory.appendingPathComponent(name).appendingPathComponent("db.dump")) }
    }

    private func uploader(timeout: TimeInterval = 120, transfer: TimeInterval = 600, removal: TimeInterval = 600) -> BackupUploader {
        BackupUploader(db: app1.db(.psql) as! any SQLDatabase, directory: directory, secretKey: Self.secretKey, logger: app1.logger,
                       targetTimeout: timeout, transferTimeout: transfer, removalTimeout: removal)
    }

    private func operatorToken() async throws -> String {
        if let session { return session.token }
        let new = try await bootstrap(app1, VirtualAuthenticator())
        session = new
        return new.token
    }

    @discardableResult
    private func api(_ method: HTTPMethod, _ path: String, _ body: [String: Any]? = nil) async throws -> (status: HTTPStatus, json: [String: Any]) {
        let r = try await call(app1, method, "api/v1/system/backup\(path)", json: body, token: try await operatorToken())
        return (r.status, r.json)
    }

    /// A target as the operator saves it, and the password confirmation that switches it to the repository.
    private struct Target {
        var body: [String: Any]
        /// restic CLI access to the same repository, for arranging and checking.
        var repository: String
        var environment: [String: String]
        var options: [String]
    }

    private func s3() throws -> Target {
        let env = ProcessInfo.processInfo.environment
        guard let endpoint = env["LH_TEST_S3_ENDPOINT"], let region = env["LH_TEST_S3_REGION"], let bucket = env["LH_TEST_S3_BUCKET"],
              let access = env["LH_TEST_S3_ACCESS_KEY"], let secret = env["LH_TEST_S3_SECRET_KEY"] else {
            throw XCTSkip("S3 test server not configured (scripts/test-s3-server.sh)")
        }
        let prefix = "r-\(UUID().uuidString.lowercased())"
        return Target(body: ["target": "s3", "exclude": [], "secret": secret,
                             "s3": ["endpoint": endpoint, "region": region, "bucket": bucket, "prefix": prefix, "access_key": access]],
                      repository: "s3:\(endpoint)/\(bucket)/\(prefix)/\(ResticRepository.folder)",
                      environment: ["AWS_ACCESS_KEY_ID": access, "AWS_SECRET_ACCESS_KEY": secret, "AWS_DEFAULT_REGION": region], options: [])
    }

    private func sftp() throws -> Target {
        let env = ProcessInfo.processInfo.environment
        guard let host = env["LH_TEST_SFTP_HOST"], let port = env["LH_TEST_SFTP_PORT"].flatMap(Int.init), let user = env["LH_TEST_SFTP_USER"],
              let key = env["LH_TEST_SFTP_KEY_BASE64"].flatMap({ Data(base64Encoded: $0) }), let path = env["LH_TEST_SFTP_PATH"] else {
            throw XCTSkip("SFTP test server not configured (scripts/test-sftp-server.sh)")
        }
        let folder = "\(path)/r-\(UUID().uuidString.lowercased())"
        let keyFile = directory.appendingPathComponent("test-key")
        guard FileManager.default.createFile(atPath: keyFile.path, contents: key, attributes: [.posixPermissions: 0o600]) else {
            throw XCTSkip("cannot write the key")
        }
        let ssh = "ssh -F /dev/null -p \(port) -i \(keyFile.path) -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o IdentitiesOnly=yes -l \(user) \(host) -s sftp"
        return Target(body: ["target": "sftp", "exclude": [], "secret": String(decoding: key, as: UTF8.self),
                             "sftp": ["host": host, "port": port, "user": user, "path": folder, "auth": "key"]],
                      repository: "sftp:target:\(folder)/\(ResticRepository.folder)", environment: [:], options: ["-o", "sftp.command=\(ssh)"])
    }

    /// Saves the target and confirms the generated password; returns it.
    @discardableResult
    private func activate(_ target: Target, file: StaticString = #filePath, line: UInt = #line) async throws -> String {
        let saved = try await api(.PUT, "/settings", target.body)
        XCTAssertEqual(saved.status, .ok, "\(saved.json)", file: file, line: line)
        let created = try await api(.POST, "/repository")
        let password = try XCTUnwrap(created.json["password"] as? String, "\(created.json)", file: file, line: line)
        let confirmed = try await api(.POST, "/repository/confirm", ["password": password])
        XCTAssertEqual(confirmed.status, .ok, "\(confirmed.json)", file: file, line: line)
        return password
    }

    @discardableResult
    private func restic(_ target: Target, _ password: String, _ arguments: [String]) async throws -> String {
        var env = target.environment
        env["RESTIC_PASSWORD"] = password
        let result = try await ToolProcess.run("restic", ["--no-cache", "-r", target.repository] + target.options + arguments,
                                               workDir: directory, timeout: 120, environment: env, inheritEnvironment: false)
        XCTAssertEqual(result.exitCode, 0, result.stderr)
        return result.stdout
    }

    private struct Snapshot: Decodable { let paths: [String]; let tags: [String]?; let time: String; let short_id: String }

    private func snapshots(_ target: Target, _ password: String) async throws -> [Snapshot] {
        try JSONDecoder().decode([Snapshot].self, from: Data(try await restic(target, password, ["snapshots", "--json"]).utf8))
    }

    private func value(_ sqlText: String) async throws -> String {
        try await scalar(sqlText, as: String.self)
    }

    private func installationTag() async throws -> String {
        "lh-" + (try await value("SELECT installation_id::text AS v FROM backup_settings")).lowercased()
    }

    // MARK: settings

    func testStoredSettingsStartFromTheEnvironmentAndApplyWithoutRestart() async throws {
        var now = try await api(.GET, "/settings")
        XCTAssertEqual(now.json["interval_hours"] as? Int, 24, "\(now.json)")
        XCTAssertEqual(now.json["keep_local"] as? Int, 14)
        XCTAssertEqual(now.json["repository"] as? String, "off")
        XCTAssertEqual((now.json["retention"] as? [String: Any])?["mode"] as? String, "never", "existing installations never delete")

        let saved = try await api(.PUT, "/settings", ["target": "none", "exclude": [], "interval_hours": 6, "keep_local": 3])
        XCTAssertEqual(saved.status, .ok, "\(saved.json)")
        now = try await api(.GET, "/settings")
        XCTAssertEqual(now.json["interval_hours"] as? Int, 6)
        XCTAssertEqual(now.json["keep_local"] as? Int, 3)
        let status = try await api(.GET, "")
        XCTAssertEqual(status.json["interval_hours"] as? Int, 6, "the status follows the stored value")
        // The page of today saves without these fields: they stay.
        try await api(.PUT, "/settings", ["target": "none", "exclude": []])
        now = try await api(.GET, "/settings")
        XCTAssertEqual(now.json["interval_hours"] as? Int, 6)

        for bad in [["interval_hours": 0], ["interval_hours": 721], ["keep_local": 0]] {
            var body: [String: Any] = ["target": "none", "exclude": []]
            body.merge(bad) { $1 }
            let r = try await api(.PUT, "/settings", body)
            XCTAssertNotEqual(r.status, .ok, "\(bad)")
        }
    }

    func testPasswordMustBeConfirmedBeforeTheRepositoryIsUsed() async throws {
        let target = try s3()
        try await api(.PUT, "/settings", target.body)
        let created = try await api(.POST, "/repository")
        let password = try XCTUnwrap(created.json["password"] as? String, "\(created.json)")
        XCTAssertGreaterThanOrEqual(password.count, 32)
        let response = try await call(app1, .POST, "api/v1/system/backup/repository", token: try await operatorToken())
        XCTAssertEqual(response.headers.first(name: .cacheControl), "no-store", "the password is not kept by any cache")
        let wrong = try await api(.POST, "/repository/confirm", ["password": password + "x"])
        XCTAssertNotEqual(wrong.status, .ok)
        var now = try await api(.GET, "/settings")
        XCTAssertEqual(now.json["repository"] as? String, "pending")
        let again = try await api(.POST, "/repository")
        XCTAssertEqual(again.json["password"] as? String, password, "until it is confirmed the same one is shown")
        try await api(.POST, "/repository/confirm", ["password": password])
        now = try await api(.GET, "/settings")
        XCTAssertEqual(now.json["repository"] as? String, "active")
        let shown = try await api(.POST, "/repository")
        XCTAssertEqual(shown.status, .conflict, "never shown again")
        XCTAssertNil(shown.json["password"])
        let stored = try await value("SELECT repository_secret AS v FROM backup_settings")
        XCTAssertFalse(stored.contains(password), "sealed, not plain")
    }

    // MARK: copy

    private func copiesAndRestores(_ target: Target) async throws {
        let password = try await activate(target)
        var outcome = try await uploader().runOnce()
        XCTAssertEqual(outcome, .uploaded(Self.name))
        var list = try await snapshots(target, password)
        XCTAssertEqual(list.count, 1)
        XCTAssertTrue(list.first?.paths.first?.hasSuffix("/" + Self.name) == true, "\(list)")
        let tag = try await installationTag()
        XCTAssertEqual(list.first?.tags, [tag])
        outcome = try await uploader().runOnce()
        XCTAssertEqual(outcome, .idle)

        let out = directory.appendingPathComponent("restored")
        try await restic(target, password, ["restore", "latest", "--target", out.path])
        let restored = out.path + directory.appendingPathComponent(Self.name).resolvingSymlinksInPath().path
        for (path, content) in Self.files {
            XCTAssertEqual(try String(contentsOfFile: "\(restored)/\(path)", encoding: .utf8), content, path)
        }
        try writeBackup("2026-12-19_101010")
        try await db.raw("UPDATE backup_status SET latest_name = '2026-12-19_101010', last_success_at = now()").run()
        outcome = try await uploader().runOnce()
        XCTAssertEqual(outcome, .uploaded("2026-12-19_101010"))
        list = try await snapshots(target, password)
        XCTAssertEqual(list.count, 2, "retention 'never' keeps all")
    }

    func testS3CopyIsARepositorySnapshotThatRestores() async throws { try await copiesAndRestores(try s3()) }

    func testSFTPCopyIsARepositorySnapshotThatRestores() async throws {
        try await copiesAndRestores(try sftp())
        let hostKey = try await value("SELECT coalesce(host_key, '') AS v FROM backup_settings")
        XCTAssertTrue(hostKey.contains("ssh-"), "the server key of the first login is kept")
    }

    func testSFTPWithAPassword() async throws {
        var target = try sftp()
        var body = target.body
        var server = body["sftp"] as! [String: Any]
        server["auth"] = "password"
        body["sftp"] = server
        body["secret"] = ProcessInfo.processInfo.environment["LH_TEST_SFTP_PASSWORD"]
        target.body = body
        try await activate(target)
        let outcome = try await uploader().runOnce()
        XCTAssertEqual(outcome, .uploaded(Self.name))
    }

    func testSwitchingAnExistingInstallationLeavesTheEarlierCopies() async throws {
        let target = try s3()
        try await api(.PUT, "/settings", target.body)
        var outcome = try await uploader().runOnce()
        XCTAssertEqual(outcome, .uploaded(Self.name), "a plain copy, as before")
        let s3 = target.body["s3"] as! [String: Any]
        let store = S3ObjectStore(S3Config(endpoint: s3["endpoint"] as! String, region: s3["region"] as! String, bucket: s3["bucket"] as! String,
                                           accessKey: s3["access_key"] as! String, secretKey: target.body["secret"] as! String))
        let plain = "\(s3["prefix"] as! String)/\(Self.name)/"
        let before = try await store.list(prefix: plain).map(\.key).sorted()
        XCTAssertEqual(before.count, Self.files.count)

        let created = try await api(.POST, "/repository")
        try await api(.POST, "/repository/confirm", ["password": try XCTUnwrap(created.json["password"] as? String)])
        outcome = try await uploader().runOnce()
        XCTAssertEqual(outcome, .uploaded(Self.name), "the latest backup goes into the repository")
        let after = try await store.list(prefix: plain).map(\.key).sorted()
        XCTAssertEqual(after, before)
        let status = try await api(.GET, "")
        XCTAssertEqual(status.json["earlier_copy"] as? String, Self.name, "\(status.json)")
    }

    // MARK: restore on an empty server

    /// The real scripts: deploy/backup.sh, the uploader, deploy/restore-from-target.sh and deploy/restore.sh into an empty database.
    /// PostgreSQL client tools from PATH, otherwise the postgres image (LH_PG_IMAGE, needs docker).
    private func script(_ name: String, _ arguments: [String], _ extra: [String: String]) async throws {
        let process = ProcessInfo.processInfo.environment
        func tool(_ tool: String) -> Bool {
            (process["PATH"] ?? "").split(separator: ":").contains { FileManager.default.isExecutableFile(atPath: "\($0)/\(tool)") }
        }
        var env = ["DB_HOST": process["TEST_DB_HOST"] ?? "127.0.0.1", "DB_PORT": process["TEST_DB_PORT"] ?? "15432",
                   "DB_USER": process["TEST_DB_USER"] ?? "labhub", "DB_PASSWORD": process["TEST_DB_PASSWORD"] ?? "devtest-pw",
                   "DB_NAME": process["TEST_DB_NAME"] ?? "labhub"]
        if !tool("pg_dump") {
            guard tool("docker") else { throw XCTSkip("neither pg_dump nor docker for the restore test") }
            env["LH_PG_IMAGE"] = "postgres:17"
        }
        env.merge(extra) { $1 }
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../..").standardizedFileURL
        let result = try await ToolProcess.run("bash", [name.hasPrefix("/") ? name : root.appendingPathComponent("deploy/\(name)").path] + arguments, workDir: directory,
                                               timeout: 300, environment: env)
        XCTAssertEqual(result.exitCode, 0, "\(name): \(result.stdout)\n\(result.stderr)")
    }

    private func restoresOnAnEmptyServer(_ target: Target) async throws {
        let password = try await activate(target)
        let name = "2026-12-20_101010"
        try await db.raw("UPDATE backup_settings SET retention = 'staged'").run()
        let objects = directory.appendingPathComponent("store/ab")
        try FileManager.default.createDirectory(at: objects, withIntermediateDirectories: true)
        try Data("a stored document".utf8).write(to: objects.appendingPathComponent("one"))
        try await script("backup.sh", ["--out", directory.appendingPathComponent(name).path, "--objects", directory.appendingPathComponent("store").path],
                         ["LH_DUMP_UNCOMPRESSED": "1"])
        let original = try await scalar("SELECT installation_id::text AS v FROM backup_settings", as: String.self)
        try await db.raw("UPDATE backup_status SET latest_name = \(bind: name), last_success_at = now()").run()
        let outcome = try await uploader().runOnce()
        XCTAssertEqual(outcome, .uploaded(name))
        // Total loss: the folder on the server is gone, only the target and the password are left.
        try FileManager.default.removeItem(at: directory.appendingPathComponent(name))

        let passwordFile = directory.appendingPathComponent("password")
        try Data(password.utf8).write(to: passwordFile)
        let fetched = directory.appendingPathComponent("fetched")
        var arguments = ["--repository", target.repository, "--password-file", passwordFile.path, "--out", fetched.path]
        if target.repository.hasPrefix("sftp:") {
            let env = ProcessInfo.processInfo.environment
            let folder = (target.body["sftp"] as! [String: Any])["path"] as! String
            arguments = ["--repository", "sftp:\(env["LH_TEST_SFTP_USER"]!)@\(env["LH_TEST_SFTP_HOST"]!):\(folder)/\(ResticRepository.folder)",
                         "--password-file", passwordFile.path, "--out", fetched.path,
                         "--ssh-key", directory.appendingPathComponent("test-key").path, "--ssh-port", env["LH_TEST_SFTP_PORT"]!]
        }
        try await script("restore-from-target.sh", arguments, target.environment)
        let database = "lh_restore_\(UUID().uuidString.prefix(8).lowercased())"
        try await db.raw("CREATE DATABASE \(unsafeRaw: database)").run()
        let restored = directory.appendingPathComponent("restored-store")
        try await script("restore.sh", [fetched.path, "--db", database, "--objects", restored.path], [:])
        XCTAssertEqual(try String(contentsOf: restored.appendingPathComponent("ab/one"), encoding: .utf8), "a stored document")
        // The restored database is the one that was saved: the setting made above is in it.
        let check = directory.appendingPathComponent("check.sh")
        try Data("""
            . "$1"; lh_db_init
            [ "$(lh_sql \(database) "SELECT count(*) FROM users")" = 1 ] && [ "$(lh_sql \(database) "SELECT repository_confirmed_at IS NOT NULL FROM backup_settings")" = t ]

            # A restored copy is not allowed to remove anything, and what it saves is not mixed with the original.
            [ "$(lh_sql \(database) "SELECT retention || ' ' || (installation_id <> '\(original)')::text FROM backup_settings")" = "never true" ]

            """.utf8).write(to: check)
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../..").standardizedFileURL
        try await script(check.path, [root.appendingPathComponent("deploy/backup-common.sh").path], [:])
        try await db.raw("DROP DATABASE \(unsafeRaw: database) WITH (FORCE)").run()
    }

    func testE2E_s3BackupRestoresOnAnEmptyServer() async throws { try await restoresOnAnEmptyServer(try s3()) }

    func testE2E_sftpBackupRestoresOnAnEmptyServer() async throws { try await restoresOnAnEmptyServer(try sftp()) }

    // MARK: retention

    private let staged: [String: Any] = ["mode": "staged", "keep_all_days": 7, "keep_daily_months": 1, "keep_monthly_years": 1]

    private func stagedBody(_ target: Target, confirmed: Bool = true) -> [String: Any] {
        var body = target.body
        body.removeValue(forKey: "secret")
        body["retention"] = staged
        if confirmed { body["retention_confirmed"] = true }
        return body
    }

    /// Snapshots of this installation, of another one in the same repository, and of long ago.
    private func seedHistory(_ target: Target, _ password: String) async throws {
        let tag = try await installationTag()
        let file = directory.appendingPathComponent("seed")
        try Data("seed".utf8).write(to: file)
        for time in ["2020-01-01 10:00:00", "2020-01-01 11:00:00", "2020-01-02 10:00:00"] {
            try await restic(target, password, ["backup", "--time", time, "--host", tag, "--tag", tag, file.path])
        }
        try await restic(target, password, ["backup", "--time", "2019-05-05 10:00:00", "--host", "lh-other", "--tag", "lh-other", file.path])
    }

    func testStagedRetentionShowsTheCountAsksAndLogsEveryRemoval() async throws {
        let target = try s3()
        let password = try await activate(target)
        var outcome = try await uploader().runOnce()
        XCTAssertEqual(outcome, .uploaded(Self.name))
        try await seedHistory(target, password)

        let preview = try await api(.POST, "/retention/preview", staged)
        XCTAssertEqual(preview.status, .ok, "\(preview.json)")
        XCTAssertEqual(preview.json["remove"] as? Int, 3, "\(preview.json)")
        XCTAssertEqual(preview.json["keep"] as? Int, 1)
        let refused = try await api(.PUT, "/settings", stagedBody(target, confirmed: false))
        XCTAssertEqual(refused.status, .conflict, "\(refused.json)")
        let unchanged = try await snapshots(target, password).count
        XCTAssertEqual(unchanged, 5, "a preview removes nothing")
        let saved = try await api(.PUT, "/settings", stagedBody(target))
        XCTAssertEqual(saved.status, .ok, "\(saved.json)")

        try writeBackup("2026-12-19_101010")
        try await db.raw("UPDATE backup_status SET latest_name = '2026-12-19_101010', last_success_at = now()").run()
        outcome = try await uploader().runOnce()
        XCTAssertEqual(outcome, .uploaded("2026-12-19_101010"))
        let list = try await snapshots(target, password)
        XCTAssertEqual(list.count, 3, "two of this installation within 7 days, one of the other: \(list)")
        XCTAssertEqual(list.filter { $0.tags == ["lh-other"] }.count, 1, "the other installation is untouched")
        let logged = try await scalar("SELECT count(*) AS v FROM audit_log WHERE action = 'backup.copy.remove'", as: Int.self)
        XCTAssertEqual(logged, 3)
    }

    func testAClockBehindTheNewestCopyNeitherCopiesNorRemoves() async throws {
        let target = try s3()
        let password = try await activate(target)
        try await api(.PUT, "/settings", stagedBody(target))
        var outcome = try await uploader().runOnce()
        XCTAssertEqual(outcome, .uploaded(Self.name))
        try await seedHistory(target, password)
        let tag = try await installationTag()
        try await restic(target, password, ["backup", "--time", "2099-01-01 10:00:00", "--host", tag, "--tag", tag,
                                            directory.appendingPathComponent("seed").path])
        try writeBackup("2026-12-19_101010")
        try await db.raw("UPDATE backup_status SET latest_name = '2026-12-19_101010', last_success_at = now()").run()
        outcome = try await uploader().runOnce()
        XCTAssertEqual(outcome, .failed("clock"))
        let count = try await snapshots(target, password).count
        XCTAssertEqual(count, 6, "nothing added, nothing removed")
    }

    func testAClockFarAheadStopsRemovingUntilItIsConfirmedAgain() async throws {
        let target = try s3()
        let password = try await activate(target)
        try await api(.PUT, "/settings", stagedBody(target))
        // Only old copies at the target: to the uploader the time has jumped far ahead of them.
        try await restic(target, password, ["init"])
        try await seedHistory(target, password)
        let outcome = try await uploader().runOnce()
        XCTAssertEqual(outcome, .uploaded(Self.name))
        let count = try await snapshots(target, password).count
        XCTAssertEqual(count, 5, "the new copy is added, none is removed")
        let settings = try await api(.GET, "/settings")
        XCTAssertEqual((settings.json["retention"] as? [String: Any])?["mode"] as? String, "never", "\(settings.json)")
        let reason = try await scalar("SELECT retention_failure AS v FROM backup_status", as: String.self)
        XCTAssertEqual(reason, "clock")
        let logged = try await scalar("SELECT count(*) AS v FROM audit_log WHERE action = 'backup.retention.suspend'", as: Int.self)
        XCTAssertEqual(logged, 1)
    }

    // MARK: faults

    func testALeftOverLockIsRemoved() async throws {
        let target = try s3()
        let password = try await activate(target)
        var outcome = try await uploader().runOnce()
        XCTAssertEqual(outcome, .uploaded(Self.name))
        // A backup that is killed leaves its lock behind.
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["restic", "--no-cache", "-r", target.repository, "backup", "--stdin"]
        var env = target.environment
        env["RESTIC_PASSWORD"] = password
        env["PATH"] = ProcessInfo.processInfo.environment["PATH"]
        process.environment = env
        let input = Pipe()
        process.standardInput = input
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        var locks = ""
        for _ in 0..<60 where locks.isEmpty {
            try await Task.sleep(for: .milliseconds(500))
            locks = try await restic(target, password, ["--no-lock", "list", "locks"]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        kill(process.processIdentifier, SIGKILL)
        while process.isRunning { try await Task.sleep(for: .milliseconds(100)) }
        XCTAssertFalse(locks.isEmpty, "no lock to clean up")

        try await api(.PUT, "/settings", stagedBody(target))
        try writeBackup("2026-12-19_101010")
        try await db.raw("UPDATE backup_status SET latest_name = '2026-12-19_101010', last_success_at = now()").run()
        outcome = try await uploader().runOnce()
        XCTAssertEqual(outcome, .uploaded("2026-12-19_101010"))
        let left = try await restic(target, password, ["--no-lock", "list", "locks"])
        XCTAssertEqual(left.trimmingCharacters(in: .whitespacesAndNewlines), "")
        let failure = try await value("SELECT coalesce(retention_failure, '') AS v FROM backup_status")
        XCTAssertEqual(failure, "")
    }

    func testAnUnreachableTargetEndsWithinTheTimeLimit() async throws {
        var target = try s3()
        var body = target.body
        var s3 = body["s3"] as! [String: Any]
        s3["endpoint"] = "http://127.0.0.1:1"
        body["s3"] = s3
        target.body = body
        try await activate(target)
        let start = Date()
        let outcome = try await uploader(timeout: 5).runOnce()
        XCTAssertEqual(outcome, .failed("unreachable"))
        XCTAssertLessThan(Date().timeIntervalSince(start), 30)
    }

    func testAnAbortedCopyLeavesNoHalfSnapshotAndTheNextOneWorks() async throws {
        let target = try s3()
        let password = try await activate(target)
        var random = SystemRandomNumberGenerator()
        var big = Data(count: 64 << 20)
        big.withUnsafeMutableBytes { raw in
            let words = raw.bindMemory(to: UInt64.self)
            for i in words.indices { words[i] = random.next() }
        }
        try writeBackup(Self.name, extra: big)
        var outcome = try await uploader(transfer: 0.4).runOnce()
        XCTAssertEqual(outcome, .failed("unreachable"), "cut off by the time limit")
        var count = try await snapshots(target, password).count
        XCTAssertEqual(count, 0)
        try await db.raw("UPDATE backup_status SET upload_failed_at = now() - interval '16 minutes'").run()
        outcome = try await uploader().runOnce()
        XCTAssertEqual(outcome, .uploaded(Self.name))
        count = try await snapshots(target, password).count
        XCTAssertEqual(count, 1)
    }

    func testAnAbortedRemovalKeepsTheCopiesAndTheNextRunFinishesIt() async throws {
        let target = try s3()
        let password = try await activate(target)
        var outcome = try await uploader().runOnce()
        XCTAssertEqual(outcome, .uploaded(Self.name))
        try await seedHistory(target, password)
        try await api(.PUT, "/settings", stagedBody(target))

        try writeBackup("2026-12-19_101010")
        try await db.raw("UPDATE backup_status SET latest_name = '2026-12-19_101010', last_success_at = now()").run()
        // restic is killed while it removes: the time limit of that one step ends at once.
        outcome = try await uploader(removal: 0.01).runOnce()
        XCTAssertEqual(outcome, .uploaded("2026-12-19_101010"))
        var count = try await snapshots(target, password).count
        XCTAssertEqual(count, 6, "nothing is gone")
        let reason = try await scalar("SELECT retention_failure AS v FROM backup_status", as: String.self)
        XCTAssertEqual(reason, "unreachable")

        try writeBackup("2026-12-20_101010")
        try await db.raw("UPDATE backup_status SET latest_name = '2026-12-20_101010', last_success_at = now()").run()
        outcome = try await uploader().runOnce()
        XCTAssertEqual(outcome, .uploaded("2026-12-20_101010"))
        count = try await snapshots(target, password).count
        XCTAssertEqual(count, 4, "three of this installation within 7 days, one of the other")
        let cleared = try await scalar("SELECT count(*) AS v FROM backup_status WHERE retention_failure IS NULL", as: Int.self)
        XCTAssertEqual(cleared, 1)
    }

    func testAWrongRepositoryPasswordIsNamed() async throws {
        let target = try s3()
        try await activate(target)
        var outcome = try await uploader().runOnce()
        XCTAssertEqual(outcome, .uploaded(Self.name))
        // A second installation pointed at the same folder: other password, nothing of the first is touched.
        let box = try XCTUnwrap(SecretBox(secretKey: Self.secretKey, info: BackupSettings.secretInfo))
        let other = try box.seal("another-password", aad: BackupSettings.repositoryAAD)
        try await db.raw("UPDATE backup_settings SET repository_secret = \(bind: other), revision = revision + 1").run()
        outcome = try await uploader().runOnce()
        XCTAssertEqual(outcome, .failed("wrong_password"))
    }

    // MARK: release of the local backup

    /// The backup service asks before it removes the copy on the server; the answer comes only with the snapshot in place.
    func testReleaseIsOnlyGivenWithTheCopyAtTheTarget() async throws {
        var target = try s3()
        try await activate(target)
        func released() async throws -> String {
            try await value("SELECT coalesce(released_at >= release_requested_at, false)::text AS v FROM backup_status")
        }
        try await db.raw("UPDATE backup_status SET release_requested_at = now()").run()
        _ = try await uploader().runOnce()
        var answer = try await released()
        XCTAssertEqual(answer, "true", "uploads first, then confirms")

        var body = target.body
        var s3 = body["s3"] as! [String: Any]
        s3["endpoint"] = "http://127.0.0.1:1"
        body["s3"] = s3
        target.body = body
        try await api(.PUT, "/settings", body)
        try await db.raw("UPDATE backup_status SET release_requested_at = now() + interval '1 second'").run()
        _ = try await uploader(timeout: 5).runOnce()
        answer = try await released()
        XCTAssertEqual(answer, "false", "unreachable: the old backup stays")
    }

    // MARK: MCP

    func testMCPReadsTheStateAndCannotChangeRetention() {
        let tools = systemMCPTools(intervalHours: 24).filter { $0.name.hasPrefix("backup_") }
        XCTAssertEqual(tools.map(\.name).sorted(), ["backup_run", "backup_status"], "no tool writes settings or retention")
        XCTAssertTrue(tools.allSatisfy { $0.inputSchema.contains(#""properties":{}"#) })
    }
}
