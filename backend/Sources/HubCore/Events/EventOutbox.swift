import Foundation
import SQLKit

/// WP-K7 (ARCHITEKTUR 4.9): transactional outbox. Call `publish` on the transaction of the domain change, so both commit or roll back together.
/// One statement writes the event, one delivery per subscribed webhook endpoint and its job; the notification wakes idle workers on commit.
public enum EventOutbox {
    package static let channel = "hub_jobs"

    /// `data` carries identifiers only, never document text or amounts. A repeated `dedupKey` (per tenant and type) is silently ignored.
    public static func publish(_ type: String, version: Int = 1, tenant: UUID, source: String, data: [String: String], dedupKey: String? = nil,
                               on s: any SQLDatabase) async throws {
        let payload = String(decoding: try JSONEncoder().encode(data), as: UTF8.self)
        let created = try await s.raw("""
            WITH e AS (
              INSERT INTO events (tenant_id, type, version, payload, source_module, dedup_key)
              VALUES (\(bind: tenant), \(bind: type), \(bind: version), \(bind: payload)::text::jsonb, \(bind: source), \(bind: dedupKey))
              ON CONFLICT (tenant_id, type, dedup_key) DO NOTHING RETURNING id, tenant_id, type),
            d AS (
              INSERT INTO event_deliveries (event_id, endpoint_id, tenant_id, job_id)
              SELECT e.id, w.id, e.tenant_id, gen_random_uuid() FROM e JOIN webhook_endpoints w ON w.tenant_id = e.tenant_id AND e.type = ANY(w.event_types)
                WHERE \(unsafeRaw: WebhookDelivery.creatorIsMember)
              RETURNING id, job_id)
            INSERT INTO jobs (id, kind, payload) SELECT job_id, \(bind: WebhookDelivery.kind), json_build_object('delivery_id', id)::text FROM d
            RETURNING id
            """).all()
        if !created.isEmpty { try await s.raw("SELECT pg_notify(\(bind: channel), '')").run() }
    }
}
