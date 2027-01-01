import XCTVapor
import Fluent
import SQLKit
import Crypto
import NIOCore
@testable import HubCore
@testable import HubKit
@testable import HubModuleDMS
@testable import HubModuleInvoice

/// WP-K7: events (outbox), webhook endpoints and deliveries. Synthetic data only; the receiver is a local HTTP server.
final class WebhookReceiver: @unchecked Sendable {
    struct Hit: Sendable { let path: String; let headers: HTTPHeaders; let body: String; var at = Date() }

    private let lock = NSLock()
    private var recorded: [Hit] = []
    private var statuses: [HTTPStatus] = []
    private var app: Application!
    private(set) var port = 0

    static func start(statuses: [HTTPStatus] = []) async throws -> WebhookReceiver {
        let receiver = WebhookReceiver()
        receiver.statuses = statuses
        let app = try await Application.make(.testing)
        for path in ["hook", "elsewhere"] {
            app.on(.POST, PathComponent(stringLiteral: path), body: .collect(maxSize: "64kb")) { req -> Response in
                let status = receiver.record(Hit(path: path, headers: req.headers, body: req.body.string ?? ""))
                let response = Response(status: status)
                if status == .found { response.headers.replaceOrAdd(name: .location, value: "/elsewhere") }
                return response
            }
        }
        try await app.server.start(address: .hostname("127.0.0.1", port: 0))
        receiver.app = app
        receiver.port = app.http.server.shared.localAddress!.port!
        return receiver
    }

    private func record(_ hit: Hit) -> HTTPStatus {
        lock.lock(); defer { lock.unlock() }
        recorded.append(hit)
        return statuses.isEmpty ? .ok : statuses.removeFirst()
    }

    var hits: [Hit] { lock.lock(); defer { lock.unlock() }; return recorded }
    var url: String { "http://127.0.0.1:\(port)/hook" }

    func stop() async throws {
        await app.server.shutdown()
        try await app.asyncShutdown()
    }
}

let webhookSecretKey = "synthetic-secret-key-for-webhook-tests-0123456789"

class WebhookTestBase: InvoiceTestBase {
    // All modules: the event types come from them, and `App worker` refuses a schema with missing migrations.
    override var testModules: [any HubModule] { InstalledModules.all }

    override class func makeEnv() -> [String: String] {
        var env = super.makeEnv()
        env["SECRET_KEY"] = webhookSecretKey
        env["WEBHOOK_ALLOW_INTERNAL_TARGETS"] = "true"
        return env
    }

    var receiver: WebhookReceiver!

    override func tearDown() async throws {
        if let receiver { try await receiver.stop() }
        try await super.tearDown()
    }

    struct Endpoint { let id: String; let secret: String }

    func webhooks(_ tenant: String) -> String { "api/v1/tenants/\(tenant)/webhooks" }

    func endpoint(_ w: World, url: String? = nil, types: [String] = ["invoice.document.finalized"]) async throws -> Endpoint {
        let r = try await call(app1, .POST, webhooks(w.tenantA), json: ["url": url ?? receiver.url, "event_types": types], token: w.alice.token)
        XCTAssertEqual(r.status, .created, "\(r.json)")
        return Endpoint(id: try XCTUnwrap(r.json["id"] as? String), secret: try XCTUnwrap(r.json["secret"] as? String))
    }

    func publish(_ tenant: String, type: String = "invoice.document.finalized", source: String = "invoice", dedupKey: String? = nil) async throws {
        try await EventOutbox.publish(type, tenant: UUID(uuidString: tenant)!, source: source, data: ["document_id": "synthetic"], dedupKey: dedupKey, on: db)
    }

    func rowCount(_ table: String, _ condition: String = "TRUE") async throws -> Int64 {
        try await scalar("SELECT count(*)::bigint AS v FROM \(table) WHERE \(condition)", as: Int64.self)
    }

    func handler(resolver: @escaping NetworkTarget.Resolver = NetworkTarget.systemResolver, scope: NetworkTargetPolicy.Scope = .everything) -> JobHandler {
        WebhookDelivery.handler(box: WebhookDelivery.secretBox(Self.makeEnv()), policy: NetworkTargetPolicy(scope: scope), resolver: resolver)
    }

