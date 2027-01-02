import XCTVapor
import Fluent
import SQLKit
import NIOCore
@testable import HubCore
@testable import HubKit
@testable import HubModuleDMS

// Card 425B1632: an export or integrity run whose job failed for good must not stay "queued"/"running". Synthetic files only.

/// The real store, with reading or storing broken for good.
private struct BrokenStore: ObjectStore {
    let inner: any ObjectStore
    let failGet: Bool
    let failPut: Bool

    var kind: ObjectStoreKind { inner.kind }
    func put(tenant: UUID, stream: ByteStream, expectedSHA256: String?) async throws -> StoredObject {
        if failPut { throw ObjectStoreError.io("disk full") }
        return try await inner.put(tenant: tenant, stream: stream, expectedSHA256: expectedSHA256)
    }
    func get(_ key: ObjectKey) async throws -> ByteStream {
        if failGet { throw ObjectStoreError.io("unreachable") }
        return try await inner.get(key)
    }
    func exists(_ key: ObjectKey) async throws -> Bool { try await inner.exists(key) }
    func delete(_ key: ObjectKey) async throws { try await inner.delete(key) }
}

final class DMSAbandonedRunTests: DMSMaintenanceBase, @unchecked Sendable {
    private func startExport(_ w: World) async throws -> String {
        let r = try await raw(app1, .POST, base(w.tenantA) + "/exports", body: Data("{}".utf8), token: w.alice.token, headers: ["Content-Type": "application/json"])
        XCTAssertEqual(r.status, .accepted, "\(r.json)")
        return try XCTUnwrap(r.json["id"] as? String)
    }

    private func errorCode(_ table: String, _ id: String) async throws -> String? {
        try await scalar("SELECT error_code AS v FROM \(table) WHERE id = '\(id)'", as: String?.self)
    }

    /// Runs a worker with a broken store until the job is quarantined.
    private func exportWithBrokenStore(failGet: Bool, failPut: Bool) async throws -> String {
        let w = try await world()
        _ = try await newDoc(w.alice, w.tenantA, seed: "broken-\(failGet)-\(failPut)")
        let id = try await startExport(w)
        let handler = DMSExport.handler(tempRoot: NSTemporaryDirectory()) { s in
            BrokenStore(inner: try ObjectStoreConfig(kind: .db).makeStore(db: s), failGet: failGet, failPut: failPut)
        }
        let worker = JobWorker(db: app1.db(.psql) as! any SQLDatabase, kinds: [DMSExport.kind], handlers: [DMSExport.kind: handler], leaseSeconds: 30,
                               pollInterval: .milliseconds(100), retryBackoffSeconds: 0, logger: Logger(label: "test.abandoned"))
        let run = Task { await worker.run() }
        try await waitFor("job quarantined") { try await count("jobs", where: "kind = 'dms.export' AND state = 'failed_permanent' AND attempts = 3") == 1 }
        worker.requestShutdown(); await run.value
        return id
    }

    func testStoreThatNeverAcceptsTheZIPEndsAsFailed() async throws {
        let id = try await exportWithBrokenStore(failGet: false, failPut: true)
        try await aEq(try await exportState(id), "failed")
        try await aEq(try await errorCode("dms_exports", id), "store_unavailable")
    }

    func testStoreThatNeverDeliversAFileEndsAsFailed() async throws {
        let id = try await exportWithBrokenStore(failGet: true, failPut: false)
        try await aEq(try await exportState(id), "failed")
        try await aEq(try await errorCode("dms_exports", id), "store_unavailable")
    }

    /// Three claims whose lease ran out, as after three crashes.
    private func crashLoop(_ kind: String) async throws {
        let jobs = JobService(db)
        for _ in 0..<3 {
            let claimed = try await jobs.claim(owner: "crash", leaseSeconds: 30, kinds: [kind])
            XCTAssertNotNil(claimed)
            try await db.raw("UPDATE jobs SET lease_until = now() - interval '1 second' WHERE kind = \(bind: kind) AND state = 'running'").run()
        }
        let none = try await jobs.claim(owner: "crash", leaseSeconds: 30, kinds: [kind])
        XCTAssertNil(none)
    }

    func testSweepClosesExportWhoseLeaseExpiredThreeTimes() async throws {
        let w = try await world()
        _ = try await newDoc(w.alice, w.tenantA, seed: "lease")
        let id = try await startExport(w)
        try await sweep(DMSExport.kind)(db)
        try await aEq(try await exportState(id), "queued", "an open job is left alone")
        try await crashLoop(DMSExport.kind)
        // stuck since before this change: the row still says "running"
        try await db.raw("UPDATE dms_exports SET state = 'running' WHERE id = '\(unsafeRaw: id)'").run()
        try await sweep(DMSExport.kind)(db)
        try await aEq(try await exportState(id), "failed")
        try await aEq(try await errorCode("dms_exports", id), "export_failed")
        try await aEq(try await count("dms_exports", where: "finished_at IS NOT NULL"), 1)
    }

    func testSweepClosesIntegrityRunWhoseJobFailedForGood() async throws {
        let w = try await world()
        _ = try await newDoc(w.alice, w.tenantA, seed: "run")
        let started = try await raw(app1, .POST, base(w.tenantA) + "/integrity-runs", token: w.alice.token)
        XCTAssertEqual(started.status, .accepted, "\(started.json)")
        let id = try XCTUnwrap(started.json["id"] as? String)
        let off = ["DMS_VERIFY_INTERVAL_HOURS": "0"]   // closing does not depend on the schedule
        try await sweep(DMSIntegrity.kind, off)(db)
        try await aEq(try await count("dms_integrity_runs", where: "id = '\(id)' AND state = 'queued'"), 1)
        try await crashLoop(DMSIntegrity.kind)
        try await sweep(DMSIntegrity.kind, off)(db)
        try await aEq(try await count("dms_integrity_runs", where: "id = '\(id)' AND state = 'error' AND finished_at IS NOT NULL"), 1)
        try await aEq(try await errorCode("dms_integrity_runs", id), "run_aborted")
    }
}
