import XCTVapor
import Fluent
import SQLKit
import Logging
import NIOPosix
@testable import HubCore
@testable import HubKit
@testable import HubModuleDMS

// Card DA824314: a mail or folder source must never stop being polled for good. Synthetic data only.
final class DMSSourceStallTests: DMSSourceTestBase {
    private func create(_ w: World, kind: String, enabled: Bool = true) async throws -> String {
        var body: [String: Any] = ["kind": kind, "name": "Source \(UUID().uuidString.prefix(6))", "enabled": enabled]
        if kind == "mail" { body["password"] = "synthetic"; body["config"] = ["host": "imap.example.org", "username": "u"] }
        else { body["config"] = ["path": "eingang"] }
        let r = try await call(app1, .POST, src(w.tenantA), json: body, token: w.alice.token)
        XCTAssertEqual(r.status, .created, "\(r.json)")
        return try XCTUnwrap(r.json["id"] as? String)
    }

    /// The worker sweeps of both source kinds, as a worker serving these kinds runs them.
    private func sweep(_ db: any SQLDatabase) async throws {
        let all = DMSModule(objectStore: ObjectStoreConfig(kind: .db), maxUploadBytes: Self.uploadLimit, secretKey: d4Key).jobSweeps(environment: [:])
        for kind in [DMSMailPoll.kind, DMSFolderScan.kind] { try await all[kind]?(db) }
    }

    private func openJobs(_ source: String) async throws -> Int64 {
        try await count("jobs", where: "state IN ('queued', 'running') AND payload ILIKE '%\(source)%'")
    }

    private func field(_ w: World, _ source: String, _ name: String) async throws -> String? {
        try await call(app1, .GET, src(w.tenantA) + "/\(source)", token: w.alice.token).json[name] as? String
    }

    private func abandonJob(_ source: String) async throws {
        try await db.raw(SQLQueryString("UPDATE jobs SET state = 'failed_permanent', last_error = 'lease_expired', finished_at = now() WHERE payload ILIKE '%\(unsafeRaw: source)%'")).run()
    }

    /// The job of a source failed for good: two workers sweeping at once queue exactly one new job and the source shows the error.
    func testAbandonedJobIsRequeuedOnceAndShown() async throws {
        let w = try await world()
        for kind in ["mail", "folder"] {
            let id = try await create(w, kind: kind)
            let off = try await create(w, kind: kind, enabled: false)
            try await abandonJob(id)
            let second = app2.db(.psql) as! any SQLDatabase
            try await withThrowingTaskGroup(of: Void.self) { group in
                for i in 0..<8 { group.addTask { try await self.sweep(i % 2 == 0 ? self.db : second) } }
                try await group.waitForAll()
            }
            try await aEq(try await openJobs(id), 1, kind)
            try await aEq(try await field(w, id, "last_status"), "error", kind)
            try await aEq(try await field(w, id, "last_error"), "run_aborted", kind)
            try await aEq(try await openJobs(off), 0, kind)
            try await aEq(try await field(w, off, "last_error"), nil, kind)
        }
    }

    /// A source with a waiting job, and one of a switched-off module, are left alone.
    func testSweepLeavesHealthyAndSwitchedOffSourcesAlone() async throws {
        let w = try await world()
        let id = try await create(w, kind: "folder")
        try await sweep(db)
        try await aEq(try await openJobs(id), 1)
        try await aEq(try await field(w, id, "last_error"), nil)
        try await abandonJob(id)
        try await setModule(w.tenantA, false, by: w.alice)
        try await sweep(db)
        try await aEq(try await openJobs(id), 0)
    }

