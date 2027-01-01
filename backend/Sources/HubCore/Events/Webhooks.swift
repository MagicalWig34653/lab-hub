import Crypto
import Fluent
import Foundation
import SQLKit

enum WebhookPermission {
    static let read = "tenant.webhook.read"
    static let manage = "tenant.webhook.manage"
    static let all: Set<String> = [read, manage]
}

enum Webhooks {
    struct Created: Encodable {
        let id: String
        let url: String
        let event_types: [String]
        let secret: String
    }

    static func list(tenant: UUID, eventTypes: [String], on db: any Database) async throws -> Data {
        let items = try await rows("""
            SELECT w.id, w.url, w.event_types, \(unsafeRaw: WebhookDelivery.creatorIsMember) AS active,
              to_char(w.created_at AT TIME ZONE 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS"Z"') AS created_at
            FROM webhook_endpoints w WHERE w.tenant_id = \(bind: tenant) ORDER BY w.created_at, w.id
            """, on: try sql(db))
        let types = String(decoding: try JSONEncoder().encode(eventTypes), as: UTF8.self)
        return Data("{\"items\":\(items),\"event_types\":\(types)}".utf8)
    }

    static func create(url: String?, eventTypes: [String]?, availableEvents: [String], settings: WebhookSettings,
                       tenant: UUID, actor: UUID, requestID: String, on db: any Database) async throws -> Created {
        guard let url else { throw HubError.invalid("url", "required") }
        let target: WebhookTarget.Target
        do {
            target = try WebhookTarget.validate(url, policy: settings.policy)
            // Plain `http` is only for the own network, and for a name only DNS can tell. A name the hub cannot resolve is not shown to be local.
            if target.isPlain, settings.policy.scope == .localNetwork { _ = try await WebhookTarget.addresses(target, policy: settings.policy, resolver: settings.resolver) }
        } catch NetworkTargetError.unresolvable { throw WebhookTarget.httpsRequired
        } catch let error as NetworkTargetError { throw HubError.invalid("url", error.code) }
        let types = Array(Set(eventTypes ?? [])).sorted()
        guard !types.isEmpty else { throw HubError.invalid("event_types", "required") }
        guard types.allSatisfy(availableEvents.contains) else { throw HubError.invalid("event_types") }
        guard let box = settings.box else { throw HubError.invalid("url", "secret_key_missing") }

        let id = UUID()
        let secret = "whsec_" + SymmetricKey(size: .bits256).withUnsafeBytes { Data($0).hexString }
        let sealed = try box.seal(secret, aad: WebhookDelivery.associatedData(tenant: tenant, endpoint: id))
        try await inTransaction(db) { s in
            try await s.raw("""
                INSERT INTO webhook_endpoints (id, tenant_id, url, secret_enc, event_types, created_by)
                VALUES (\(bind: id), \(bind: tenant), \(bind: target.url), \(bind: sealed), \(bind: types)::text[], \(bind: actor))
                """).run()
            try await AuditLog.record(AuditEvent(action: "webhook.endpoint.created", actor: actor, tenant: tenant, subjectType: "webhook.endpoint",
                                                 subjectID: id.uuidString, requestID: requestID), on: s)
        }
        return Created(id: id.uuidString.lowercased(), url: target.url, event_types: types, secret: secret)
    }

    static func delete(_ id: UUID, tenant: UUID, actor: UUID, requestID: String, on db: any Database) async throws {
        try await inTransaction(db) { s in
            let deleted = try await s.raw("""
                DELETE FROM webhook_endpoints WHERE id = \(bind: id) AND tenant_id = \(bind: tenant) RETURNING id
                """).first()
            guard deleted != nil else { throw HubError(.notFound, "not_found") }
            try await AuditLog.record(AuditEvent(action: "webhook.endpoint.deleted", actor: actor, tenant: tenant, subjectType: "webhook.endpoint",
                                                 subjectID: id.uuidString, requestID: requestID), on: s)
        }
    }

    static func deliveries(_ id: UUID, tenant: UUID, on db: any Database) async throws -> Data {
        let s = try sql(db)
        let endpoint = try await s.raw("""
            SELECT id FROM webhook_endpoints WHERE id = \(bind: id) AND tenant_id = \(bind: tenant)
            """).first()
        guard endpoint != nil else { throw HubError(.notFound, "not_found") }
        let items = try await rows("""
            SELECT d.id, d.event_id, e.type AS event_type, d.state, d.attempts, d.last_status, d.last_error,
              to_char(d.created_at AT TIME ZONE 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS"Z"') AS created_at,
              to_char(d.next_attempt_at AT TIME ZONE 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS"Z"') AS next_attempt_at,
              to_char(d.delivered_at AT TIME ZONE 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS"Z"') AS delivered_at
            FROM event_deliveries d JOIN events e ON e.id = d.event_id AND e.tenant_id = d.tenant_id
            WHERE d.endpoint_id = \(bind: id) AND d.tenant_id = \(bind: tenant) ORDER BY d.created_at DESC, d.id LIMIT 100
            """, on: s)
        return Data("{\"items\":\(items)}".utf8)
    }

    private static func rows(_ query: SQLQueryString, on db: any SQLDatabase) async throws -> String {
        let row = try await db.raw("SELECT coalesce(json_agg(r), '[]')::text AS j FROM (\(query)) r").first()
        return try row?.decode(column: "j", as: String.self) ?? "[]"
    }
}
