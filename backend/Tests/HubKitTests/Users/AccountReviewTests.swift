import SQLKit
import XCTVapor
@testable import HubCore
@testable import HubKit
@testable import HubModuleDMS
@testable import HubModuleInvoice

/// Card 093FA4B6: what the independent security review found. The races are made certain by a transaction that holds the lock.
final class AccountReviewTests: UserManagementTestBase, @unchecked Sendable {
    override var testModules: [any HubModule] { [DMSModule(objectStore: ObjectStoreConfig(kind: .db), maxUploadBytes: 1_000_000)] }

    private func uuid(_ s: TestSession) throws -> UUID { try XCTUnwrap(UUID(uuidString: s.userID)) }

    /// Runs `request` while another transaction holds the row `lock` names, does `meanwhile`, then lets go.
    private func whileLocked(_ lock: SQLQueryString, request: @escaping @Sendable () async throws -> Resp, meanwhile: @escaping @Sendable (any SQLDatabase) async throws -> Void) async throws -> Resp {
        let running = try await inTransaction(app2.db) { s in
            try await s.raw(lock).run()
            let running = Task { try await request() }
            try await Task.sleep(for: .milliseconds(700))
            try await meanwhile(s)
            return running
        }
        return try await running.value
    }

    func testABlockedOperatorIsNotUnblockedOverMCP() async throws {
        let lino = try await bootstrap(app1, VirtualAuthenticator(), handle: "lino")
        let jonas = try await person("jonas", by: lino)
        let tenant = try await scalar("SELECT tenant_id::text AS v FROM memberships WHERE user_id = '\(lino.userID)'", as: String.self)
        let reply = try await apiToken(lino, tenant: tenant, scopes: ["user.manage"])
        let token = try XCTUnwrap(reply.json["token"] as? String)
        try await aEq(try await patch(jonas.userID, ["is_operator": true], by: lino).status, .ok)
        try await aEq(try await patch(jonas.userID, ["disabled": true], by: lino).status, .ok)
        try await aEq(code(try await tool(token, "user_unblock", ["user_id": jonas.userID])), "forbidden")
        try await aEq(try await entry(jonas.userID, by: lino)["state"] as? String, "disabled")
        try await aEq(try await patch(jonas.userID, ["disabled": false], by: lino).status, .ok, "a person may do it in the app")
    }

    func testWebhookOfABlockedPersonIsSilent() async throws {
        let lino = try await bootstrap(app1, VirtualAuthenticator(), handle: "lino")
        let paula = try await person("paula", by: lino)
        try await db.raw("""
            INSERT INTO webhook_endpoints (id, tenant_id, url, secret_enc, event_types, created_by)
            SELECT gen_random_uuid(), tenant_id, 'https://example.org/h', 'x', ARRAY['invoice.document.finalized'], \(bind: try uuid(paula)) FROM memberships WHERE user_id = \(bind: try uuid(lino))
            """).run()
        try await db.raw("INSERT INTO memberships (tenant_id, user_id, role) SELECT tenant_id, \(bind: try uuid(paula)), 'member' FROM memberships WHERE user_id = \(bind: try uuid(lino))").run()
        let active = "SELECT \(WebhookDelivery.creatorIsMember) AS v FROM webhook_endpoints w"
        try await aEq(try await scalar(active, as: Bool.self), true)
        try await aEq(try await patch(paula.userID, ["disabled": true], by: lino).status, .ok)
        try await aEq(try await scalar(active, as: Bool.self), false)
    }

    func testNoTokenOrDeviceCodeSurvivesASignOutThatRunsAtTheSameTime() async throws {
        let lino = try await bootstrap(app1, VirtualAuthenticator(), handle: "lino")
        let tenant = try await scalar("SELECT tenant_id::text AS v FROM memberships WHERE user_id = '\(lino.userID)'", as: String.self)
        let id = try uuid(lino), app = app1!
        _ = try await call(app1, .PUT, "api/v1/tenants/\(tenant)/modules/dms", json: ["enabled": true], token: lino.token)
        let requests: [@Sendable () async throws -> Resp] = [
            { try await self.call(app, .POST, "api/v1/auth/api-tokens", json: ["name": "KI", "scopes": ["backup.read"], "tenant_id": tenant], token: lino.token) },
            { try await self.call(app, .POST, "api/v1/auth/device-codes", json: [
                "module": "dms", "tenant_id": tenant, "code_challenge": "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM", "code_challenge_method": "S256",
                "redirect_uri": "org.example.docs:/callback", "device_name": "Test"], token: lino.token) }]
        for request in requests {
            let r = try await whileLocked("SELECT 1 FROM users WHERE id = \(bind: id) FOR UPDATE", request: request) { s in
                try await s.raw("UPDATE sessions SET revoked_at = now() WHERE user_id = \(bind: id)").run()
            }
            XCTAssertEqual(r.status, .unauthorized, "\(r.json)")
            try await db.raw("UPDATE sessions SET revoked_at = NULL WHERE user_id = \(bind: id)").run()
        }
        try await aEq(try await scalar("SELECT count(*)::bigint AS v FROM api_tokens", as: Int64.self), 0)
        try await aEq(try await scalar("SELECT count(*)::bigint AS v FROM device_auth_codes", as: Int64.self), 0)
    }

