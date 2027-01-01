import SQLKit
import XCTVapor
@testable import HubCore
@testable import HubKit
@testable import HubModuleDMS
@testable import HubModuleInvoice

/// Card 093FA4B6: accounts independent of companies. Synthetic data only; both instances share one database.
class UserManagementTestBase: AuthTestCase, @unchecked Sendable {
    static let users = "api/v1/operator/users"

    func items(_ r: Resp) -> [[String: Any]] { r.json["items"] as? [[String: Any]] ?? [] }

    func userList(_ s: TestSession) async throws -> [[String: Any]] {
        let r = try await call(app2, .GET, Self.users, token: s.token)
        XCTAssertEqual(r.status, .ok, "\(r.json)")
        return items(r)
    }

    func entry(_ id: String, by s: TestSession) async throws -> [String: Any] {
        try await userList(s).first { ($0["id"] as? String)?.lowercased() == id.lowercased() } ?? [:]
    }

    func addPerson(_ name: String, by s: TestSession, mayCreate: Bool = true) async throws -> (id: String, token: String) {
        let r = try await call(app1, .POST, Self.users, json: ["display_name": name, "may_create_company": mayCreate], token: s.token)
        XCTAssertEqual(r.status, .created, "\(r.json)")
        return (try XCTUnwrap(r.json["id"] as? String), try XCTUnwrap(r.json["token"] as? String))
    }

    /// Adds a person without a company who then sets up the sign-in.
    func person(_ handle: String, by s: TestSession, mayCreate: Bool = true, auth: VirtualAuthenticator = VirtualAuthenticator()) async throws -> TestSession {
        let added = try await addPerson("Person \(handle)", by: s, mayCreate: mayCreate)
        let r = try await register(app2, auth, invite: added.token, handle: handle)
        XCTAssertEqual(r.status, .created, "\(r.json)")
        let session = session(r, handle: handle)
        XCTAssertEqual(session.userID.lowercased(), added.id.lowercased())
        return session
    }

    func ownCompany(_ name: String, by s: TestSession) async throws -> String {
        let r = try await call(app1, .POST, "api/v1/tenants", json: ["name": name], token: s.token)
        XCTAssertEqual(r.status, .created, "\(r.json)")
        return try XCTUnwrap(r.json["id"] as? String)
    }

    func inviteHandle(_ handle: String, to tenant: String, role: String = "member", by s: TestSession) async throws -> Resp {
        try await call(app1, .POST, "api/v1/tenants/\(tenant)/invitations", json: ["handle": handle, "role": role], token: s.token)
    }

    func myInvitations(_ s: TestSession) async throws -> [[String: Any]] { items(try await call(app2, .GET, "api/v1/me/invitations", token: s.token)) }

    func patch(_ id: String, _ body: [String: Any], by s: TestSession) async throws -> Resp {
        try await call(app1, .PATCH, "\(Self.users)/\(id)", json: body, token: s.token)
    }

    func companies(_ s: TestSession) async throws -> [String] {
        items(try await call(app2, .GET, "api/v1/tenants", token: s.token)).compactMap { ($0["id"] as? String)?.lowercased() }
    }

    func assertCode(_ r: Resp, _ status: HTTPStatus, _ code: String, _ note: String = "", file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(r.status, status, "\(note) \(r.json)", file: file, line: line)
        XCTAssertEqual(r.problemCode, code, note, file: file, line: line)
    }

    func aEq<T: Equatable>(_ actual: @autoclosure () async throws -> T, _ expected: @autoclosure () throws -> T, _ note: String = "",
                           file: StaticString = #filePath, line: UInt = #line) async throws {
        let value = try await actual()
        XCTAssertEqual(value, try expected(), note, file: file, line: line)
    }

    func apiToken(_ s: TestSession, tenant: String, scopes: [String]) async throws -> Resp {
        try await call(app1, .POST, "api/v1/auth/api-tokens", json: ["name": "KI", "scopes": scopes, "tenant_id": tenant], token: s.token)
    }

    func tool(_ token: String, _ name: String, _ arguments: [String: Any] = [:]) async throws -> (error: Bool, value: [String: Any]) {
        let r = try await call(app1, .POST, "mcp", json: ["jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": ["name": name, "arguments": arguments]], token: token)
        let result = r.json["result"] as? [String: Any] ?? [:]
        return (result["isError"] as? Bool ?? true, result["structuredContent"] as? [String: Any] ?? [:])
    }
    func code(_ r: (error: Bool, value: [String: Any])) -> String? { (r.value["error"] as? [String: Any])?["code"] as? String }
}

