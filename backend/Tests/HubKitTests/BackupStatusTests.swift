import SQLKit
import Vapor
import XCTest
@testable import HubCore
@testable import HubKit

/// Card 2EB68EE8: the backup service reports into `backup_status`; the instance operator sees a failed or missing backup in the app.
final class BackupStatusTests: AuthTestCase, @unchecked Sendable {
    func testAKBS1_stateFromTimes() {
        let now = Date(timeIntervalSince1970: 1_000_000_000)
        func state(_ interval: Int?, since: Double = 0, success: Double? = nil, failure: Double? = nil) -> BackupState {
            BackupState.of(intervalHours: interval, since: now - since * 3600, lastSuccess: success.map { now - $0 * 3600 },
                           lastFailure: failure.map { now - $0 * 3600 }, now: now)
        }
        XCTAssertEqual(state(nil, since: 999), .off)
        XCTAssertEqual(state(24, since: 999, success: 1), .ok)
        XCTAssertEqual(state(24, since: 999, success: 1, failure: 2), .ok, "a later success clears the failure")
        XCTAssertEqual(state(24, since: 999, success: 2, failure: 1), .failed)
        XCTAssertEqual(state(24, since: 1, failure: 0.5), .failed, "failed before any success")
        XCTAssertEqual(state(24, since: 999, success: 48.5), .ok)
        XCTAssertEqual(state(24, since: 999, success: 49.5), .overdue)
        XCTAssertEqual(state(24, since: 1), .ok, "first backup not yet written")
        XCTAssertEqual(state(24, since: 3), .overdue, "the service never ran")
    }

    func testAKBS2_operatorSeesStatusOthersDoNot() async throws {
        let auth = VirtualAuthenticator()
        app1.backupIntervalHours = 24
        let alice = try await bootstrap(app1, auth)
        var r = try await call(app1, .GET, "api/v1/system/backup", token: alice.token)
        XCTAssertEqual(r.status, .ok)
        XCTAssertEqual(r.json["state"] as? String, "ok")
        XCTAssertEqual(r.json["interval_hours"] as? Int, 24)

        try await db.raw("UPDATE backup_status SET last_failure_at = now(), failure = 'verify'").run()
        r = try await call(app1, .GET, "api/v1/system/backup", token: alice.token)
        XCTAssertEqual(r.json["state"] as? String, "failed")
        XCTAssertEqual(r.json["failure"] as? String, "verify")
        XCTAssertNotNil(r.json["last_failure_at"] as? String)
        XCTAssertNil(r.json["last_success_at"] as? String)

        let bob = try await register(app1, VirtualAuthenticator(), invite: try await invite(app1, by: alice, role: "owner"), handle: "bobby")
        let denied = try await call(app1, .GET, "api/v1/system/backup", token: session(bob, handle: "bobby").token)
        XCTAssertEqual(denied.status, .forbidden)
        let anonymous = try await call(app1, .GET, "api/v1/system/backup")
        XCTAssertEqual(anonymous.status, .unauthorized)

        // Not configured (compose, development, backup disabled): nothing to warn about.
        app1.backupIntervalHours = nil
        r = try await call(app1, .GET, "api/v1/system/backup", token: alice.token)
        XCTAssertEqual(r.json["state"] as? String, "off")
    }

    func testAKBS3_migrationRevertsAndPreparesAgain() async throws {
        let database = app1.db(.psql)
        XCTAssertEqual(CreateBackupStatus().name, "027_backup_status")
        try await CreateBackupStatus().revert(on: database)
        try await CreateBackupStatus().prepare(on: database)
        let rows = try await scalar("SELECT count(*)::bigint AS v FROM backup_status", as: Int.self)
        XCTAssertEqual(rows, 1)
    }
}