    func testAWithdrawnInvitationIsNotRedeemedByAWaitingRequest() async throws {
        let lino = try await bootstrap(app1, VirtualAuthenticator(), handle: "lino")
        let paula = try await person("paula", by: lino)
        let tenant = try await scalar("SELECT tenant_id::text AS v FROM memberships WHERE user_id = '\(lino.userID)'", as: String.self)
        try await aEq(try await inviteHandle("paula", to: tenant, by: lino).status, .created)
        let mine = try await myInvitations(paula)
        let id = try XCTUnwrap(mine.first?["id"] as? String), first = app1!, second = app2!, tenantID = try XCTUnwrap(UUID(uuidString: tenant))
        let r = try await whileLocked("SELECT 1 FROM tenants WHERE id = \(bind: tenantID) FOR UPDATE",
                                      request: { try await self.call(first, .POST, "api/v1/me/invitations/\(id)/accept", token: paula.token) }) { _ in
            let withdrawn = try await self.call(second, .DELETE, "api/v1/tenants/\(tenant)/invitations/\(id)", token: lino.token)
            XCTAssertEqual(withdrawn.status, .noContent)
        }
        assertCode(r, .gone, "invitation_invalid")
        try await aEq(try await companies(paula), [])
    }

    func testTheNoticeOfALoginLinkIsNotPushedOutByOtherChanges() async throws {
        let lino = try await bootstrap(app1, VirtualAuthenticator(), handle: "lino")
        let key = VirtualAuthenticator()
        let paula = try await person("paula", by: lino, auth: key)
        try await aEq(try await call(app1, .POST, "\(Self.users)/\(paula.userID)/link", token: lino.token).status, .created)
        for i in 0..<25 { try await aEq(try await patch(paula.userID, ["display_name": "Name \(i)", "may_create_company": true], by: lino).status, .ok) }
        let again = session(try await login(app1, key, userID: paula.userID, handle: "paula", count: 1), handle: "paula")
        let actions = items(try await call(app1, .GET, "api/v1/me/account-events", token: again.token)).compactMap { $0["action"] as? String }
        XCTAssertTrue(actions.contains("user.login_link_created"), "\(actions)")
        XCTAssertFalse(actions.contains("user.company_allowed"), "nothing changed there")
        XCTAssertLessThanOrEqual(actions.count, 20)
    }

    func testHandlesTriedThroughOwnLinksAreLimitedPerInvitingPerson() async throws {
        let lino = try await bootstrap(app1, VirtualAuthenticator(), handle: "lino")
        let tenant = try await scalar("SELECT tenant_id::text AS v FROM memberships WHERE user_id = '\(lino.userID)'", as: String.self)
        var last: Resp?
        for link in 0..<4 {
            let invitation = try await call(app1, .POST, "api/v1/tenants/\(tenant)/invitations", json: [:], token: lino.token)
            let token = try XCTUnwrap(invitation.json["token"] as? String)
            for i in 0..<(AuthService.handleAttempts / 4 + 1) {
                last = try await call(app1, .POST, "api/v1/auth/register/options", json: ["invite_token": token, "handle": "probe\(link)x\(i)", "display_name": "P"])
            }
        }
        assertCode(try XCTUnwrap(last), .tooManyRequests, "too_many_requests")
    }

    func testBlockingIsRefusedWhenThePersonJoinsACompanyMeanwhile() async throws {
        let lino = try await bootstrap(app1, VirtualAuthenticator(), handle: "lino")
        let paula = try await person("paula", by: lino)
        let (paulaID, linoID) = (try uuid(paula), try uuid(lino))
        let reply = try await whileLocked("SELECT id FROM users WHERE id = \(bind: paulaID) FOR UPDATE", request: {
            try await self.patch(paula.userID, ["disabled": true], by: lino)
        }, meanwhile: { s in
            try await s.raw("INSERT INTO memberships (tenant_id, user_id, role) SELECT tenant_id, \(bind: paulaID), 'owner' FROM memberships WHERE user_id = \(bind: linoID)").run()
        })
        assertCode(reply, .conflict, "conflict")
        try await aEq(try await entry(paula.userID, by: lino)["state"] as? String, "active")
        try await aEq(try await patch(paula.userID, ["disabled": true], by: lino).status, .ok, "trying again is enough")
    }
}