    /// Claims the next due delivery job and runs it, as one worker would. `false` when nothing is due.
    @discardableResult
    func runDue(owner: String = "w-test", handler: JobHandler? = nil) async throws -> Bool {
        let jobs = JobService(db)
        guard let job = try await jobs.claim(owner: owner, leaseSeconds: 30, kinds: [WebhookDelivery.kind]) else { return false }
        try await (handler ?? self.handler())(job, db)
        _ = try await jobs.complete(job.id, owner: owner)
        return true
    }

    func secondsUntilNextAttempt() async throws -> Int {
        try await scalar("SELECT round(extract(epoch FROM (run_at - now())))::int AS v FROM jobs WHERE kind = 'webhook.deliver' AND state = 'queued'", as: Int.self)
    }

    func makeAllDue() async throws {
        try await db.raw("UPDATE jobs SET run_at = now() WHERE state = 'queued'").run()
    }

    /// The receiver-side check, written independently of the implementation.
    func assertSigned(_ hit: WebhookReceiver.Hit, secret: String, file: StaticString = #filePath, line: UInt = #line) {
        guard let timestamp = hit.headers.first(name: "X-Hub-Timestamp"), let signature = hit.headers.first(name: "X-Hub-Signature") else {
            return XCTFail("missing signature headers", file: file, line: line)
        }
        let mac = HMAC<SHA256>.authenticationCode(for: Data("\(timestamp).\(hit.body)".utf8), using: SymmetricKey(data: Data(secret.utf8)))
        XCTAssertEqual(signature, "v1=" + mac.map { String(format: "%02x", $0) }.joined(), file: file, line: line)
        XCTAssertLessThan(abs(Date().timeIntervalSince1970 - (Double(timestamp) ?? 0)), 120, file: file, line: line)
    }
}

final class WebhookTests: WebhookTestBase {

    /// AK-K7-1: domain change and event are atomic.
    func testAKK7_1_rollbackDiscardsEventAndDelivery() async throws {
        receiver = try await .start()
        let w = try await world()
        _ = try await endpoint(w)
        struct Boom: Error {}
        let tenant = UUID(uuidString: w.tenantA)!
        do {
            try await app1.db(.psql).transaction { tx in
                try await EventOutbox.publish("invoice.document.finalized", tenant: tenant, source: "invoice", data: [:], on: tx as! any SQLDatabase)
                throw Boom()
            }
            XCTFail("expected rollback")
        } catch is Boom {}
        let events = try await rowCount("events"), deliveries = try await rowCount("event_deliveries"), jobs = try await rowCount("jobs", "kind = 'webhook.deliver'")
        XCTAssertEqual([events, deliveries, jobs], [0, 0, 0])
        try await app1.db(.psql).transaction { tx in
            try await EventOutbox.publish("invoice.document.finalized", tenant: tenant, source: "invoice", data: [:], on: tx as! any SQLDatabase)
        }
        let events2 = try await rowCount("events"), deliveries2 = try await rowCount("event_deliveries"), jobs2 = try await rowCount("jobs", "kind = 'webhook.deliver'")
        XCTAssertEqual([events2, deliveries2, jobs2], [1, 1, 1])
    }

    /// AK-K7-2: the delivering instance dies, another one delivers after the lease expired.
    func testAKK7_2_crashedInstanceIsTakenOver() async throws {
        receiver = try await .start()
        let w = try await world()
        _ = try await endpoint(w)
        try await publish(w.tenantA)
        let dead = try await JobService(db).claim(owner: "w-dead", leaseSeconds: 30, kinds: [WebhookDelivery.kind])
        XCTAssertNotNil(dead)
        let blocked = try await runDue(owner: "w-other")
        XCTAssertFalse(blocked, "a leased delivery is not taken twice")
        try await db.raw("UPDATE jobs SET lease_until = now() - interval '1 second'").run()
        let taken = try await runDue(owner: "w-other")
        XCTAssertTrue(taken)
        XCTAssertEqual(receiver.hits.count, 1)
        let delivered = try await rowCount("event_deliveries", "state = 'delivered'")
        XCTAssertEqual(delivered, 1)
    }

