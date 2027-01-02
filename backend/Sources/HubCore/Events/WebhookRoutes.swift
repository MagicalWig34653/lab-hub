import Vapor
import Foundation

package struct WebhookSettings: Sendable {
    package var box: SecretBox?
    package var policy = NetworkTargetPolicy()
    package var resolver: NetworkTarget.Resolver = NetworkTarget.systemResolver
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

private struct WebhookBody: Content {
    let url: String?
    let event_types: [String]?
}

private func endpointID(_ req: Request) throws -> UUID {
    guard let id = req.parameters.get("webhook", as: UUID.self) else { throw HubError(.notFound, "not_found") }
    return id
}

private func webhookResponse(_ data: Data, status: HTTPResponseStatus = .ok) -> Response {
    var headers = HTTPHeaders()
    headers.contentType = .json
    headers.replaceOrAdd(name: .cacheControl, value: "no-store")
    return Response(status: status, headers: headers, body: .init(data: data))
}

package func registerWebhookRoutes(_ app: Application) {
    let tenant = TenantRouteBuilder(app, api: app.grouped("api", "v1").grouped(SessionMiddleware()))

    tenant.on(.GET, "webhooks", permission: WebhookPermission.read) { req async throws -> Response in
        let data = try await Webhooks.list(tenant: req.requireTenant().tenantID, eventTypes: req.application.hubModules.eventTypes, on: req.db)
        return webhookResponse(data)
    }

    tenant.on(.POST, "webhooks", permission: WebhookPermission.manage) { req async throws -> Response in
        let body = try? req.content.decode(WebhookBody.self)
        let created = try await Webhooks.create(
            url: body?.url, eventTypes: body?.event_types, availableEvents: req.application.hubModules.eventTypes,
            settings: req.application.webhookSettings, tenant: req.requireTenant().tenantID,
            actor: req.requireAuth().user.id, requestID: req.requestId, on: req.db
        )
        return try webhookResponse(JSONEncoder().encode(created), status: .created)
    }

    tenant.on(.DELETE, "webhooks", ":webhook", permission: WebhookPermission.manage) { req async throws -> Response in
        try await Webhooks.delete(
            endpointID(req), tenant: req.requireTenant().tenantID, actor: req.requireAuth().user.id, requestID: req.requestId, on: req.db
        )
        return Response(status: .noContent)
    }

    tenant.on(.GET, "webhooks", ":webhook", "deliveries", permission: WebhookPermission.read) { req async throws -> Response in
        let data = try await Webhooks.deliveries(endpointID(req), tenant: req.requireTenant().tenantID, on: req.db)
        return webhookResponse(data)
    }
}
