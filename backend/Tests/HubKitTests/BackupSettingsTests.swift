import SQLKit
import Vapor
import XCTest
@testable import HubCore
@testable import HubKit

/// Card 2EB68EE8 (review 18.12.): the operator sets the backup target (S3 or SFTP) in the PWA, chooses the content and starts a backup.
final class BackupSettingsTests: AuthTestCase, @unchecked Sendable {
    static var s3: [String: Any] { ["endpoint": "https://s3.example.org", "region": "eu-central", "bucket": "labhub-backup", "prefix": "hub", "access_key": "AKTEST"] }
    static var sftp: [String: Any] { ["host": "nas.example.org", "port": 22, "user": "backup", "path": "labhub", "auth": "password"] }

    override class func makeEnv() -> [String: String] {
        var env = super.makeEnv()
        env["SECRET_KEY"] = String(repeating: "k", count: 40)
        env["BACKUP_INTERVAL_HOURS"] = "24"
        return env
    }

    private func settings(_ token: String, _ app: Application? = nil) async throws -> Resp {
        try await call(app ?? app1, .GET, "api/v1/system/backup/settings", token: token)
    }
    private func save(_ token: String, _ body: [String: Any]) async throws -> Resp {
        try await call(app1, .PUT, "api/v1/system/backup/settings", json: body, token: token)
    }

    func testAKBK1_operatorOnly() async throws {
        let alice = try await bootstrap(app1, VirtualAuthenticator())
        var r = try await settings(alice.token)
        XCTAssertEqual(r.status, .ok)
        XCTAssertEqual(r.json["target"] as? String, "none")
        XCTAssertEqual(r.json["exclude"] as? [String], [])
        XCTAssertEqual(r.json["secret_set"] as? Bool, false)

        let bob = try await register(app1, VirtualAuthenticator(), invite: try await invite(app1, by: alice, role: "owner"), handle: "bobby")
        let bobToken = session(bob, handle: "bobby").token
        for (method, path) in [(HTTPMethod.GET, "api/v1/system/backup/settings"), (.PUT, "api/v1/system/backup/settings"), (.POST, "api/v1/system/backup/run")] {
            r = try await call(app1, method, path, json: method == .GET ? nil : ["target": "none", "exclude": []], token: bobToken)
            XCTAssertEqual(r.status, .forbidden, "\(method) \(path)")
            r = try await call(app1, method, path)
            XCTAssertEqual(r.status, .unauthorized, "\(method) \(path)")
        }
    }

    func testAKBK2_targetStoredEncryptedAndSharedBetweenInstances() async throws {
        let alice = try await bootstrap(app1, VirtualAuthenticator())
        var r = try await save(alice.token, ["target": "s3", "exclude": ["files"], "s3": Self.s3, "secret": "very-secret-value"])
        XCTAssertEqual(r.status, .ok, "\(r.json)")
        r = try await settings(alice.token, app2)
        XCTAssertEqual(r.json["target"] as? String, "s3")
        XCTAssertEqual(r.json["exclude"] as? [String], ["files"])
        XCTAssertEqual(r.json["secret_set"] as? Bool, true)
        XCTAssertEqual((r.json["s3"] as? [String: Any])?["bucket"] as? String, "labhub-backup")
        XCTAssertFalse("\(r.json)".contains("very-secret-value"))
        let stored = try await scalar("SELECT concat_ws(' ', config, secret) AS v FROM backup_settings", as: String.self)
        XCTAssertFalse(stored.contains("very-secret-value"))
        let audited = try await scalar("SELECT count(*)::bigint AS v FROM audit_log WHERE action = 'backup.settings.update'", as: Int.self)
        XCTAssertEqual(audited, 1)

        // Same destination: the stored secret stays without retyping it.
        r = try await save(alice.token, ["target": "s3", "exclude": [], "s3": Self.s3])
        XCTAssertEqual(r.status, .ok, "\(r.json)")
        XCTAssertEqual(r.json["secret_set"] as? Bool, true)
    }

    func testAKBK3_newDestinationNeedsTheSecretAgain() async throws {
        let alice = try await bootstrap(app1, VirtualAuthenticator())
        var r = try await save(alice.token, ["target": "sftp", "exclude": [], "sftp": Self.sftp])
        XCTAssertEqual(r.status, .unprocessableEntity, "a password is needed")
        r = try await save(alice.token, ["target": "sftp", "exclude": [], "sftp": Self.sftp, "secret": "pw-one"])
        XCTAssertEqual(r.status, .ok, "\(r.json)")
        for (key, value) in [("host", "other.example.org" as Any), ("port", 2222), ("user", "root")] {
            var other = Self.sftp; other[key] = value
            r = try await save(alice.token, ["target": "sftp", "exclude": [], "sftp": other])
            XCTAssertEqual(r.status, .unprocessableEntity, "changed \(key) must not get the stored password")
        }
        var folder = Self.sftp; folder["path"] = "other-folder"
        r = try await save(alice.token, ["target": "sftp", "exclude": [], "sftp": folder])
        XCTAssertEqual(r.status, .ok, "\(r.json)")
        r = try await save(alice.token, ["target": "none", "exclude": []])
        XCTAssertEqual(r.status, .ok, "\(r.json)")
        XCTAssertEqual(r.json["secret_set"] as? Bool, false, "switching off forgets the secret")
    }