final class UserManagementTests: UserManagementTestBase, @unchecked Sendable {
    /// The walkthrough of the card: Paula gets an account without a company, founds her own, the operator sees nothing of it,
    /// joins with the existing account, leaves and joins again.
    func testWalkthroughPaula() async throws {
        let operatorKey = VirtualAuthenticator()
        let lino = try await bootstrap(app1, operatorKey, handle: "lino")
        let paula = try await person("paula", by: lino)
        try await aEq(try await companies(paula), [])
        let session = try await call(app1, .GET, "api/v1/auth/session", token: paula.token)
        XCTAssertEqual((session.json["user"] as? [String: Any])?["may_create_company"] as? Bool, true)

        let company = try await ownCompany("Muster Werkstatt", by: paula)
        try await aEq(try await companies(paula), [company.lowercased()])
        let owners = items(try await call(app1, .GET, "api/v1/tenants/\(company)/members", token: paula.token))
        XCTAssertEqual(owners.compactMap { $0["handle"] as? String }, ["paula"], "the operator is no member")
        XCTAssertEqual(owners.compactMap { $0["role"] as? String }, ["owner"])

        // The operator sees the number of companies and nothing else.
        try await aEq(try await companies(lino).contains(company.lowercased()), false)
        let seen = try await call(app1, .GET, Self.users, token: lino.token)
        let text = String(decoding: try JSONSerialization.data(withJSONObject: seen.json), as: UTF8.self).lowercased()
        XCTAssertFalse(text.contains("werkstatt")); XCTAssertFalse(text.contains(company.lowercased()))
        try await aEq(try await entry(paula.userID, by: lino)["company_count"] as? Int, 1)
        for path in ["", "/members", "/contacts", "/modules"] {
            assertCode(try await call(app1, .GET, "api/v1/tenants/\(company)" + path, token: lino.token), .notFound, "not_found", path)
        }
        assertCode(try await inviteHandle("lino", to: company, role: "owner", by: lino), .notFound, "not_found", "no way in by himself")

        for round in 1...2 {
            let invited = try await inviteHandle("lino", to: company, by: paula)
            XCTAssertEqual(invited.status, .created, "\(invited.json)")
            let open = try await myInvitations(lino)
            XCTAssertEqual(open.compactMap { $0["company"] as? String }, ["Muster Werkstatt"], "round \(round)")
            XCTAssertEqual(open.first?["role"] as? String, "member")
            XCTAssertEqual(open.first?["invited_by"] as? String, "Bob Synthetic")
            let invitationID = try XCTUnwrap(open.first?["id"] as? String)
            let joined = try await call(app1, .POST, "api/v1/me/invitations/\(invitationID)/accept", token: lino.token)
            XCTAssertEqual(joined.status, .ok, "\(joined.json)")
            XCTAssertEqual((joined.json["tenant_id"] as? String)?.lowercased(), company.lowercased())
            try await aEq(try await companies(lino).contains(company.lowercased()), true)
            try await aEq(try await myInvitations(lino).count, 0)
            // A member leaves without asking anybody; the account stays.
            let left = try await call(app1, .DELETE, "api/v1/tenants/\(company)/membership", token: lino.token)
            XCTAssertEqual(left.status, .noContent, "\(left.json)")
            try await aEq(try await companies(lino).contains(company.lowercased()), false)
            try await aEq(try await scalar("SELECT count(*)::bigint AS v FROM users WHERE handle = 'lino'", as: Int64.self), 1)
        }
    }

    // MARK: List and adding

