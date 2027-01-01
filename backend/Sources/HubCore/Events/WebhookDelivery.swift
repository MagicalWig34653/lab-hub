import Foundation
import Vapor
import SQLKit
import Crypto
import AsyncHTTPClient

// WP-K7: delivery of one event to one endpoint as job `webhook.deliver`. At least once; receivers deduplicate on `X-Hub-Event-Id`.
// Every attempt is its own job, so the backoff is a `run_at` in the database. A dead instance loses its lease and another worker repeats the attempt.

package enum WebhookTarget {
    package struct Target: Sendable { package let url: String; package let host: String; package let isPlain: Bool }

    /// Static check when the endpoint is saved and again before every send. Names are additionally resolved before the connect.
    /// `WEBHOOK_ALLOW_INTERNAL_TARGETS` (card 7B6E2581): by default devices in the own network are allowed, also by plain `http`. For names `addresses` decides
    /// that after resolving. `http` to the internet and the server itself need an explicit `true`; `false` leaves only `https` to the internet.
    package static func validate(_ raw: String, policy: NetworkTargetPolicy) throws -> Target {
        guard raw.utf8.count <= 2000, var parts = URLComponents(string: raw), let scheme = parts.scheme?.lowercased(),
              scheme == "https" || scheme == "http",
              parts.user == nil, parts.password == nil, parts.fragment == nil, parts.port.map({ (1...65535).contains($0) }) ?? true,
              let host = parts.percentEncodedHost?.lowercased(), !host.isEmpty,
              host.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || ".-_:[]".contains($0)) }) else { throw HubError.invalid("url") }
        // The connection pin is looked up by the exact host string of the URL.
        parts.scheme = scheme
        parts.percentEncodedHost = host
        guard let url = parts.string else { throw HubError.invalid("url") }
        guard policy.permits(host: host) else { throw NetworkTargetError.notAllowed }
        let target = Target(url: url, host: host, isPlain: scheme == "http")
        if target.isPlain, policy.scope != .everything {
            guard policy.scope == .localNetwork, NetworkTarget.parseLiteral(host).map(NetworkTarget.isLocalNetwork) ?? true else { throw httpsRequired }
        }
        return target
    }

    /// Addresses the hub may connect to now. Outside `everything`, plain `http` needs every one of them in the own network.
    static func addresses(_ target: Target, policy: NetworkTargetPolicy, resolver: NetworkTarget.Resolver) async throws -> [NetworkTarget.IP] {
        let ips = try await NetworkTarget.resolve(host: target.host, policy: policy, resolver: resolver)
        guard !target.isPlain || policy.scope == .everything || ips.allSatisfy(NetworkTarget.isLocalNetwork) else { throw httpsRequired }
        return ips
    }

    static let httpsRequired = HubError.invalid("url", "https_required")
}

public enum WebhookDelivery {
    public static let kind = "webhook.deliver"
    /// Wait after a failed attempt 1...7; the eighth failure is final (about 21 hours in total).
    static let backoffSeconds = [10, 60, 300, 1800, 7200, 21600, 43200]
    private static let heldSeconds = 3600

    package static func secretBox(_ environment: [String: String]) -> SecretBox? { SecretBox.fromEnvironment(environment, info: "labhub-webhook") }
    package static func policy(_ environment: [String: String]) -> NetworkTargetPolicy {
        NetworkTargetPolicy(operatorSwitch: environment["WEBHOOK_ALLOW_INTERNAL_TARGETS"])
    }
    static func associatedData(tenant: UUID, endpoint: UUID) -> Data { Data("webhook:\(tenant.uuidString):\(endpoint.uuidString)".utf8) }

    static func signature(secret: String, timestamp: String, body: String) -> String {
        "v1=" + HMAC<SHA256>.authenticationCode(for: Data("\(timestamp).\(body)".utf8), using: SymmetricKey(data: Data(secret.utf8))).hexString
    }

    package static func handler(box: SecretBox?, policy: NetworkTargetPolicy, resolver: @escaping NetworkTarget.Resolver = NetworkTarget.systemResolver) -> JobHandler {
        { job, s in try await deliver(job, box: box, policy: policy, resolver: resolver, on: s) }
    }

    private struct Payload: Decodable { let delivery_id: UUID }

    /// An endpoint `w` works, like an access token, only while the person who connected it belongs to the company and is not blocked: someone who
    /// left must not keep receiving its events at an address of their own.
    static let creatorIsMember = "EXISTS (SELECT 1 FROM memberships m JOIN users u ON u.id = m.user_id WHERE m.tenant_id = w.tenant_id AND m.user_id = w.created_by AND u.disabled_at IS NULL)"