    /// AK-K7-2: a delivery that kills every worker ends as failed instead of staying pending forever.
    func testAKK7_2_crashLoopEndsAsFailedDelivery() async throws {
        receiver = try await .start()
        let w = try await world()
        _ = try await endpoint(w)
        try await publish(w.tenantA)
        try await db.raw("UPDATE jobs SET state = 'failed_permanent'").run()
        try await WebhookDelivery.sweep(db)
        let failed = try await rowCount("event_deliveries", "state = 'failed' AND last_error = 'worker_crashed'")
        XCTAssertEqual(failed, 1)
    }

    /// AK-K7-3: the handler called twice has one effect.
    func testAKK7_3_handlerTwiceAndSameDedupKeyHaveOneEffect() async throws {
        receiver = try await .start()
        let w = try await world()
        _ = try await endpoint(w)
        try await publish(w.tenantA, dedupKey: "doc-1")
        try await publish(w.tenantA, dedupKey: "doc-1")
        let events = try await rowCount("events")
        XCTAssertEqual(events, 1)
        let claimed = try await JobService(db).claim(owner: "w1", leaseSeconds: 30, kinds: [WebhookDelivery.kind])
        let job = try XCTUnwrap(claimed)
        try await handler()(job, db)
        try await handler()(job, db)
        XCTAssertEqual(receiver.hits.count, 1)
    }