    func testListShowsStateCompaniesAndLastSeenOnlyToOperators() async throws {
        let lino = try await bootstrap(app1, VirtualAuthenticator(), handle: "lino")
        let paula = try await addPerson("Paula Muster", by: lino)
        let jonas = try await person("jonas", by: lino)
        let list = try await userList(lino)
        XCTAssertEqual(list.count, 3)
        let pending = try await entry(paula.id, by: lino)
        XCTAssertEqual(pending["state"] as? String, "pending"); XCTAssertNil(pending["handle"] as? String); XCTAssertNil(pending["last_seen_at"] as? String)
        XCTAssertEqual(pending["display_name"] as? String, "Paula Muster"); XCTAssertNotNil(pending["link_expires_at"] as? String)
        let active = try await entry(jonas.userID, by: lino)
        XCTAssertEqual(active["state"] as? String, "active"); XCTAssertEqual(active["handle"] as? String, "jonas"); XCTAssertNotNil(active["last_seen_at"] as? String)
        XCTAssertNil(active["link_expires_at"] as? String, "a used link is not open")
        XCTAssertFalse("\(list)".contains(paula.token), "the link is shown once")
        assertCode(try await call(app1, .GET, Self.users, token: jonas.token), .forbidden, "forbidden")

        for bad in [["display_name": ""], ["display_name": "  "], ["display_name": "A\u{0007}"], [:], ["display_name": "X", "is_operator": true]] as [[String: Any]] {
            assertCode(try await call(app1, .POST, Self.users, json: bad, token: lino.token), .unprocessableEntity, "validation_failed", "\(bad)")
        }
    }

    func testAccountLinkWorksOnceAndEndsWithItsReplacementAndItsCreator() async throws {
        let lino = try await bootstrap(app1, VirtualAuthenticator(), handle: "lino")
        let paula = try await addPerson("Paula Muster", by: lino)
        let looked = try await call(app1, .POST, "api/v1/auth/invitations/lookup", json: ["invite_token": paula.token])
        XCTAssertEqual(looked.status, .ok, "\(looked.json)")
        XCTAssertEqual(looked.json["kind"] as? String, "account"); XCTAssertEqual(looked.json["display_name"] as? String, "Paula Muster")
        let renewed = try await call(app1, .POST, "\(Self.users)/\(paula.id)/link", token: lino.token)
        XCTAssertEqual(renewed.status, .created, "\(renewed.json)")
        let fresh = try XCTUnwrap(renewed.json["token"] as? String)
        XCTAssertEqual(renewed.json["link"] as? String, "http://localhost:18080/invite/\(fresh)")
        assertCode(try await register(app1, VirtualAuthenticator(), invite: paula.token, handle: "paula"), .gone, "invitation_invalid", "replaced")
        let taken = try await register(app1, VirtualAuthenticator(), invite: fresh, handle: "lino")
        assertCode(taken, .conflict, "handle_taken")
        let r = try await register(app2, VirtualAuthenticator(), invite: fresh, handle: "paula")
        XCTAssertEqual(r.status, .created, "\(r.json)")
        assertCode(try await register(app1, VirtualAuthenticator(), invite: fresh, handle: "paula2"), .gone, "invitation_invalid", "used")

        // An open link carries the rights of its creator.
        let second = try await person("second", by: lino)
        try await aEq(try await patch(second.userID, ["is_operator": true], by: lino).status, .ok)
        let late = try await addPerson("Late Person", by: second)
        try await aEq(try await patch(second.userID, ["is_operator": false], by: lino).status, .ok)
        assertCode(try await register(app1, VirtualAuthenticator(), invite: late.token, handle: "late"), .gone, "invitation_invalid", "creator is no operator any more")
    }

    // MARK: Own company

    func testOwnCompanyOnlyWithoutACompanyAndOnlyIfAllowed() async throws {
        let lino = try await bootstrap(app1, VirtualAuthenticator(), handle: "lino")
        let barred = try await person("barred", by: lino, mayCreate: false)
        assertCode(try await call(app1, .POST, "api/v1/tenants", json: ["name": "Nein"], token: barred.token), .forbidden, "forbidden")
        try await aEq(try await patch(barred.userID, ["may_create_company": true], by: lino).status, .ok)
        _ = try await ownCompany("Ja", by: barred)
        assertCode(try await call(app1, .POST, "api/v1/tenants", json: ["name": "Zweite"], token: barred.token), .forbidden, "forbidden", "belongs to a company")

        // Two instances at the same moment: one company.
        let paula = try await person("paula", by: lino)
        async let a = call(app1, .POST, "api/v1/tenants", json: ["name": "Eins"], token: paula.token)
        async let b = call(app2, .POST, "api/v1/tenants", json: ["name": "Zwei"], token: paula.token)
        let statuses = try await [a.status, b.status].map(\.code).sorted()
        XCTAssertEqual(statuses, [201, 403])
    }

    // MARK: Blocking, signing out, deleting