    private static func deliver(_ job: ClaimedJob, box: SecretBox?, policy: NetworkTargetPolicy, resolver: NetworkTarget.Resolver, on s: any SQLDatabase) async throws {
        guard let payload = try? JSONDecoder().decode(Payload.self, from: Data(job.payload.utf8)) else { throw PermanentJobError(code: "payload_invalid") }
        // Only the job named in the delivery may act on it: a repeated or outdated run finds nothing.
        guard let row = try await s.raw("""
            SELECT d.tenant_id, d.endpoint_id, d.attempts, w.url, w.secret_enc, e.id AS event_id, e.type, e.source_module, \(unsafeRaw: creatorIsMember) AS active,
              jsonb_build_object('id', e.id, 'type', e.type, 'version', e.version, 'tenant_id', e.tenant_id, 'data', e.payload,
                'occurred_at', to_char(e.occurred_at AT TIME ZONE 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS"Z"'))::text AS body
            FROM event_deliveries d JOIN events e ON e.id = d.event_id JOIN webhook_endpoints w ON w.id = d.endpoint_id
            WHERE d.id = \(bind: payload.delivery_id) AND d.job_id = \(bind: job.id) AND d.state = 'pending'
            """).first() else { return }
        let tenant = try row.decode(column: "tenant_id", as: UUID.self)
        guard try row.decode(column: "active", as: Bool.self) else {
            try await record(payload.delivery_id, job: job.id, attempted: false, status: nil, error: "creator_left", state: "failed", retryIn: nil, on: s)
            return
        }
        let source = try row.decode(column: "source_module", as: String.self)
        if source != "core", !(try await ModuleService.isActive(source, tenant: tenant, on: s)) {
            // ARCHITEKTUR 3.3: events of a disabled module stay in the outbox.
            try await record(payload.delivery_id, job: job.id, attempted: false, status: nil, error: "module_disabled", state: "pending", retryIn: heldSeconds, on: s)
            return
        }
        var status: Int?
        var failure: String?
        do {
            guard let box else { throw DeliveryError(code: "secret_key_missing") }
            let endpoint = try row.decode(column: "endpoint_id", as: UUID.self)
            let secret: String
            do { secret = try box.open(try row.decode(column: "secret_enc", as: String.self), aad: associatedData(tenant: tenant, endpoint: endpoint)) }
            catch { throw DeliveryError(code: "secret_unreadable") }
            let body = try row.decode(column: "body", as: String.self)
            let timestamp = String(Int(Date().timeIntervalSince1970))
            var request = HTTPClientRequest(url: "")
            request.method = .POST
            request.headers = [
                "Content-Type": "application/json", "User-Agent": "lab-hub-webhook",
                "X-Hub-Event-Id": try row.decode(column: "event_id", as: UUID.self).uuidString.lowercased(),
                "X-Hub-Event-Type": try row.decode(column: "type", as: String.self),
                "X-Hub-Timestamp": timestamp,
                "X-Hub-Signature": signature(secret: secret, timestamp: timestamp, body: body)]
            request.body = .bytes(ByteBuffer(string: body))
            status = try await send(request, to: try row.decode(column: "url", as: String.self), policy: policy, resolver: resolver)
            if !(200..<300).contains(status!) { failure = "http_status" }
        } catch is CancellationError {
            throw CancellationError()
        } catch let e as DeliveryError {
            failure = e.code
        } catch let e as NetworkTargetError {
            failure = e.code
        } catch let e as HubError {
            // The stored URL no longer passes the rules: switch turned off, or a plain `http` name that points to the internet.
            failure = e.errors.first?.code == "https_required" ? "https_required" : "target_not_allowed"
        } catch {
            failure = "unreachable"
        }
        let attempt = try row.decode(column: "attempts", as: Int.self) + 1
        let retry = failure != nil && attempt <= backoffSeconds.count ? backoffSeconds[attempt - 1] : nil
        try await record(payload.delivery_id, job: job.id, attempted: true, status: status, error: failure,
                         state: failure == nil ? "delivered" : retry == nil ? "failed" : "pending", retryIn: retry, on: s)
    }

    private struct DeliveryError: Error { let code: String }

    /// One POST. The connection goes to an address that was just checked (no second DNS lookup), redirects are not followed.
    private static func send(_ request: HTTPClientRequest, to url: String, policy: NetworkTargetPolicy, resolver: NetworkTarget.Resolver) async throws -> Int {
        let target = try WebhookTarget.validate(url, policy: policy)
        let addresses = try await WebhookTarget.addresses(target, policy: policy, resolver: resolver)
        var configuration = HTTPClient.Configuration(redirectConfiguration: .disallow)
        configuration.timeout = .init(connect: .seconds(10), read: .seconds(10))
        if NetworkTarget.parseLiteral(target.host) == nil, let first = addresses.first { configuration.dnsOverride = [target.host: first.text] }
        let client = HTTPClient(eventLoopGroupProvider: .singleton, configuration: configuration)
        var request = request
        request.url = target.url
        do {
            let response = try await client.execute(request, timeout: .seconds(10))
            _ = try? await response.body.collect(upTo: 64 * 1024)
            try await client.shutdown()
            return Int(response.status.code)
        } catch {
            try? await client.shutdown()
            throw error
        }
    }

    /// Writes the outcome and, for a retry, the next job in one statement.
    private static func record(_ delivery: UUID, job: UUID, attempted: Bool, status: Int?, error: String?, state: String, retryIn: Int?, on s: any SQLDatabase) async throws {
        try await s.raw("""
            WITH d AS (
              UPDATE event_deliveries SET state = \(bind: state), attempts = attempts + \(bind: attempted ? 1 : 0), last_status = \(bind: status), last_error = \(bind: error),
                delivered_at = CASE WHEN \(bind: state) = 'delivered' THEN now() END,
                next_attempt_at = now() + make_interval(secs => \(bind: retryIn)::int),
                job_id = CASE WHEN \(bind: retryIn)::int IS NULL THEN job_id ELSE gen_random_uuid() END
              WHERE id = \(bind: delivery) AND job_id = \(bind: job) AND state = 'pending'
              RETURNING id, job_id, state, next_attempt_at)
            INSERT INTO jobs (id, kind, payload, run_at)
            SELECT job_id, \(bind: kind), json_build_object('delivery_id', id)::text, next_attempt_at FROM d WHERE next_attempt_at IS NOT NULL
            """).run()
    }

    /// A delivery whose job ran out of leases (the process died on every attempt) is closed as failed.
    package static let sweep: JobSweep = { s in
        try await s.raw("""
            UPDATE event_deliveries d SET state = 'failed', last_error = 'worker_crashed', next_attempt_at = NULL
            FROM jobs j WHERE d.state = 'pending' AND j.id = d.job_id AND j.state = 'failed_permanent'
            """).run()
    }
}
