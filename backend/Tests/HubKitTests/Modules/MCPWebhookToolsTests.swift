import XCTVapor
@testable import HubKit

final class MCPWebhookToolsTests: WebhookTestBase {
    private let readScope = "tenant.webhook.read"
    private let manageScope = "tenant.webhook.manage"
    private let toolNames = ["webhook_create", "webhook_delete", "webhook_deliveries", "webhook_list"]

    private func issue(_ session: TestSession, tenant: String, scopes: [String]) async throws -> Resp {
        try await call(app1, .POST, "api/v1/auth/api-tokens", json: ["name": "Webhook MCP", "tenant_id": tenant, "scopes": scopes], token: session.token)
    }

    private func token(_ session: TestSession, tenant: String, scopes: [String]) async throws -> String {
        let response = try await issue(session, tenant: tenant, scopes: scopes)
        XCTAssertEqual(response.status, .created)
        return try XCTUnwrap(response.json["token"] as? String)
    }

    private func rpc(_ app: Application, _ token: String, _ method: String, _ params: [String: Any] = [:]) async throws -> [String: Any] {
        let response = try await call(app, .POST, "mcp", json: ["jsonrpc": "2.0", "id": 1, "method": method, "params": params], token: token)
        XCTAssertEqual(response.status, .ok)
        return try XCTUnwrap(response.json["result"] as? [String: Any])
    }

    private func names(_ token: String) async throws -> [String] {
        let result = try await rpc(app2, token, "tools/list")
        return try XCTUnwrap(result["tools"] as? [[String: Any]]).compactMap { $0["name"] as? String }.sorted()
    }

    private func tool(_ app: Application, _ token: String, _ name: String, _ arguments: [String: Any] = [:]) async throws -> [String: Any] {
        let result = try await rpc(app, token, "tools/call", ["name": name, "arguments": arguments])
        return try XCTUnwrap(result["structuredContent"] as? [String: Any])
    }

    private func code(_ result: [String: Any]) -> String? { (result["error"] as? [String: Any])?["code"] as? String }

    // AK-K7-4: a tenant owner works through MCP against the same state as the HTTP routes.
    func testOwnerCreatesReadsDeliveryAndDeletesAcrossInstances() async throws {
        receiver = try await .start()
        let w = try await world()
        let access = try await token(w.alice, tenant: w.tenantA, scopes: [readScope, manageScope])
        let listed = try await names(access)
        XCTAssertEqual(listed, toolNames)

        let created = try await tool(app1, access, "webhook_create", ["url": receiver.url, "event_types": ["invoice.document.finalized"]])
        let id = try XCTUnwrap(created["id"] as? String)
        XCTAssertTrue(try XCTUnwrap(created["secret"] as? String).hasPrefix("whsec_"))
        let path = webhooks(w.tenantA)
        let rest = try await call(app2, .GET, path, token: w.alice.token)
        let list = try await tool(app2, access, "webhook_list")
        XCTAssertEqual(list["event_types"] as? [String], rest.json["event_types"] as? [String])
        let items = try XCTUnwrap(list["items"] as? [[String: Any]])
        XCTAssertEqual(items.first?["id"] as? String, id)
        XCTAssertEqual(items.first?["active"] as? Bool, true)
        XCTAssertNil(items.first?["secret"])

        try await publish(w.tenantA)
        try await runDue()
        let deliveries = try await tool(app2, access, "webhook_deliveries", ["id": id])
        let delivered = try XCTUnwrap((deliveries["items"] as? [[String: Any]])?.first)
        XCTAssertEqual(delivered["state"] as? String, "delivered")
        XCTAssertEqual(delivered["last_status"] as? Int, 200)
        XCTAssertEqual(delivered["event_type"] as? String, "invoice.document.finalized")

        let otherTenant = try await call(app1, .POST, "api/v1/tenants", json: ["name": "Second tenant"], token: w.alice.token)
        let otherID = try XCTUnwrap(otherTenant.json["id"] as? String)
        let other = try await token(w.alice, tenant: otherID, scopes: [readScope, manageScope])
        let foreignList = try await tool(app2, other, "webhook_list")
        XCTAssertEqual((foreignList["items"] as? [[String: Any]])?.count, 0)
        for name in ["webhook_deliveries", "webhook_delete"] {
            let foreign = try await tool(app2, other, name, ["id": id])
            XCTAssertEqual(code(foreign), "not_found")
        }

        let deleted = try await tool(app2, access, "webhook_delete", ["id": id])
        XCTAssertEqual(deleted["deleted"] as? Bool, true)
        let after = try await call(app1, .GET, path, token: w.alice.token)
        XCTAssertEqual((after.json["items"] as? [[String: Any]])?.count, 0)
    }

    // AK-K7-5: the token needs explicit scopes and every call requires the current tenant role.
    func testScopeAndCurrentTenantRoleAreBothRequired() async throws {
        let w = try await world()
        let read = try await token(w.alice, tenant: w.tenantA, scopes: [readScope])
        let listed = try await names(read)
        XCTAssertEqual(listed, ["webhook_deliveries", "webhook_list"])
        let denied = try await tool(app1, read, "webhook_create")
        XCTAssertEqual(code(denied), "insufficient_scope")

        let owner = try await addUser("owner", handle: "owner2", tenant: w.tenantA, by: w.alice)
        let access = try await token(owner, tenant: w.tenantA, scopes: [readScope, manageScope])
        let before = try await names(access)
        XCTAssertEqual(before, toolNames)
        let path = "api/v1/tenants/\(w.tenantA)/members/\(owner.userID)"
        let changed = try await call(app1, .PATCH, path, json: ["role": "member"], token: w.alice.token)
        XCTAssertEqual(changed.status, .ok)
        let refused = try await issue(owner, tenant: w.tenantA, scopes: [readScope])
        XCTAssertEqual(refused.status, .unprocessableEntity)
        let remaining = try await names(access)
        XCTAssertEqual(remaining, [])
        for name in toolNames {
            let result = try await tool(app2, access, name)
            XCTAssertEqual(code(result), "forbidden", name)
        }
    }
}