    func testBlockingEndsEveryAccessAtOnceAndUnblockingRevivesNothing() async throws {
        let lino = try await bootstrap(app1, VirtualAuthenticator(), handle: "lino")
        let key = VirtualAuthenticator()
        let paula = try await person("paula", by: lino, auth: key)
        let company = try await ownCompany("Muster Werkstatt", by: paula)
        // A second owner, so that Paula may be blocked at all.
        let token = try await invite(app1, by: paula, tenant: company, role: "owner")
        let coOwner = session(try await register(app1, VirtualAuthenticator(), invite: token, handle: "mira"), handle: "mira")
        let created = try await apiToken(paula, tenant: company, scopes: ["tenant.member.read"])
        let personal = try XCTUnwrap(created.json["token"] as? String)
        try await db.raw("""
            WITH c AS (INSERT INTO oauth_clients (name, redirect_uris) VALUES ('KI', ARRAY['https://ki.example.org/cb']) RETURNING id),
            g AS (INSERT INTO oauth_grants (user_id, client_id, tenant_id, scopes) SELECT \(bind: UUID(uuidString: paula.userID)!), id, \(bind: UUID(uuidString: company)!), ARRAY['tenant.member.read'] FROM c RETURNING id)
            INSERT INTO oauth_tokens (token_hash, kind, grant_id, scopes, expires_at)
            SELECT \(bind: AuthSecrets.hash("lho_" + String(repeating: "a", count: 43))), 'access', id, ARRAY['tenant.member.read'], now() + interval '1 hour' FROM g
            """).run()
        try await db.raw("""
            WITH c AS (INSERT INTO device_auth_codes (code_hash, user_id, tenant_id, module, device_name, code_challenge, redirect_uri, expires_at, used_at)
              VALUES (repeat('a', 64), \(bind: UUID(uuidString: paula.userID)!), \(bind: UUID(uuidString: company)!), 'dms', 'iPhone', repeat('b', 43), 'app.test:/cb', now(), now()) RETURNING id)
            INSERT INTO device_tokens (user_id, tenant_id, module, device_name, token_hash, code_id, expires_at)
            SELECT \(bind: UUID(uuidString: paula.userID)!), \(bind: UUID(uuidString: company)!), 'dms', 'iPhone', \(bind: AuthSecrets.hash("lhd_" + String(repeating: "c", count: 43))), id, now() + interval '1 day' FROM c
            """).run()
        func access() async throws -> [HTTPStatus] {
            [try await call(app2, .GET, "api/v1/auth/session", token: paula.token).status,
             try await call(app2, .POST, "mcp", json: ["jsonrpc": "2.0", "id": 1, "method": "ping"], token: personal).status,
             try await call(app2, .POST, "mcp", json: ["jsonrpc": "2.0", "id": 1, "method": "ping"], token: "lho_" + String(repeating: "a", count: 43)).status,
             try await call(app2, .GET, "api/v1/auth/device-tokens/current", token: "lhd_" + String(repeating: "c", count: 43)).status]
        }
        try await aEq(try await access(), [.ok, .ok, .ok, .ok])
        let blocked = try await patch(paula.userID, ["disabled": true], by: lino)
        XCTAssertEqual(blocked.status, .ok, "\(blocked.json)"); XCTAssertEqual(blocked.json["state"] as? String, "disabled")
        try await aEq(try await access(), Array(repeating: .unauthorized, count: 4))
        assertCode(try await login(app1, key, userID: paula.userID, handle: "paula", count: 1), .unauthorized, "login_failed")
        assertCode(try await call(app1, .POST, "\(Self.users)/\(paula.userID)/link", token: lino.token), .conflict, "account_disabled", "a link must not undo the block")

        // The remaining owner is now the last one that can act.
        let demote = try await call(app1, .PATCH, "api/v1/tenants/\(company)/members/\(coOwner.userID)", json: ["role": "member"], token: coOwner.token)
        assertCode(demote, .conflict, "last_owner", "a blocked owner does not count")

        try await aEq(try await patch(paula.userID, ["disabled": false], by: lino).status, .ok)
        try await aEq(try await access(), Array(repeating: .unauthorized, count: 4))
        let back = try await login(app1, key, userID: paula.userID, handle: "paula", count: 2)
        XCTAssertEqual(back.status, .ok, "\(back.json)")
    }

