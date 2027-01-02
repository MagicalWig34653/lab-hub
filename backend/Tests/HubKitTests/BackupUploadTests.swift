import Foundation
import NIOCore
import SQLKit
import Vapor
import XCTest
@testable import HubCore
@testable import HubKit

/// Card 2EB68EE8: the uploader (`App backup-upload`) copies a checked backup to the target the operator set. Runs against real
/// servers: scripts/test-s3-server.sh (LH_TEST_S3_*) and scripts/test-sftp-server.sh (LH_TEST_SFTP_*); skips visibly without them.
final class BackupUploadTests: AuthTestCase, @unchecked Sendable {
    static let secretKey = String(repeating: "k", count: 40)
    static let name = "2026-12-18_101010"
    static let files = ["db.dump": "dump-bytes", "objects/ab/cd/eins": "datei eins", "manifest.hash": "abc", "manifest.sha256": "liste"]
    var directory: URL!

    override class func makeEnv() -> [String: String] {
        var env = super.makeEnv()
        env["SECRET_KEY"] = secretKey
        env["BACKUP_INTERVAL_HOURS"] = "24"
        return env
    }

    override func setUp() async throws {
        try await super.setUp()
        directory = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("lh-upload-\(UUID().uuidString)")
        for (path, content) in Self.files {
            let url = directory.appendingPathComponent(Self.name).appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(content.utf8).write(to: url)
        }
        try await db.raw("UPDATE backup_status SET last_success_at = now(), latest_name = \(bind: Self.name), latest_excluded = ''").run()
    }

    override func tearDown() async throws {
        if let directory { try? FileManager.default.removeItem(at: directory) }
        try await super.tearDown()
    }

    private func uploader(_ app: Application) -> BackupUploader {
        BackupUploader(db: app.db(.psql) as! any SQLDatabase, directory: directory, secretKey: Self.secretKey, logger: app.logger)
    }

    private func save(_ body: [String: Any]) async throws {
        let alice: TestSession
        if let existing = operatorSession { alice = existing } else {
            alice = try await bootstrap(app1, VirtualAuthenticator()); operatorSession = alice
        }
        let r = try await call(app1, .PUT, "api/v1/system/backup/settings", json: body, token: alice.token)
        XCTAssertEqual(r.status, .ok, "\(r.json)")
    }
    private var operatorSession: TestSession?

    private func upload_state() async throws -> String {
        try await scalar("SELECT concat_ws(' ', upload_name, upload_failure) AS v FROM backup_status", as: String.self)
    }

    // MARK: S3

    private func s3Target() throws -> (config: S3Config, body: [String: Any]) {
        let env = ProcessInfo.processInfo.environment
        guard let endpoint = env["LH_TEST_S3_ENDPOINT"], let region = env["LH_TEST_S3_REGION"], let bucket = env["LH_TEST_S3_BUCKET"],
              let access = env["LH_TEST_S3_ACCESS_KEY"], let secret = env["LH_TEST_S3_SECRET_KEY"] else {
            throw XCTSkip("S3 test server not configured (scripts/test-s3-server.sh)")
        }
        let prefix = "t-\(UUID().uuidString.lowercased())"
        let body: [String: Any] = ["target": "s3", "exclude": [], "secret": secret,
                                   "s3": ["endpoint": endpoint, "region": region, "bucket": bucket, "prefix": prefix, "access_key": access]]
        return (S3Config(endpoint: endpoint, region: region, bucket: bucket, accessKey: access, secretKey: secret), body)
    }

