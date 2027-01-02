import XCTVapor
import SQLKit
@testable import HubCore
@testable import HubKit
@testable import HubModuleDMS
@testable import HubModuleInvoice

/// Card D7342E93: the worker keeps the helper tables small on its own. Every test starts real `App worker` processes against the test database and never
/// calls the cleanup itself. Synthetic data only.
final class TableRetentionTests: JobTestBase {
    override var testModules: [any HubModule] { InstalledModules.all }

    /// The selftest kind has no cleanup step of its own, so what happens here happens in every worker.
    private func startWorker(pollMs: Int = 100) throws -> Process {
        guard let bin = WorkerProcessTests.appBinary else { throw XCTSkip("App executable not found next to the test bundle") }
        let p = Process()
        p.executableURL = bin
        p.arguments = ["worker", "--kinds", "worker.selftest", "--lease-seconds", "30", "--poll-ms", String(pollMs), "--retry-backoff-seconds", "0"]
        p.environment = ProcessInfo.processInfo.environment.merging(HubTestDB.env) { $1 }.merging(["WORKER_ENABLE_SELFTEST": "1"]) { $1 }
        p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        try p.run()
        return p
    }

    private func stop(_ ps: [Process]) async {
        for p in ps where p.isRunning { kill(p.processIdentifier, SIGTERM) }
        let end = Date().addingTimeInterval(20)
        while ps.contains(where: \.isRunning), Date() < end { try? await Task.sleep(for: .milliseconds(20)) }
        for p in ps where p.isRunning { kill(p.processIdentifier, SIGKILL) }
    }

    private func count(_ table: String, _ condition: String = "TRUE") async throws -> Int64 {
        try await scalar("SELECT count(*)::bigint AS v FROM \(table) WHERE \(condition)", as: Int64.self)
    }

    private func run(_ statements: String...) async throws { for s in statements { try await db.raw(SQLQueryString(s)).run() } }

    private func addOldRows(_ n: Int, user: String) async throws {
        try await run(
            "INSERT INTO auth_challenges (purpose, challenge, created_at, expires_at, consumed_at) SELECT 'login', '\\x00', now() - interval '60 days', now() - interval '60 days', CASE WHEN i % 2 = 0 THEN now() - interval '60 days' END FROM generate_series(1, \(n)) i",
            "INSERT INTO rate_limit_events (key, occurred_at) SELECT 'old:' || i, now() - interval '60 days' FROM generate_series(1, \(n)) i",
            "INSERT INTO sessions (user_id, token_hash, created_at, last_seen_at, expires_at) SELECT '\(user)', 'old-' || i, now() - interval '90 days', now() - interval '60 days', now() - interval '60 days' FROM generate_series(1, \(n)) i",
            "INSERT INTO jobs (kind, state, created_at, run_at, finished_at) SELECT 'old.done', 'done', now() - interval '60 days', now() - interval '60 days', now() - interval '60 days' FROM generate_series(1, \(n)) i")
    }

    private func oldRows() async throws -> [Int64] {
        [try await count("auth_challenges", "expires_at < now() - interval '30 days'"), try await count("rate_limit_events", "key LIKE 'old:%'"),
         try await count("sessions", "token_hash LIKE 'old-%'"), try await count("jobs", "kind = 'old.done'")]
    }

    /// Old rows go, in several portions; whatever is valid, still needed or quarantined stays.
    func testWorkerRemovesOldRowsAndKeepsTheOthers() async throws {
        let owner = try await bootstrap(app1, VirtualAuthenticator())
        try await addOldRows(1_200, user: owner.userID)
        let tenant = try await scalar("SELECT tenant_id::text AS v FROM memberships WHERE user_id = '\(owner.userID)'", as: String.self)
        try await run(
            "INSERT INTO auth_challenges (purpose, challenge, expires_at) VALUES ('keep', '\\x00', now() + interval '5 minutes')",
            // counts for the limits with a window of one hour
            "INSERT INTO rate_limit_events (key, occurred_at) VALUES ('keep', now() - interval '55 minutes')",
            // the only session of an account that has been away for long: the user list shows when it was last seen
            "INSERT INTO users (id, handle, display_name) VALUES ('00000000-0000-4000-8000-000000000001', 'carol', 'Carol Synthetic')",
            """
            INSERT INTO sessions (user_id, token_hash, last_seen_at, expires_at) VALUES
              ('00000000-0000-4000-8000-000000000001', 'carol-older', now() - interval '80 days', now() - interval '70 days'),
              ('00000000-0000-4000-8000-000000000001', 'carol-last', now() - interval '50 days', now() - interval '40 days')
            """,
            """
            INSERT INTO jobs (id, kind, state, run_at, finished_at) VALUES
              ('00000000-0000-4000-8000-00000000000a', 'keep.failed', 'failed_permanent', now() - interval '400 days', now() - interval '400 days'),
              ('00000000-0000-4000-8000-00000000000b', 'keep.referenced', 'done', now() - interval '400 days', now() - interval '400 days'),
              ('00000000-0000-4000-8000-00000000000c', 'keep.recent', 'done', now() - interval '1 day', now() - interval '1 day'),
              ('00000000-0000-4000-8000-00000000000d', 'keep.queued', 'queued', now() - interval '400 days', NULL)
            """,
            """
            INSERT INTO dms_integrity_runs (tenant_id, state, job_id, requested_by) VALUES
              ('\(tenant)', 'passed', '00000000-0000-4000-8000-00000000000b', '\(owner.userID)')
            """)
        let worker = try startWorker()
        try await waitFor("old rows removed") { try await oldRows() == [0, 0, 0, 0] }
        try await Task.sleep(for: .milliseconds(500))   // a few more passes must not touch the rest
        await stop([worker])
        XCTAssertEqual(worker.terminationStatus, 0)

        let challenges = try await count("auth_challenges", "purpose = 'keep'"), events = try await count("rate_limit_events", "key = 'keep'")
        XCTAssertEqual([challenges, events], [1, 1])
        let kept = try await db.raw("SELECT kind FROM jobs ORDER BY kind").all().map { try $0.decode(column: "kind", as: String.self) }
        XCTAssertEqual(kept, ["keep.failed", "keep.queued", "keep.recent", "keep.referenced"])
        let carol = try await db.raw("SELECT token_hash FROM sessions WHERE token_hash LIKE 'carol-%'").all().map { try $0.decode(column: "token_hash", as: String.self) }
        XCTAssertEqual(carol, ["carol-last"])
        let me = try await call(app1, .GET, "api/v1/auth/session", token: owner.token)
        XCTAssertEqual(me.status, .ok, "\(me.json)")
    }