    func testNewLoginLinkEndsSessionsAddsAPasskeyAndIsVisibleToThePerson() async throws {
        let lino = try await bootstrap(app1, VirtualAuthenticator(), handle: "lino")
        let old = VirtualAuthenticator()
        let paula = try await person("paula", by: lino, auth: old)
        let company = try await ownCompany("Muster Werkstatt", by: paula)
        let link = try await call(app1, .POST, "\(Self.users)/\(paula.userID)/link", token: lino.token)
        XCTAssertEqual(link.status, .created, "\(link.json)")
        try await aEq(try await call(app2, .GET, "api/v1/auth/session", token: paula.token).status, .unauthorized)
        let secret = try XCTUnwrap(link.json["token"] as? String)
        try await aEq(try await call(app1, .POST, "api/v1/auth/invitations/lookup", json: ["invite_token": secret]).json["kind"] as? String, "login")

        // No new handle, no new name, the same account with its company.
        let key = VirtualAuthenticator()
        let o = try await call(app1, .POST, "api/v1/auth/register/options", json: ["invite_token": secret])
        XCTAssertEqual(o.status, .ok, "\(o.json)")
        let v = try await call(app2, .POST, "api/v1/auth/register/verify", json: ["challenge_id": o.json["challenge_id"]!, "credential": try key.registration(o.json["public_key"] as! [String: Any])],
                               headers: ["X-Auth-Transport": "bearer"])
        XCTAssertEqual(v.status, .created, "\(v.json)")
        let again = session(v, handle: "paula")
        XCTAssertEqual(again.userID, paula.userID)
        XCTAssertEqual((v.json["user"] as? [String: Any])?["handle"] as? String, "paula")
        try await aEq(try await companies(again), [company.lowercased()])

        let events = items(try await call(app1, .GET, "api/v1/me/account-events", token: again.token)).compactMap { $0["action"] as? String }
        XCTAssertEqual(Array(events.prefix(2)), ["user.login_link_used", "user.login_link_created"])
        let foreign = items(try await call(app1, .GET, "api/v1/me/account-events", token: lino.token)).compactMap { $0["action"] as? String }
        XCTAssertFalse(foreign.contains("user.login_link_created"), "only events of the own account")
        try await aEq(try await scalar("SELECT count(*)::bigint AS v FROM audit_log WHERE action = 'user.login_link_created' AND subject_id = '\(paula.userID)' AND actor_user_id = '\(lino.userID)'", as: Int64.self), 1)
    }

    func testSignOutEverywhereAndRename() async throws {
        let lino = try await bootstrap(app1, VirtualAuthenticator(), handle: "lino")
        let key = VirtualAuthenticator()
        let paula = try await person("paula", by: lino, auth: key)
        try await aEq(try await call(app1, .POST, "\(Self.users)/\(paula.userID)/sign-out", token: lino.token).status, .noContent)
        try await aEq(try await call(app2, .GET, "api/v1/auth/session", token: paula.token).status, .unauthorized)
        try await aEq(try await login(app1, key, userID: paula.userID, handle: "paula", count: 1).status, .ok)
        let renamed = try await patch(paula.userID, ["display_name": "  Paula Beispiel "], by: lino)
        XCTAssertEqual(renamed.json["display_name"] as? String, "Paula Beispiel", "\(renamed.json)")
        try await aEq(try await patch(lino.userID, ["display_name": "Lino Beispiel"], by: lino).status, .ok)
        for bad in [[:], ["handle": "x"], ["display_name": ""], ["disabled": "yes"]] as [[String: Any]] {
            assertCode(try await patch(paula.userID, bad, by: lino), .unprocessableEntity, "validation_failed", "\(bad)")
        }
        assertCode(try await patch(UUID().uuidString, ["display_name": "X"], by: lino), .notFound, "not_found")
    }

