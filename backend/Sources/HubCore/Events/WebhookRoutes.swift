import Vapor
import Foundation
import SQLKit
import Crypto

// WP-K7: endpoints of the connected services, per tenant. No endpoint means nothing is sent; only holders of `tenant.webhook.manage` can create one.

package struct WebhookSettings: Sendable {
    package var box: SecretBox?
    package var policy = NetworkTargetPolicy()
}

extension Application {
    private struct WebhookSettingsKey: StorageKey { typealias Value = WebhookSettings }
    package var webhookSettings: WebhookSettings {
        get { storage[WebhookSettingsKey.self] ?? WebhookSettings() }
        set { storage[WebhookSettingsKey.self] = newValue }
    }
}

public func configureWebhooks(_ app: Application, environment: [String: String]) {
    app.webhookSettings = WebhookSettings(box: WebhookDelivery.secretBox(environment), policy: WebhookDelivery.policy(environment))
}

private struct WebhookBody: Content { let url: String?; let event_types: [String]? }

private func endpointID(_ req: Request) async throws -> UUID {
    guard let id = req.parameters.get("webhook", as: UUID.self),
          try await sql(req.db).raw("SELECT 1 AS x FROM webhook_endpoints WHERE id = \(bind: id) AND tenant_id = \(bind: try req.requireTenant().tenantID)").first() != nil
    else { throw HubError(.notFound, "not_found") }
    return id
}

private func rows(_ query: SQLQueryString, _ req: Request) async throws -> String {
    let row = try await sql(req.db).raw("SELECT coalesce(json_agg(r), '[]')::text AS j FROM (\(query)) r").first()
    return try row?.decode(column: "j", as: String.self) ?? "[]"
}

private func json(_ text: String) -> Response {
    Response(status: .ok, headers: ["Content-Type": "application/json; charset=utf-8"], body: .init(string: text))
}

package func registerWebhookRoutes(_ app: Application) {
    let tenant = TenantRouteBuilder(app, api: app.grouped("api", "v1").grouped(SessionMiddleware()))

    tenant.on(.GET, "webhooks", permission: "tenant.webhook.read") { req async throws -> Response in
        let types = req.application.hubModules.eventTypes
        let items = try await rows("""
            SELECT w.id, w.url, w.event_types, \(unsafeRaw: WebhookDelivery.creatorIsMember) AS active, to_char(w.created_at AT TIME ZONE 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS"Z"') AS created_at
            FROM webhook_endpoints w WHERE w.tenant_id = \(bind: try req.requireTenant().tenantID) ORDER BY w.created_at, w.id
            """, req)
        return json("{\"items\":\(items),\"event_types\":\(String(decoding: try JSONEncoder().encode(types), as: UTF8.self))}")
    }

    tenant.on(.POST, "webhooks", permission: "tenant.webhook.manage") { req async throws -> Response in
        let tenantID = try req.requireTenant().tenantID, actor = try req.requireAuth().user.id, requestID = req.requestId
        let body = try? req.content.decode(WebhookBody.self)
        let settings = req.application.webhookSettings
        guard let raw = body?.url else { throw HubError.invalid("url", "required") }
        let target: WebhookTarget.Target
        do { target = try WebhookTarget.validate(raw, policy: settings.policy) }
        catch let e as NetworkTargetError { throw HubError.invalid("url", e.code) }
        let types = Array(Set(body?.event_types ?? [])).sorted()
        guard !types.isEmpty else { throw HubError.invalid("event_types", "required") }
        guard types.allSatisfy(req.application.hubModules.eventTypes.contains) else { throw HubError.invalid("event_types") }
        guard let box = settings.box else { throw HubError.invalid("url", "secret_key_missing") }
        let id = UUID()
        let secret = "whsec_" + SymmetricKey(size: .bits256).withUnsafeBytes { Data($0).hexString }
        let sealed = try box.seal(secret, aad: WebhookDelivery.associatedData(tenant: tenantID, endpoint: id))
        try await req.db.transaction { tx in
            let s = try sql(tx)
            try await s.raw("""
                INSERT INTO webhook_endpoints (id, tenant_id, url, secret_enc, event_types, created_by)
                VALUES (\(bind: id), \(bind: tenantID), \(bind: target.url), \(bind: sealed), \(bind: types)::text[], \(bind: actor))
                """).run()
            try await AuditLog.record(AuditEvent(action: "webhook.endpoint.created", actor: actor, tenant: tenantID, subjectType: "webhook.endpoint",
                                                 subjectID: id.uuidString, requestID: requestID), on: s)
        }
        return try jsonResponse(["id": id.uuidString.lowercased(), "url": target.url, "event_types": types, "secret": secret], status: .created)
    }

    tenant.on(.DELETE, "webhooks", ":webhook", permission: "tenant.webhook.manage") { req async throws -> Response in
        let id = try await endpointID(req)
        let tenantID = try req.requireTenant().tenantID, actor = try req.requireAuth().user.id, requestID = req.requestId
        try await req.db.transaction { tx in
            let s = try sql(tx)
            try await s.raw("DELETE FROM webhook_endpoints WHERE id = \(bind: id) AND tenant_id = \(bind: tenantID)").run()
            try await AuditLog.record(AuditEvent(action: "webhook.endpoint.deleted", actor: actor, tenant: tenantID, subjectType: "webhook.endpoint",
                                                 subjectID: id.uuidString, requestID: requestID), on: s)
        }
        return Response(status: .noContent)
    }

    tenant.on(.GET, "webhooks", ":webhook", "deliveries", permission: "tenant.webhook.read") { req async throws -> Response in
        let id = try await endpointID(req)
        let items = try await rows("""
            SELECT d.id, d.event_id, e.type AS event_type, d.state, d.attempts, d.last_status, d.last_error,
              to_char(d.created_at AT TIME ZONE 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS"Z"') AS created_at,
              to_char(d.next_attempt_at AT TIME ZONE 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS"Z"') AS next_attempt_at,
              to_char(d.delivered_at AT TIME ZONE 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS"Z"') AS delivered_at
            FROM event_deliveries d JOIN events e ON e.id = d.event_id WHERE d.endpoint_id = \(bind: id) ORDER BY d.created_at DESC, d.id LIMIT 100
            """, req)
        return json("{\"items\":\(items)}")
    }
}
