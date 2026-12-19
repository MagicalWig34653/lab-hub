import SQLKit
import XCTVapor
@testable import HubCore
@testable import HubKit

/// Card CFEFB4A7: the instance operator's AI client reads the backup state and starts a backup over MCP. Target and
/// credentials stay in the PWA.
final class MCPBackupTests: DMSTestBase {
    let bothScopes = ["backup.read", "backup.run"]

    override class func makeEnv() -> [String: String] {
        var env = super.makeEnv()
        env["SECRET_KEY"] = String(repeating: "k", count: 40)
        env["BACKUP_INTERVAL_HOURS"] = "24"
        return env
    }

    private func createToken(_ s: TestSession, tenant: String, scopes: [String]) async throws -> Resp {
        try await call(app1, .POST, "api/v1/auth/api-tokens", json: ["name": "MCP", "scopes": scopes, "tenant_id": tenant], token: s.token)
    }
    private func token(_ s: TestSession, tenant: String, scopes: [String]) async throws -> String {
        let r = try await createToken(s, tenant: tenant, scopes: scopes)
        XCTAssertEqual(r.status, .created, "\(r.json)")
        return r.json["token"] as? String ?? ""
    }
    private func rpc(_ token: String?, _ method: String, _ params: [String: Any] = [:]) async throws -> Resp {
        try await call(app1, .POST, "mcp", json: ["jsonrpc": "2.0", "id": 1, "method": method, "params": params], token: token)
    }
    private func tool(_ token: String, _ name: String, _ arguments: [String: Any] = [:]) async throws -> (error: Bool, value: [String: Any]) {
        let result = try await rpc(token, "tools/call", ["name": name, "arguments": arguments]).json["result"] as? [String: Any] ?? [:]
        return (result["isError"] as? Bool ?? true, result["structuredContent"] as? [String: Any] ?? [:])
    }
    private func code(_ r: (error: Bool, value: [String: Any])) -> String? { (r.value["error"] as? [String: Any])?["code"] as? String }
    private func tools(_ token: String) async throws -> [[String: Any]] {
        (try await rpc(token, "tools/list").json["result"] as? [String: Any])?["tools"] as? [[String: Any]] ?? []
    }
    private func names(_ token: String) async throws -> [String] { try await tools(token).compactMap { $0["name"] as? String }.sorted() }
    private func requested() async throws -> Int {
        try await scalar("SELECT count(requested_at)::bigint AS v FROM backup_status", as: Int.self)
    }

    func testOperatorReadsTheStateAndStartsABackup() async throws {
        let w = try await world()
        let t = try await token(w.alice, tenant: w.tenantA, scopes: bothScopes)
        let listed = try await names(t)
        XCTAssertEqual(listed, ["backup_run", "backup_status"])

        try await db.raw("UPDATE backup_status SET last_success_at = now(), latest_name = '2026-01-01_000000'").run()
        var r = try await tool(t, "backup_status")
        XCTAssertFalse(r.error, "\(r.value)")
        XCTAssertEqual(r.value["state"] as? String, "ok")
        XCTAssertEqual(r.value["interval_hours"] as? Int, 24)
        XCTAssertEqual(r.value["requested"] as? Bool, false)
        XCTAssertNotNil(r.value["last_success_at"] as? String)

        r = try await tool(t, "backup_run")
        XCTAssertFalse(r.error, "\(r.value)")
        XCTAssertEqual(r.value["requested"] as? Bool, true)
        let open = try await requested()
        XCTAssertEqual(open, 1)
        let audited = try await scalar("SELECT count(*)::bigint AS v FROM audit_log WHERE action = 'backup.run.request' AND actor_user_id = '\(w.alice.userID)'", as: Int.self)
        XCTAssertEqual(audited, 1)
        let logged = try await scalar("SELECT count(*)::bigint AS v FROM mcp_audit WHERE ok AND tool IN ('backup_status', 'backup_run')", as: Int.self)
        XCTAssertEqual(logged, 2)
    }