    func testDeletingKeepsTheTraceAndEndsTheAccount() async throws {
        let lino = try await bootstrap(app1, VirtualAuthenticator(), handle: "lino")
        let key = VirtualAuthenticator()
        let paula = try await person("paula", by: lino, auth: key)
        let company = try await ownCompany("Muster Werkstatt", by: paula)
        let refused = try await call(app1, .DELETE, "\(Self.users)/\(paula.userID)", token: lino.token)
        assertCode(refused, .conflict, "user_last_owner")
        XCTAssertNil(refused.json["detail"], "the operator is no member: no name of the company")
        let token = try await invite(app1, by: paula, tenant: company, role: "owner")
        _ = try await register(app1, VirtualAuthenticator(), invite: token, handle: "mira")
        let before = try await scalar("SELECT count(*)::bigint AS v FROM audit_log WHERE actor_user_id = '\(paula.userID)'", as: Int64.self)
        try await aEq(try await call(app1, .DELETE, "\(Self.users)/\(paula.userID)", token: lino.token).status, .noContent)
        try await aEq(try await entry(paula.userID, by: lino).isEmpty, true)
        assertCode(try await login(app2, key, userID: paula.userID, handle: "paula", count: 1), .unauthorized, "login_failed")
        try await aEq(try await scalar("SELECT count(*)::bigint AS v FROM memberships WHERE user_id = '\(paula.userID)'", as: Int64.self), 0)
        try await aEq(try await scalar("SELECT count(*)::bigint AS v FROM passkey_credentials WHERE user_id = '\(paula.userID)'", as: Int64.self), 0)
        // Name and handle stay readable for the retention period; the log is untouched.
        try await aEq(try await scalar("SELECT handle AS v FROM users WHERE id = '\(paula.userID)' AND deleted_at IS NOT NULL", as: String.self), "paula")
        try await aEq(try await scalar("SELECT count(*)::bigint AS v FROM audit_log WHERE actor_user_id = '\(paula.userID)'", as: Int64.self), before)
        assertCode(try await call(app1, .DELETE, "\(Self.users)/\(paula.userID)", token: lino.token), .notFound, "not_found")
        assertCode(try await patch(paula.userID, ["disabled": false], by: lino), .notFound, "not_found", "no way back")
    }

    // MARK: Last operator, last owner

    func testLastOperatorAndLastOwnerStay() async throws {
        let lino = try await bootstrap(app1, VirtualAuthenticator(), handle: "lino")
        for body in [["disabled": true], ["is_operator": false]] as [[String: Any]] {
            assertCode(try await patch(lino.userID, body, by: lino), .conflict, "last_operator", "\(body)")
        }
        assertCode(try await call(app1, .DELETE, "\(Self.users)/\(lino.userID)", token: lino.token), .conflict, "last_operator")
        let pending = try await addPerson("Noch offen", by: lino)
        assertCode(try await patch(pending.id, ["is_operator": true], by: lino), .conflict, "account_pending")

        let paula = try await person("paula", by: lino)
        try await aEq(try await patch(paula.userID, ["is_operator": true], by: lino).status, .ok)
        // With a second operator nobody can lock themselves out by mistake either.
        for body in [["disabled": true], ["is_operator": false]] as [[String: Any]] {
            assertCode(try await patch(lino.userID, body, by: lino), .conflict, "own_account", "\(body)")
        }
        for suffix in ["link", "sign-out"] { assertCode(try await call(app1, .POST, "\(Self.users)/\(lino.userID)/\(suffix)", token: lino.token), .conflict, "own_account", suffix) }

        // Lino is the only owner of the first company. Paula does not belong to it: no name. As a member she reads it.
        let foreign = try await patch(lino.userID, ["disabled": true], by: paula)
        assertCode(foreign, .conflict, "user_last_owner"); XCTAssertNil(foreign.json["detail"])
        let company = try await scalar("SELECT tenant_id::text AS v FROM memberships WHERE user_id = '\(lino.userID)'", as: String.self)
        try await aEq(try await inviteHandle("paula", to: company, by: lino).status, .created)
        let mine = try await myInvitations(paula)
        let id = try XCTUnwrap(mine.first?["id"] as? String)
        try await aEq(try await call(app1, .POST, "api/v1/me/invitations/\(id)/accept", token: paula.token).status, .ok)
        try await aEq(try await patch(lino.userID, ["disabled": true], by: paula).json["detail"] as? String, "Meine Firma")
        // A blocked co-owner cannot sign in and does not count.
        let jonas = try await person("jonas", by: lino)
        try await db.raw("INSERT INTO memberships (tenant_id, user_id, role) VALUES (\(bind: UUID(uuidString: company)!), \(bind: UUID(uuidString: jonas.userID)!), 'owner')").run()
        try await aEq(try await patch(jonas.userID, ["disabled": true], by: lino).status, .ok)
        assertCode(try await patch(lino.userID, ["disabled": true], by: paula), .conflict, "user_last_owner")
        assertCode(try await call(app1, .DELETE, "api/v1/tenants/\(company)/membership", token: lino.token), .conflict, "last_owner")

        // Both take the role from each other at the same moment: one operator is left.
        async let a = call(app1, .PATCH, "\(Self.users)/\(paula.userID)", json: ["is_operator": false], token: lino.token)
        async let b = call(app2, .PATCH, "\(Self.users)/\(lino.userID)", json: ["is_operator": false], token: paula.token)
        let statuses = try await [a.status.code, b.status.code].sorted()
        XCTAssertEqual(statuses, [200, 403])
        try await aEq(try await scalar("SELECT count(*)::bigint AS v FROM users WHERE is_operator", as: Int64.self), 1)
    }