    func testAKBK8_s3CopiesEveryFileOnce() async throws {
        let target = try s3Target()
        try await save(target.body)
        var outcome = try await uploader(app1).runOnce()
        XCTAssertEqual(outcome, .uploaded(Self.name))
        let prefix = (target.body["s3"] as! [String: Any])["prefix"] as! String
        let store = S3ObjectStore(target.config)
        let keys = try await store.list(prefix: prefix + "/").map(\.key).sorted()
        XCTAssertEqual(keys, Self.files.keys.map { "\(prefix)/\(Self.name)/\($0)" }.sorted())
        for (path, content) in Self.files {
            let stored = try await store.download("\(prefix)/\(Self.name)/\(path)")
            XCTAssertEqual(String(buffer: stored), content, path)
        }
        let state = try await upload_state()
        XCTAssertEqual(state, Self.name)
        outcome = try await uploader(app2).runOnce()
        XCTAssertEqual(outcome, .idle, "nothing new")
    }

    func testAKBK9_s3LargeFileGoesInParts() async throws {
        let target = try s3Target()
        try await save(target.body)
        let big = Data((0..<(S3ObjectStore.partSize + 12_345)).map { UInt8(truncatingIfNeeded: $0 &* 31) })
        try big.write(to: directory.appendingPathComponent(Self.name).appendingPathComponent("db.dump"))
        let outcome = try await uploader(app1).runOnce()
        XCTAssertEqual(outcome, .uploaded(Self.name))
        let prefix = (target.body["s3"] as! [String: Any])["prefix"] as! String
        let stored = try await S3ObjectStore(target.config).download("\(prefix)/\(Self.name)/db.dump")
        XCTAssertEqual(Data(buffer: stored), big)
    }

    func testAKBK10_wrongSecretIsReportedAndNotRetriedAtOnce() async throws {
        var body = try s3Target().body
        body["secret"] = String(repeating: "9", count: 64)
        try await save(body)
        var outcome = try await uploader(app1).runOnce()
        XCTAssertEqual(outcome, .failed("auth"))
        var state = try await upload_state()
        XCTAssertEqual(state, "auth")
        outcome = try await uploader(app1).runOnce()
        XCTAssertEqual(outcome, .idle, "no retry hammering")
        try await db.raw("UPDATE backup_status SET upload_failed_at = now() - interval '16 minutes'").run()
        outcome = try await uploader(app1).runOnce()
        XCTAssertEqual(outcome, .failed("auth"), "tries again later")
        // A corrected secret is used right away.
        try await save(try s3Target().body)
        outcome = try await uploader(app1).runOnce()
        XCTAssertEqual(outcome, .uploaded(Self.name))
        state = try await upload_state()
        XCTAssertEqual(state, Self.name)
    }

    func testAKBK11_twoInstancesCopyOnce() async throws {
        try await save(try s3Target().body)
        let (one, two) = (uploader(app1), uploader(app2))
        async let a = one.runOnce()
        async let b = two.runOnce()
        let outcomes = try await [a, b]
        XCTAssertEqual(outcomes.filter { $0 == .uploaded(Self.name) }.count, 1, "\(outcomes)")
    }

    // MARK: SFTP

    private func sftpTarget(auth: String = "password") throws -> [String: Any] {
        let env = ProcessInfo.processInfo.environment
        guard let host = env["LH_TEST_SFTP_HOST"], let port = env["LH_TEST_SFTP_PORT"].flatMap(Int.init), let user = env["LH_TEST_SFTP_USER"],
              let password = env["LH_TEST_SFTP_PASSWORD"], let key = env["LH_TEST_SFTP_KEY_BASE64"].flatMap({ Data(base64Encoded: $0) }), let path = env["LH_TEST_SFTP_PATH"] else {
            throw XCTSkip("SFTP test server not configured (scripts/test-sftp-server.sh)")
        }
        return ["target": "sftp", "exclude": [], "secret": auth == "key" ? String(decoding: key, as: UTF8.self) : password,
                "sftp": ["host": host, "port": port, "user": user, "path": "\(path)/t-\(UUID().uuidString.lowercased())", "auth": auth]]
    }