    func testSignatureAndBody() async throws {
        receiver = try await .start()
        let w = try await world()
        let hook = try await endpoint(w)
        XCTAssertTrue(hook.secret.hasPrefix("whsec_"))
        try await publish(w.tenantA)
        try await runDue()
        let hit = try XCTUnwrap(receiver.hits.first)
        assertSigned(hit, secret: hook.secret)
        let body = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(hit.body.utf8)) as? [String: Any])
        XCTAssertEqual(body["type"] as? String, "invoice.document.finalized")
        XCTAssertEqual(body["version"] as? Int, 1)
        XCTAssertEqual((body["tenant_id"] as? String)?.lowercased(), w.tenantA.lowercased())
        XCTAssertEqual((body["data"] as? [String: Any])?["document_id"] as? String, "synthetic")
        XCTAssertEqual(body["id"] as? String, hit.headers.first(name: "X-Hub-Event-Id"))
        XCTAssertEqual(hit.headers.first(name: "X-Hub-Event-Type"), "invoice.document.finalized")
        XCTAssertEqual(hit.headers.first(name: .contentType), "application/json")
        let stored = try await scalar("SELECT secret_enc AS v FROM webhook_endpoints", as: String.self)
        XCTAssertFalse(stored.contains(hook.secret), "secret is never stored as plain text")
    }

    /// Retry with growing delays, same event id each time, then success.
    func testRetryWithBackoffUntilDelivered() async throws {
        receiver = try await .start(statuses: [.internalServerError, .serviceUnavailable, .ok])
        let w = try await world()
        let hook = try await endpoint(w)
        try await publish(w.tenantA)
        for expected in [10, 60] {
            let ran = try await runDue()
            XCTAssertTrue(ran)
            let delay = try await secondsUntilNextAttempt()
            XCTAssertLessThanOrEqual(abs(delay - expected), 2, "delay \(delay), expected \(expected)")
            let early = try await runDue()
            XCTAssertFalse(early, "not before the backoff is over")
            try await makeAllDue()
        }
        try await runDue()
        XCTAssertEqual(receiver.hits.count, 3)
        XCTAssertEqual(Set(receiver.hits.compactMap { $0.headers.first(name: "X-Hub-Event-Id") }).count, 1)
        receiver.hits.forEach { assertSigned($0, secret: hook.secret) }
        let done = try await rowCount("event_deliveries", "state = 'delivered' AND attempts = 3 AND last_status = 200 AND delivered_at IS NOT NULL")
        XCTAssertEqual(done, 1)
    }

    func testGivesUpAfterTheLastAttempt() async throws {
        receiver = try await .start(statuses: Array(repeating: .internalServerError, count: 20))
        let w = try await world()
        _ = try await endpoint(w)
        try await publish(w.tenantA)
        var runs = 0
        while try await runDue() { runs += 1; try await makeAllDue() }
        XCTAssertEqual(runs, 8)
        XCTAssertEqual(receiver.hits.count, 8)
        let failed = try await rowCount("event_deliveries", "state = 'failed' AND attempts = 8 AND last_error = 'http_status'")
        XCTAssertEqual(failed, 1)
    }

    // MARK: SSRF

    func testSSRF_internalAndPlainTargetsAreRefusedWithoutConfiguration() throws {
        let strict = NetworkTargetPolicy()
        for raw in ["https://127.0.0.1/hook", "https://127.1/hook", "https://[::1]/hook", "https://169.254.169.254/latest",
                    "https://2130706433/x", "https://localhost/x"] {
            XCTAssertThrowsError(try WebhookTarget.validate(raw, policy: strict), raw) { XCTAssertEqual($0 as? NetworkTargetError, .notAllowed, raw) }
        }
        for raw in ["https://10.0.0.5/x", "https://printer.local/x"] {
            XCTAssertThrowsError(try WebhookTarget.validate(raw, policy: strict), raw) { XCTAssertEqual($0 as? NetworkTargetError, .localNetworkBlocked, raw) }
        }
        let http = "http://hooks.example.org/x"
        XCTAssertThrowsError(try WebhookTarget.validate(http, policy: strict)) {
            XCTAssertEqual(($0 as? HubError)?.errors, [FieldError(field: "url", code: "https_required")])
        }
        XCTAssertEqual(try WebhookTarget.validate(http, policy: NetworkTargetPolicy(scope: .everything)).url, http)
        for raw in ["http://", "http://hooks.example.org/x#y", "ftp://hooks.example.org/x", "https://user:pw@hooks.example.org/x", "https://hooks.example.org/x#y",
                    "hooks.example.org", "https://", "https://exa%6dple.org/x", "https://hooks.example.org:0/x"] {
            XCTAssertThrowsError(try WebhookTarget.validate(raw, policy: strict), raw) {
                XCTAssertEqual(($0 as? HubError)?.errors, [FieldError(field: "url", code: "invalid")], raw)
            }
        }
        XCTAssertEqual(try WebhookTarget.validate("https://Hooks.Example.ORG/x?a=1", policy: strict).host, "hooks.example.org")
    }

    /// DNS names are resolved before every connect; a name pointing inside is never contacted.
    func testSSRF_nameResolvingToInternalAddressIsNeverContacted() async throws {
        receiver = try await .start()
        let w = try await world()
        _ = try await endpoint(w, url: "https://hooks.example.org:\(receiver.port)/hook")
        try await publish(w.tenantA)
        try await runDue(handler: handler(resolver: { _ in [.v4([127, 0, 0, 1])] }, scope: .localNetwork))
        XCTAssertEqual(receiver.hits.count, 0)
        let refused = try await rowCount("event_deliveries", "state = 'pending' AND last_error = 'target_not_allowed' AND attempts = 1")
        XCTAssertEqual(refused, 1)
    }

    /// Card 7B6E2581: by default plain `http` is for the own network only. A stored name that points to the internet (or moves there) is refused before the connect.
    func testSSRF_plainHTTPNameOutsideTheOwnNetworkIsNeverContacted() async throws {
        receiver = try await .start()
        let w = try await world()
        _ = try await endpoint(w, url: "http://hooks.example.org:\(receiver.port)/hook")
        try await publish(w.tenantA)
        for addresses in [[NetworkTarget.IP.v4([93, 184, 216, 34])], [.v4([192, 168, 1, 20]), .v4([93, 184, 216, 34])]] {
            try await runDue(handler: handler(resolver: { _ in addresses }, scope: .localNetwork))
            try await makeAllDue()
        }
        XCTAssertEqual(receiver.hits.count, 0)
        let refused = try await rowCount("event_deliveries", "state = 'pending' AND last_error = 'https_required' AND attempts = 2")
        XCTAssertEqual(refused, 1)
    }

    /// Card 7B6E2581: saving a plain `http` address resolves the name once, so the reason appears at the field and not only at the first delivery.
    func testPlainHTTPIsSavedOnlyForTheOwnNetwork() async throws {
        let w = try await world()
        let saved = app1.webhookSettings
        defer { app1.webhookSettings = saved }
        app1.webhookSettings.policy = WebhookDelivery.policy([:])
        app1.webhookSettings.resolver = { host in
            switch host {
            case "nas.example.org": [.v4([192, 168, 1, 20])]
            case "hooks.example.org": [.v4([93, 184, 216, 34])]
            case "self.example.org": [.v4([127, 0, 0, 1])]
            default: throw NetworkTargetError.unresolvable
            }
        }
        func code(_ url: String) async throws -> String? {
            let r = try await call(app1, .POST, webhooks(w.tenantA), json: ["url": url, "event_types": ["invoice.document.finalized"]], token: w.alice.token)
            if r.status == .created { return nil }
            return (r.json["errors"] as? [[String: Any]])?.first?["code"] as? String ?? "\(r.status)"
        }
        for (url, expected) in [("http://nas.example.org/x", nil), ("http://192.168.1.20:5678/x", nil), ("http://hooks.example.org/x", "https_required"),
                                ("http://unknown.example.org/x", "https_required"), ("http://self.example.org/x", "target_not_allowed"), ("https://unknown.example.org/x", nil)] as [(String, String?)] {
            let result = try await code(url)
            XCTAssertEqual(result, expected, url)
        }
    }

    func testSSRF_redirectsAreNotFollowed() async throws {
        receiver = try await .start(statuses: [.found])
        let w = try await world()
        _ = try await endpoint(w)
        try await publish(w.tenantA)
        try await runDue()
        XCTAssertEqual(receiver.hits.map(\.path), ["hook"])
        let pending = try await rowCount("event_deliveries", "state = 'pending' AND last_status = 302")
        XCTAssertEqual(pending, 1)
    }

    // MARK: API

    func testEndpointApiValidatesAndSeparatesTenants() async throws {
        receiver = try await .start()
        let w = try await world()
        let mine = try await endpoint(w)
        let unknown = try await call(app1, .POST, webhooks(w.tenantA), json: ["url": receiver.url, "event_types": ["nope.thing.done"]], token: w.alice.token)
        XCTAssertEqual(unknown.status, .unprocessableEntity)
        let none = try await call(app1, .POST, webhooks(w.tenantA), json: ["url": receiver.url, "event_types": [String]()], token: w.alice.token)
        XCTAssertEqual(none.status, .unprocessableEntity)
        let badURL = try await call(app1, .POST, webhooks(w.tenantA), json: ["url": "ftp://x", "event_types": ["invoice.document.finalized"]], token: w.alice.token)
        XCTAssertEqual(badURL.status, .unprocessableEntity)

        let list = try await call(app2, .GET, webhooks(w.tenantA), token: w.alice.token)
        let items = try XCTUnwrap(list.json["items"] as? [[String: Any]])
        XCTAssertEqual(items.map { $0["id"] as? String }, [mine.id])
        XCTAssertNil(items.first?["secret"])
        XCTAssertEqual(list.json["event_types"] as? [String], ["dms.document.classified", "invoice.document.finalized"])

        // another tenant sees and touches nothing
        let created = try await call(app1, .POST, "api/v1/tenants", json: ["name": "Zweiter Mandant"], token: w.alice.token)
        let tenantB = try XCTUnwrap(created.json["id"] as? String)
        try await publish(tenantB)
        let foreignEvents = try await rowCount("event_deliveries")
        XCTAssertEqual(foreignEvents, 0)
        let t = try await call(app1, .GET, webhooks(tenantB), token: w.alice.token)
        XCTAssertEqual((t.json["items"] as? [Any])?.count, 0)
        for (method, path) in [(HTTPMethod.DELETE, "\(webhooks(tenantB))/\(mine.id)"), (.GET, "\(webhooks(tenantB))/\(mine.id)/deliveries")] {
            let r = try await call(app1, method, path, token: w.alice.token)
            XCTAssertEqual(r.status, .notFound, path)
        }

        try await publish(w.tenantA)
        try await runDue()
        let log = try await call(app1, .GET, "\(webhooks(w.tenantA))/\(mine.id)/deliveries", token: w.alice.token)
        let entry = try XCTUnwrap((log.json["items"] as? [[String: Any]])?.first)
        XCTAssertEqual(entry["state"] as? String, "delivered")
        XCTAssertEqual(entry["event_type"] as? String, "invoice.document.finalized")
        XCTAssertEqual(entry["last_status"] as? Int, 200)

        let removed = try await call(app1, .DELETE, "\(webhooks(w.tenantA))/\(mine.id)", token: w.alice.token)
        XCTAssertEqual(removed.status, .noContent)
        let left = try await rowCount("event_deliveries")
        XCTAssertEqual(left, 0)
        try await publish(w.tenantA)
        let after = try await runDue()
        XCTAssertFalse(after)
        let audit = try await rowCount("audit_log", "action IN ('webhook.endpoint.created', 'webhook.endpoint.deleted')")
        XCTAssertEqual(audit, 2)
    }

    /// Card 2197CF55: an endpoint works only while the person who connected it is a member. The operator who set up a company and
    /// left it must not keep receiving its events; the company's own endpoint goes on.
    func testWebhookOfSomeoneWhoLeftIsSilent() async throws {
        receiver = try await .start()
        let w = try await world()
        let theirs = try await endpoint(w)
        let invitation = try await invite(app1, by: w.alice, tenant: w.tenantA, role: "owner")
        let registered = try await register(app1, VirtualAuthenticator(), invite: invitation, handle: "carol")
        XCTAssertEqual(registered.status, .created, "\(registered.json)")
        let carol = session(registered, handle: "carol")
        try await publish(w.tenantA)   // still pending when the person leaves
        let gone = try await call(app1, .DELETE, "api/v1/tenants/\(w.tenantA)/members/\(w.alice.userID)", token: w.alice.token)
        XCTAssertEqual(gone.status, .noContent, "\(gone.json)")

        try await runDue()
        XCTAssertEqual(receiver.hits.count, 0, "an event from before the departure is not sent any more")
        let closed = try await rowCount("event_deliveries", "state = 'failed' AND last_error = 'creator_left' AND attempts = 0")
        XCTAssertEqual(closed, 1)
        try await publish(w.tenantA)
        let deliveries = try await rowCount("event_deliveries")
        XCTAssertEqual(deliveries, 1, "later events create no delivery")

        let own = try await call(app1, .POST, webhooks(w.tenantA), json: ["url": receiver.url, "event_types": ["invoice.document.finalized"]], token: carol.token)
        XCTAssertEqual(own.status, .created, "\(own.json)")
        let list = try await call(app1, .GET, webhooks(w.tenantA), token: carol.token)
        let active = (list.json["items"] as? [[String: Any]] ?? []).reduce(into: [String: Bool]()) { $0[$1["id"] as? String ?? ""] = $1["active"] as? Bool }
        XCTAssertEqual(active, [theirs.id: false, own.json["id"] as? String ?? "": true])
        try await publish(w.tenantA)
        try await runDue()
        XCTAssertEqual(receiver.hits.count, 1)
    }

    /// Events of a disabled module stay in the outbox and are not delivered (ARCHITEKTUR 3.3).
    func testDisabledModuleEventsAreHeld() async throws {
        receiver = try await .start()
        let w = try await world()
        _ = try await endpoint(w)
        try await publish(w.tenantA)
        try await db.raw("UPDATE tenant_modules SET enabled = false WHERE module_key = 'invoice'").run()
        try await runDue()
        XCTAssertEqual(receiver.hits.count, 0)
        let held = try await rowCount("event_deliveries", "state = 'pending' AND attempts = 0")
        XCTAssertEqual(held, 1)
        try await db.raw("UPDATE tenant_modules SET enabled = true WHERE module_key = 'invoice'").run()
        try await makeAllDue()
        try await runDue()
        XCTAssertEqual(receiver.hits.count, 1)
    }
}