    // MARK: Migration

    func testMigrationRevertsAndRunsAgain() async throws {
        let lino = try await bootstrap(app1, VirtualAuthenticator(), handle: "lino")
        _ = try await addPerson("Noch offen", by: lino)
        XCTAssertEqual(CreateUserManagement().name, "032_user_management")
        try await CreateUserManagement().revert(on: app1.db(.psql))
        try await aEq(try await scalar("SELECT count(*)::bigint AS v FROM users", as: Int64.self), 1, "an account without handle cannot exist before")
        try await CreateUserManagement().prepare(on: app1.db(.psql))
        try await aEq(try await userList(lino).count, 1)
    }

    func testListSaysWhetherThePersonIsStillSignedIn() async throws {
        let lino = try await bootstrap(app1, VirtualAuthenticator(), handle: "lino")
        let signedOut = try await person("jonas", by: lino), linked = try await person("mira", by: lino)
        try await aEq(try await entry(signedOut.userID, by: lino)["signed_in"] as? Bool, true)
        try await aEq(try await call(app1, .POST, "\(Self.users)/\(signedOut.userID)/sign-out", token: lino.token).status, .noContent)
        try await aEq(try await call(app1, .POST, "\(Self.users)/\(linked.userID)/link", token: lino.token).status, .created)
        for person in [signedOut, linked] {
            let after = try await entry(person.userID, by: lino)
            XCTAssertEqual(after["signed_in"] as? Bool, false, person.handle)
            XCTAssertNotNil(after["last_seen_at"] as? String, "the last activity stays known")
        }
        try await aEq(try await entry(lino.userID, by: lino)["signed_in"] as? Bool, true)
    }

    func testAddingAgainUnderTheSameIDCreatesNobodyTwice() async throws {
        let lino = try await bootstrap(app1, VirtualAuthenticator(), handle: "lino")
        let id = UUID().uuidString
        let add: @Sendable (Application, String, String) async throws -> Resp = { app, id, name in
            try await self.call(app, .POST, Self.users, json: ["id": id, "display_name": name], token: lino.token)
        }
        async let one = add(app1, id, "Paula Muster")
        async let two = add(app2, id, "Paula Muster")
        for r in try await [one, two] { XCTAssertEqual(r.status, .created, "\(r.json)") }
        let last = try await add(app1, id, "Paula Muster")
        try await aEq(try await userList(lino).filter { $0["display_name"] as? String == "Paula Muster" }.count, 1)
        XCTAssertEqual((last.json["id"] as? String)?.lowercased(), id.lowercased())
        try await aEq(try await scalar("SELECT count(*)::int AS v FROM invitations WHERE user_id = '\(id)' AND used_at IS NULL AND expires_at > now()", as: Int.self), 1, "only the newest link is open")
        assertCode(try await add(app1, id, "Jonas Muster"), .conflict, "conflict", "somebody else is no second try")
        assertCode(try await add(app1, "x", "Paula Muster"), .unprocessableEntity, "validation_failed")

        let tenant = try await scalar("SELECT tenant_id::text AS v FROM memberships WHERE user_id = '\(lino.userID)'", as: String.self)
        let reply = try await apiToken(lino, tenant: tenant, scopes: ["user.manage"])
        let agent = try XCTUnwrap(reply.json["token"] as? String), other = UUID().uuidString
        for _ in 0..<2 { try await aEq((try await tool(agent, "user_add", ["id": other, "display_name": "Mira Probe"]).value["id"] as? String)?.lowercased(), other.lowercased()) }
        try await aEq(try await userList(lino).filter { $0["display_name"] as? String == "Mira Probe" }.count, 1)

        let token = try XCTUnwrap(last.json["token"] as? String)
        try await aEq(try await register(app2, VirtualAuthenticator(), invite: token, handle: "paula").status, .created)
        assertCode(try await add(app1, id, "Paula Muster"), .conflict, "conflict", "no sign-in link for an account in use")
        assertCode(try await add(app1, lino.userID, "Person lino"), .conflict, "conflict")
    }
}