    func testAKBK12_sftpWithPasswordAndKey() async throws {
        for auth in ["password", "key"] {
            try await save(try sftpTarget(auth: auth))
            let outcome = try await uploader(app1).runOnce()
            XCTAssertEqual(outcome, .uploaded(Self.name), auth)
        }
        let hostKey = try await scalar("SELECT coalesce(host_key, '') AS v FROM backup_settings", as: String.self)
        XCTAssertTrue(hostKey.contains("ssh-"), "server key remembered: \(hostKey)")
        // What arrived is what was sent: fetch it back over a second connection with the key.
        let copy = directory.appendingPathComponent("back")
        let settings = try await BackupSettings.load(app1.db(.psql) as! any SQLDatabase)
        let target = try XCTUnwrap(settings.config.sftp)
        let box = try XCTUnwrap(SecretBox(secretKey: Self.secretKey, info: BackupSettings.secretInfo))
        let session = BackupSFTP(target: target, secret: try box.open(try XCTUnwrap(settings.secret), aad: BackupSettings.secretAAD), hostKey: settings.hostKey)
        var commands: [String] = []
        for path in Self.files.keys {
            try FileManager.default.createDirectory(at: copy.appendingPathComponent(path).deletingLastPathComponent(), withIntermediateDirectories: true)
            commands.append("get \"\(target.path)/\(Self.name)/\(path)\" \"\(copy.appendingPathComponent(path).path)\"")
        }
        _ = try await session.run(commands)
        for (path, content) in Self.files {
            XCTAssertEqual(try String(contentsOf: copy.appendingPathComponent(path), encoding: .utf8), content, path)
        }
    }

    func testAKBK13_sftpChangedServerKeyAndWrongPassword() async throws {
        var body = try sftpTarget()
        try await save(body)
        try await db.raw("UPDATE backup_settings SET host_key = (SELECT '[127.0.0.1]:' || (config::jsonb->'sftp'->>'port') || ' ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' FROM backup_settings)").run()
        var outcome = try await uploader(app1).runOnce()
        XCTAssertEqual(outcome, .failed("host_key"))
        body["secret"] = "wrong-password"
        try await db.raw("UPDATE backup_settings SET host_key = NULL").run()
        try await save(body)
        outcome = try await uploader(app1).runOnce()
        XCTAssertEqual(outcome, .failed("auth"))
    }

    func testAKBK14_unreachableTarget() async throws {
        try await save(["target": "sftp", "exclude": [], "secret": "x",
                        "sftp": ["host": "127.0.0.1", "port": 1, "user": "backup", "path": "upload", "auth": "password"]])
        let outcome = try await uploader(app1).runOnce()
        XCTAssertEqual(outcome, .failed("unreachable"))
    }
}

extension S3ObjectStore {
    /// Reads a copied file back.
    func download(_ key: String) async throws -> ByteBuffer {
        let response = try await request(.GET, key).expect(200)
        return try await response.body.collect(upTo: 64 << 20)
    }
}

/// Card 244456DD: a local file that cannot be written or read is reported with reason and path, not as a bare `CocoaError`.
final class BackupUploadLocalFailureTests: XCTestCase {
    func testLocalFileErrorNamesReasonAndPath() throws {
        let file = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("lh-blocker-\(UUID().uuidString)")
        try Data("x".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let folder = file.appendingPathComponent("work")
        var thrown: (any Error)?
        do { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false) } catch { thrown = error }
        let failure = BackupUploadFailure.of(try XCTUnwrap(thrown))
        XCTAssertEqual(failure.code, "local_file")
        XCTAssertTrue(failure.detail.contains(folder.path), failure.detail)
        XCTAssertTrue(failure.detail.localizedCaseInsensitiveContains("not a directory"), failure.detail)
    }

    func testSftpLocalFileErrorIsNotAnUnknownError() {
        let failure = BackupSFTP.failure("open local \"/backups/2026-12-31_101010/db.dump\": Permission denied\n")
        XCTAssertEqual(failure.code, "local_file")
        XCTAssertTrue(failure.detail.contains("/backups/2026-12-31_101010/db.dump"), failure.detail)
    }
}