    func testWithoutTheRightNothingWorks() async throws {
        let w = try await world()
        // Not the operator, although owner of the tenant: no token with these scopes.
        let bob = try await addUser("owner", handle: "bobby", tenant: w.tenantA, by: w.alice)
        let refused = try await createToken(bob, tenant: w.tenantA, scopes: ["backup.run"])
        XCTAssertEqual(refused.status, .unprocessableEntity, "\(refused.json)")

        // The operator's token without the run scope reads, but starts nothing.
        let read = try await token(w.alice, tenant: w.tenantA, scopes: ["backup.read"])
        let listed = try await names(read)
        XCTAssertEqual(listed, ["backup_status"])
        var r = try await tool(read, "backup_run")
        XCTAssertEqual(code(r), "insufficient_scope", "\(r.value)")

        // A token of another kind sees no backup tool.
        let dms = try await token(w.alice, tenant: w.tenantA, scopes: ["dms.read"])
        r = try await tool(dms, "backup_status")
        XCTAssertEqual(code(r), "insufficient_scope", "\(r.value)")

        // Operator rights are checked at every call: taken away, the existing token is refused.
        let both = try await token(w.alice, tenant: w.tenantA, scopes: bothScopes)
        try await db.raw("UPDATE users SET is_operator = false WHERE id = \(bind: UUID(uuidString: w.alice.userID)!)").run()
        let afterwards = try await names(both)
        XCTAssertEqual(afterwards, [])
        for name in ["backup_status", "backup_run"] {
            r = try await tool(both, name)
            XCTAssertEqual(code(r), "forbidden", "\(name) \(r.value)")
        }
        let anonymous = try await rpc(nil, "tools/call", ["name": "backup_run", "arguments": [String: Any]()])
        XCTAssertEqual(anonymous.status, .unauthorized)
        let open = try await requested()
        XCTAssertEqual(open, 0)
    }

    func testNoToolReadsOrChangesTargetOrCredentials() async throws {
        let w = try await world()
        let target: [String: Any] = ["target": "sftp", "exclude": [], "secret": "very-secret-value",
                                     "sftp": ["host": "nas.example.org", "port": 2022, "user": "labhubuser", "path": "secretfolder", "auth": "password"]]
        let saved = try await call(app1, .PUT, "api/v1/system/backup/settings", json: target, token: w.alice.token)
        XCTAssertEqual(saved.status, .ok, "\(saved.json)")
        try await db.raw("UPDATE backup_status SET last_success_at = now(), latest_name = '2026-01-01_000000'").run()
        func stored() async throws -> String {
            try await scalar("SELECT concat_ws('|', target, config, secret, excluded, revision) AS v FROM backup_settings", as: String.self)
        }
        let before = try await stored()
        let t = try await token(w.alice, tenant: w.tenantA, scopes: bothScopes + ["dms.read", "dms.suggest"])

        let all = try await tools(t)
        let backup = all.filter { ($0["name"] as? String ?? "").hasPrefix("backup") }
        XCTAssertEqual(backup.compactMap { $0["name"] as? String }.sorted(), ["backup_run", "backup_status"])
        for definition in backup {
            XCTAssertEqual(((definition["inputSchema"] as? [String: Any])?["properties"] as? [String: Any])?.count, 0, "takes no arguments")
        }
        for name in ["backup_status", "backup_run"] {
            let r = try await tool(t, name)
            XCTAssertFalse(r.error, "\(r.value)")
            XCTAssertNil(r.value["target"])
            for secret in ["sftp", "nas.example.org", "2022", "labhubuser", "secretfolder", "very-secret-value"] {
                XCTAssertFalse("\(r.value)".contains(secret), "\(name) shows \(secret)")
            }
            let injected = try await tool(t, name, ["target": "none"])
            XCTAssertEqual(code(injected), "invalid_arguments", "\(injected.value)")
        }
        // The token is no session: the settings routes of the PWA stay closed for it.
        for (method, path) in [(HTTPMethod.GET, "api/v1/system/backup/settings"), (.PUT, "api/v1/system/backup/settings"), (.POST, "api/v1/system/backup/run")] {
            let r = try await call(app1, method, path, json: method == .GET ? nil : ["target": "none", "exclude": []], token: t)
            XCTAssertEqual(r.status, .unauthorized, "\(method) \(path)")
        }
        let after = try await stored()
        XCTAssertEqual(after, before)
    }
}