    /// The cleanup finds references by column name. A table that refers to jobs in another way has to show up here first.
    func testJobReferencesOfAllModulesAreFound() async throws {
        let found = Set(try await TableRetention.jobReferences(db).map { "\($0.table).\($0.column)" })
        XCTAssertEqual(found, ["dms_exports.job_id", "dms_imports.job_id", "dms_ingest_items.job_id", "dms_integrity_runs.job_id", "dms_sources.scheduled_job_id",
                               "event_deliveries.job_id", "invoice_previews.job_id", "invoice_render_jobs.job_id"])
    }

    func testIndexMigrationRevertsAndReapplies() async throws {
        let database = app1.db(.psql)
        let indexes = "SELECT count(*)::bigint AS v FROM pg_indexes WHERE indexname IN ('auth_challenges_expires', 'rate_limit_events_occurred', 'sessions_expires', 'sessions_last_seen', 'jobs_finished')"
        var n = try await scalar(indexes, as: Int64.self)
        XCTAssertEqual(n, 5)
        try await AddTableRetentionIndexes().revert(on: database)
        n = try await scalar(indexes, as: Int64.self)
        XCTAssertEqual(n, 0)
        try await AddTableRetentionIndexes().prepare(on: database)
        n = try await scalar(indexes, as: Int64.self)
        XCTAssertEqual(n, 5)
    }

    /// Two workers share the work without errors, and a sign-in that began before the cleanup is finished after it on the other instance.
    func testTwoWorkersCleanUpWhileASignInIsRunning() async throws {
        let passkey = VirtualAuthenticator()
        let owner = try await bootstrap(app1, passkey)
        try await addOldRows(3_000, user: owner.userID)
        let options = try await call(app1, .POST, "api/v1/auth/login/options")
        XCTAssertEqual(options.status, .ok)

        let deadlocks = "SELECT deadlocks::bigint AS v FROM pg_stat_database WHERE datname = current_database()"
        let before = try await scalar(deadlocks, as: Int64.self)
        let workers = [try startWorker(), try startWorker()]
        try await waitFor("old rows removed") { try await oldRows() == [0, 0, 0, 0] }
        XCTAssertTrue(workers.allSatisfy(\.isRunning))
        let credential = try passkey.assertion(options.json["public_key"] as! [String: Any], userID: owner.userID, count: 1)
        let verified = try await call(app2, .POST, "api/v1/auth/login/verify", json: ["challenge_id": options.json["challenge_id"]!, "credential": credential],
                                      headers: ["X-Auth-Transport": "bearer"])
        XCTAssertEqual(verified.status, .ok, "\(verified.json)")
        await stop(workers)
        XCTAssertEqual(workers.map(\.terminationStatus), [0, 0])
        let after = try await scalar(deadlocks, as: Int64.self)
        XCTAssertEqual(after, before)
    }

    /// A worker that always has a job waiting cleans up as well.
    func testBusyWorkerCleansUpBetweenJobs() async throws {
        let owner = try await bootstrap(app1, VirtualAuthenticator())
        try await addOldRows(1_200, user: owner.userID)
        try await run("INSERT INTO jobs (kind, payload) SELECT 'worker.selftest', '{\"sleep_first_ms\": 100}' FROM generate_series(1, 400)")
        let worker = try startWorker()
        try await waitFor("old rows removed") { try await oldRows() == [0, 0, 0, 0] }
        let waiting = try await count("jobs", "kind = 'worker.selftest' AND state = 'queued'")
        await stop([worker])
        XCTAssertGreaterThan(waiting, 0, "the queue ran empty before the cleanup finished")
    }
}