    /// A mail server that accepts the connection and then says nothing: the run ends after the session deadline and the next one is queued.
    func testSilentMailServerTimesOutAndNextRunIsQueued() async throws {
        let server = try await ServerBootstrap(group: MultiThreadedEventLoopGroup.singleton).bind(host: "127.0.0.1", port: 0).get()
        defer { server.close(promise: nil) }
        let port = try XCTUnwrap(server.localAddress?.port)
        setenv("DMS_ALLOW_INTERNAL_TARGETS", "true", 1); setenv("DMS_MAIL_PORT_ALLOWLIST", String(port), 1)
        defer { unsetenv("DMS_ALLOW_INTERNAL_TARGETS"); unsetenv("DMS_MAIL_PORT_ALLOWLIST") }
        let w = try await world()
        let r = try await call(app1, .POST, src(w.tenantA), json: ["kind": "mail", "name": "Silent", "password": "synthetic", "config": ["host": "localhost", "port": port, "username": "u"]], token: w.alice.token)
        XCTAssertEqual(r.status, .created, "\(r.json)")
        let id = try XCTUnwrap(r.json["id"] as? String)
        var options = IMAPOptions(); options.verifyCertificate = false; options.sessionTimeout = .seconds(2)
        options.targetPolicy = NetworkTargetPolicy(scope: .everything); options.allowedPorts = [port]
        let handler = DMSMailPoll.handler(storeConfig: { ObjectStoreConfig(kind: .db) }, box: SecretBox(secretKey: d4Key), imap: options, limits: limits())
        let worker = JobWorker(db: db, kinds: [DMSMailPoll.kind], handlers: [DMSMailPoll.kind: handler], leaseSeconds: 30, pollInterval: .milliseconds(100), logger: Logger(label: "stall.mail"))
        try await runWorker(worker, until: "first run ends") { try await self.field(w, id, "last_error") != nil }
        try await aEq(try await field(w, id, "last_error"), "imap_timeout")
        try await aEq(try await openJobs(id), 1)
    }

    /// A folder on a hung mount: the run gives up after the deadline, shows it, and a later run reads the folder again.
    func testHangingFolderTimesOutAndIsReadAgain() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("labhub-stall-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let w = try await world()
        let dir = root.appendingPathComponent(w.tenantA.lowercased()).appendingPathComponent("eingang")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try pdf("stall").write(to: dir.appendingPathComponent("a.pdf"))
        let r = try await call(app1, .POST, src(w.tenantA), json: ["kind": "folder", "name": "Hanging", "config": ["path": "eingang", "stable_seconds": 0]], token: w.alice.token)
        let id = try XCTUnwrap(r.json["id"] as? String)
        let mount = DispatchSemaphore(value: 0)
        var io = DMSFolderIO()
        io.timeout = .seconds(1)
        io.before = { operation in if operation == "list" { _ = mount.wait(timeout: .now() + 30) } }
        func worker(_ io: DMSFolderIO) -> JobWorker {
            let handler = DMSFolderScan.handler(storeConfig: { ObjectStoreConfig(kind: .db) }, root: root.path, limits: limits(), io: io)
            return JobWorker(db: db, kinds: [DMSFolderScan.kind], handlers: [DMSFolderScan.kind: handler], leaseSeconds: 30, pollInterval: .milliseconds(100), logger: Logger(label: "stall.folder"))
        }
        let stuck = worker(io)
        let task = Task { await stuck.run() }
        try await eventually("hanging run ends", timeout: 10) { try await self.field(w, id, "last_error") != nil }
        stuck.requestShutdown()
        mount.signal()
        await task.value
        try await aEq(try await field(w, id, "last_error"), "folder_timeout")
        try await aEq(try await openJobs(id), 1)
        // the mount answers again: the next runs read the file
        for _ in 0..<2 {
            try await db.raw("UPDATE jobs SET run_at = now() WHERE state = 'queued'").run()
            let runs = try await scalar("SELECT runs AS v FROM dms_sources", as: Int64.self)
            try await runWorker(worker(DMSFolderIO()), until: "next run") { try await self.scalar("SELECT runs AS v FROM dms_sources", as: Int64.self) > runs }
        }
        try await aEq(try await field(w, id, "last_status"), "ok")
        try await aEq(try await count("dms_documents"), 1)
    }
}