/// End to end: a real `App worker` process delivers the event of a real finalization, with one failure in between.
final class WebhookProcessTests: WebhookTestBase {

    private func startWorker(pollMs: Int) throws -> Process {
        guard let bin = WorkerProcessTests.appBinary else { throw XCTSkip("App executable not found next to the test bundle") }
        let p = Process()
        p.executableURL = bin
        p.arguments = ["worker", "--kinds", WebhookDelivery.kind, "--poll-ms", String(pollMs)]
        var env = ProcessInfo.processInfo.environment
        for (k, v) in Self.makeEnv() { env[k] = v }
        p.environment = env
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try p.run()
        return p
    }

    private func stop(_ p: Process) { p.terminate(); p.waitUntilExit() }

    private func waitForHits(_ n: Int, timeout: Double) async throws {
        let end = Date().addingTimeInterval(timeout)
        while receiver.hits.count < n, Date() < end { try await Task.sleep(for: .milliseconds(100)) }
        XCTAssertGreaterThanOrEqual(receiver.hits.count, n, "receiver got \(receiver.hits.count) requests")
    }

    func testFinalizedInvoiceReachesConnectedServiceWithRetry() async throws {
        receiver = try await .start(statuses: [.internalServerError, .ok])
        let w = try await world()
        let hook = try await endpoint(w)
        let settings = try await call(app1, .PUT, base(w.tenantA) + "/settings", json: ["sender_name": "Muster GmbH", "city": "Musterstadt", "currency": "EUR"], token: w.alice.token)
        XCTAssertEqual(settings.status, .ok)
        let series = try await series(w, format: "RE-{N:4}")
        let type = try await call(app1, .POST, base(w.tenantA) + "/document-types",
                                  json: ["code": "invoice", "name": "Rechnung", "kind": "invoice", "default_series_id": series.json["id"] as! String], token: w.alice.token)
        let contact = try await call(app1, .POST, "api/v1/tenants/\(w.tenantA)/contacts", json: ["kind": "organization", "display_name": "Kunde AG"], token: w.alice.token)
        let docs = "api/v1/tenants/\(w.tenantA)/invoice/documents"
        let draft = try await call(app1, .POST, docs, json: [
            "document_type_id": type.json["id"] as! String, "contact_id": contact.json["id"] as! String, "issue_date": "2026-11-23", "delivery_date": "2026-11-23", "currency": "EUR", "price_mode": "net",
            "lines": [["kind": "item", "description": "Beratung", "quantity": "1", "unit_price": "80", "tax_rate": "19"]]], token: w.alice.token)
        XCTAssertEqual(draft.status, .created, "\(draft.json)")
        let id = try XCTUnwrap(draft.json["id"] as? String)

        let worker = try startWorker(pollMs: 200)
        defer { stop(worker) }
        let final = try await call(app1, .POST, docs + "/\(id)/finalize", json: [String: Any](), token: w.alice.token)
        XCTAssertEqual(final.status, .ok, "\(final.json)")

        try await waitForHits(2, timeout: 60)  // first answer 500, second attempt 10 s later
        for hit in receiver.hits {
            assertSigned(hit, secret: hook.secret)
            let body = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(hit.body.utf8)) as? [String: Any])
            XCTAssertEqual((body["data"] as? [String: Any])?["document_id"] as? String, id.lowercased())
        }
        let end = Date().addingTimeInterval(10)
        while try await rowCount("event_deliveries", "state = 'delivered' AND attempts = 2") == 0, Date() < end { try await Task.sleep(for: .milliseconds(100)) }
        let done = try await rowCount("event_deliveries", "state = 'delivered' AND attempts = 2")
        XCTAssertEqual(done, 1)
        // Run record for the CI log: synthetic data only, never the secret.
        let start = receiver.hits[0].at
        for (hit, answer) in zip(receiver.hits, [500, 200]) {
            let header = { (name: String) -> String in hit.headers.first(name: name) ?? "-" }
            print("WEBHOOK-RUN +\(String(format: "%.1f", hit.at.timeIntervalSince(start)))s type=\(header("X-Hub-Event-Type")) event=\(header("X-Hub-Event-Id")) timestamp=\(header("X-Hub-Timestamp")) signature=\(header("X-Hub-Signature")) signature_checked=yes receiver_answered=\(answer) body=\(hit.body)")
        }
        print("WEBHOOK-RUN delivery state=delivered attempts=2")
    }

    /// LISTEN/NOTIFY wakes an idle worker long before its poll interval.
    func testPublishWakesAnIdleWorker() async throws {
        receiver = try await .start()
        let w = try await world()
        _ = try await endpoint(w)
        let worker = try startWorker(pollMs: 60_000)
        defer { stop(worker) }
        let end = Date().addingTimeInterval(20)
        while try await rowCount("pg_stat_activity", "query ILIKE 'LISTEN%'") == 0, Date() < end { try await Task.sleep(for: .milliseconds(100)) }
        try await Task.sleep(for: .seconds(1))  // the worker's first poll is over, it now sleeps for 60 s
        try await publish(w.tenantA)
        try await waitForHits(1, timeout: 10)
    }
}