    func testAKBK4_rejectsUnusableInput() async throws {
        let alice = try await bootstrap(app1, VirtualAuthenticator())
        func rejected(_ body: [String: Any], _ field: String, line: UInt = #line) async throws {
            let r = try await save(alice.token, body)
            XCTAssertEqual(r.status, .unprocessableEntity, "\(r.json)", line: line)
            XCTAssertEqual((r.json["errors"] as? [[String: Any]])?.first?["field"] as? String, field, "\(r.json)", line: line)
        }
        for endpoint in ["s3.example.org", "https://user:pw@s3.example.org", "https://s3.example.org/path"] {
            var s3 = Self.s3; s3["endpoint"] = endpoint
            try await rejected(["target": "s3", "exclude": [], "s3": s3, "secret": "x"], "s3.endpoint")
        }
        for (key, value) in [("host", "-oProxyCommand=true"), ("host", "a b"), ("user", "-x"), ("user", "a@b"), ("path", "a\nrm x"), ("path", "a\"b"), ("path", "-l")] {
            var sftp = Self.sftp; sftp[key] = value
            try await rejected(["target": "sftp", "exclude": [], "sftp": sftp, "secret": "x"], "sftp.\(key)")
        }
        try await rejected(["target": "ftp", "exclude": []], "target")
        try await rejected(["target": "none", "exclude": ["database"]], "exclude")
    }

    func testAKBK5_runRequestAndProgress() async throws {
        let alice = try await bootstrap(app1, VirtualAuthenticator())
        var r = try await call(app1, .POST, "api/v1/system/backup/run", token: alice.token)
        XCTAssertEqual(r.status, .accepted, "\(r.json)")
        r = try await call(app2, .GET, "api/v1/system/backup", token: alice.token)
        XCTAssertEqual(r.json["requested"] as? Bool, true)
        XCTAssertEqual(r.json["running"] as? Bool, false)
        try await db.raw("UPDATE backup_status SET requested_at = NULL, running_since = now()").run()
        r = try await call(app1, .GET, "api/v1/system/backup", token: alice.token)
        XCTAssertEqual(r.json["requested"] as? Bool, false)
        XCTAssertEqual(r.json["running"] as? Bool, true)
        try await db.raw("UPDATE backup_status SET running_since = now() - interval '2 days'").run()
        r = try await call(app1, .GET, "api/v1/system/backup", token: alice.token)
        XCTAssertEqual(r.json["running"] as? Bool, false, "a killed run does not stay running forever")

        app1.backupIntervalHours = nil
        r = try await call(app1, .POST, "api/v1/system/backup/run", token: alice.token)
        XCTAssertEqual(r.status, .conflict)
        XCTAssertEqual(r.json["code"] as? String, "backup_off")
    }

    func testAKBK6_uploadStateAndFailureReachTheOperator() async throws {
        let alice = try await bootstrap(app1, VirtualAuthenticator())
        _ = try await save(alice.token, ["target": "s3", "exclude": [], "s3": Self.s3, "secret": "x"])
        func upload() async throws -> (Resp, [String: Any]) {
            let r = try await call(app1, .GET, "api/v1/system/backup", token: alice.token)
            return (r, r.json["upload"] as? [String: Any] ?? [:])
        }
        var (r, u) = try await upload()
        XCTAssertEqual(r.json["target"] as? String, "s3")
        XCTAssertEqual(u["state"] as? String, "none", "nothing to copy yet")
        try await db.raw("UPDATE backup_status SET last_success_at = now(), latest_name = '2026-12-18_101010', latest_excluded = 'invoice,files'").run()
        (r, u) = try await upload()
        XCTAssertEqual(u["state"] as? String, "pending")
        XCTAssertEqual(r.json["last_excluded"] as? [String], ["invoice", "files"])
        try await db.raw("UPDATE backup_status SET upload_failed_at = now(), upload_failure = 'auth'").run()
        (r, u) = try await upload()
        XCTAssertEqual(u["state"] as? String, "failed")
        XCTAssertEqual(u["failure"] as? String, "auth")
        XCTAssertEqual(r.json["state"] as? String, "failed", "the warning banner shows it")
        XCTAssertEqual(r.json["failure"] as? String, "upload")
        try await db.raw("UPDATE backup_status SET upload_failed_at = NULL, upload_failure = NULL, uploaded_at = now(), upload_name = latest_name, upload_revision = (SELECT revision FROM backup_settings)").run()
        (r, u) = try await upload()
        XCTAssertEqual(u["state"] as? String, "done")
        XCTAssertNotNil(u["at"] as? String)
        XCTAssertEqual(r.json["state"] as? String, "ok")
    }

    func testAKBK7_migrationRevertsAndPreparesAgain() async throws {
        let database = app1.db(.psql)
        XCTAssertEqual(CreateBackupSettings().name, "028_backup_settings")
        try await CreateBackupSettings().revert(on: database)
        try await CreateBackupSettings().prepare(on: database)
        let rows = try await scalar("SELECT count(*)::bigint AS v FROM backup_settings", as: Int.self)
        XCTAssertEqual(rows, 1)
    }
}
