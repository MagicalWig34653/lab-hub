import Foundation

func webhookMCPTools(settings: WebhookSettings, eventTypes: [String]) -> [MCPTool] {
    let empty = #"{"type":"object","properties":{},"additionalProperties":false}"#
    let endpoint = #"{"type":"object","properties":{"id":{"type":"string","format":"uuid"}},"required":["id"],"additionalProperties":false}"#
    let create = """
        {"type":"object","properties":{"url":{"type":"string","format":"uri"},"event_types":{"type":"array","minItems":1,"items":{"type":"string"}}},"required":["url","event_types"],"additionalProperties":false}
        """

    return [
        MCPTool(name: "webhook_list", title: "List connected services",
                description: "Lists webhook endpoints in this tenant and the event types they can subscribe to. It never includes signing secrets.",
                scope: WebhookPermission.read, permission: WebhookPermission.read, readOnly: true, inputSchema: empty) { context, arguments in
            try arguments.only([])
            return try await Webhooks.list(tenant: context.tenant, eventTypes: eventTypes, on: context.db)
        },
        MCPTool(name: "webhook_deliveries", title: "Read webhook deliveries",
                description: "Shows the 100 most recent deliveries for a webhook, including outcomes and any scheduled retries.",
                scope: WebhookPermission.read, permission: WebhookPermission.read, readOnly: true, inputSchema: endpoint) { context, arguments in
            try arguments.only(["id"])
            return try await Webhooks.deliveries(arguments.requiredUUID("id"), tenant: context.tenant, on: context.db)
        },
        MCPTool(name: "webhook_create", title: "Connect a service",
                description: "Registers a URL to receive the selected events from this tenant. Save the signing secret securely at the connected service: it is returned only once, in this result.",
                scope: WebhookPermission.manage, permission: WebhookPermission.manage, readOnly: false, openWorld: true, inputSchema: create) { context, arguments in
            try arguments.only(["url", "event_types"])
            let created = try await Webhooks.create(
                url: arguments.values["url"] as? String, eventTypes: arguments.values["event_types"] as? [String],
                availableEvents: eventTypes, settings: settings, tenant: context.tenant,
                actor: context.user, requestID: context.requestID, on: context.db
            )
            return try mcpResult(created)
        },
        MCPTool(name: "webhook_delete", title: "Remove a connected service",
                description: "Removes the webhook and its delivery history. This stops further scheduled deliveries to this endpoint.",
                scope: WebhookPermission.manage, permission: WebhookPermission.manage, readOnly: false, destructive: true, inputSchema: endpoint) { context, arguments in
            try arguments.only(["id"])
            try await Webhooks.delete(arguments.requiredUUID("id"), tenant: context.tenant, actor: context.user, requestID: context.requestID, on: context.db)
            return try mcpResult(["deleted": true])
        }
    ]
}
