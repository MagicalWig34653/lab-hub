import SQLKit
import XCTVapor
@testable import HubCore
@testable import HubKit
@testable import HubModuleDMS
@testable import HubModuleInvoice

/// Card 093FA4B6: invitations for existing accounts, and the same functions over MCP. Synthetic data only.
final class CompanyInvitationTests: UserManagementTestBase, @unchecked Sendable {
    /// Lino (operator, company A), Paula (owner of B), Jonas (no company).
    private func people() async throws -> (lino: TestSession, a: String, paula: TestSession, b: String, jonas: TestSession) {
        let lino = try await bootstrap(app1, VirtualAuthenticator(), handle: "lino")
        let a = try await scalar("SELECT tenant_id::text AS v FROM memberships WHERE user_id = '\(lino.userID)'", as: String.self)
        let paula = try await person("paula", by: lino)
        let b = try await ownCompany("Muster Werkstatt", by: paula)
        return (lino, a, paula, b, try await person("jonas", by: lino))
    }

    /// The answer is the same whether or not the account exists, and stays the same after the person declined.
    func testInvitingByHandleDoesNotTellWhetherTheAccountExists() async throws {
        let p = try await people()
        let known = try await inviteHandle("jonas", to: p.b, by: p.paula), unknown = try await inviteHandle("nobody", to: p.b, by: p.paula)
        XCTAssertEqual(known.status, .created, "\(known.json)"); XCTAssertEqual(unknown.status, .created)
        XCTAssertEqual(Set(known.json.keys), Set(unknown.json.keys))
        XCTAssertEqual(known.json["handle"] as? String, "jonas")
        func open() async throws -> [[String: Any]] { items(try await call(app2, .GET, "api/v1/tenants/\(p.b)/invitations", token: p.paula.token)) }
        let list = try await open()
        XCTAssertEqual(Set(list.compactMap { $0["handle"] as? String }), ["jonas", "nobody"])
        XCTAssertEqual(Set(list.map { Set($0.keys) }).count, 1, "no field gives it away")
        let mine = try await myInvitations(p.jonas)
        let id = try XCTUnwrap(mine.first?["id"] as? String)
        assertCode(try await call(app1, .POST, "api/v1/me/invitations/\(id)/accept", token: p.lino.token), .gone, "invitation_invalid", "for Jonas only")
        assertCode(try await call(app1, .POST, "api/v1/me/invitations/\(id)/decline", token: p.lino.token), .notFound, "not_found")
        try await aEq(try await call(app1, .POST, "api/v1/me/invitations/\(id)/decline", token: p.jonas.token).status, .noContent)
        try await aEq(try await myInvitations(p.jonas).count, 0)
        assertCode(try await call(app1, .POST, "api/v1/me/invitations/\(id)/accept", token: p.jonas.token), .gone, "invitation_invalid", "declined")
        try await aEq(try await open().count, 2, "the company does not learn of it")
        // Whoever takes the unknown handle later inherits nothing.
        let nobody = try await person("nobody", by: p.lino)
        try await aEq(try await myInvitations(nobody).count, 0)
        for bad in ["", "NO SPACES", "ab", "ä-umlaut"] { assertCode(try await inviteHandle(bad, to: p.b, by: p.paula), .unprocessableEntity, "validation_failed", bad) }
        assertCode(try await inviteHandle("paula", to: p.b, by: p.paula), .conflict, "already_member")
    }

    func testInvitationIsReplacedWithdrawnAndEndsWithTheInviter() async throws {
        let p = try await people()
        let first = try await inviteHandle("jonas", to: p.b, by: p.paula)
        try await aEq(try await inviteHandle("JONAS ", to: p.b, role: "accountant", by: p.paula).status, .created)
        let open = try await myInvitations(p.jonas)
        XCTAssertEqual(open.compactMap { $0["role"] as? String }, ["accountant"], "the newer one replaces the older")
        assertCode(try await register(app1, VirtualAuthenticator(), invite: first.json["token"] as! String, handle: "someone"), .gone, "invitation_invalid", "also its link")
        let id = try XCTUnwrap(open.first?["id"] as? String)
        assertCode(try await call(app1, .DELETE, "api/v1/tenants/\(p.a)/invitations/\(id)", token: p.lino.token), .notFound, "not_found", "another company")
        try await aEq(try await call(app1, .DELETE, "api/v1/tenants/\(p.b)/invitations/\(id)", token: p.paula.token).status, .noContent)
        try await aEq(try await myInvitations(p.jonas).count, 0)
        assertCode(try await call(app1, .POST, "api/v1/me/invitations/\(id)/accept", token: p.jonas.token), .gone, "invitation_invalid")

        // The inviter loses the right: the invitation is gone too.
        let ownerLink = try await invite(app1, by: p.paula, tenant: p.b, role: "owner")
        let mira = session(try await register(app1, VirtualAuthenticator(), invite: ownerLink, handle: "mira"), handle: "mira")
        try await aEq(try await inviteHandle("jonas", to: p.b, by: mira).status, .created)
        try await aEq(try await myInvitations(p.jonas).count, 1)
        try await aEq(try await call(app1, .PATCH, "api/v1/tenants/\(p.b)/members/\(mira.userID)", json: ["role": "member"], token: p.paula.token).status, .ok)
        try await aEq(try await myInvitations(p.jonas).count, 0)
        // A plain member neither reads nor withdraws nor creates invitations.
        assertCode(try await call(app1, .GET, "api/v1/tenants/\(p.b)/invitations", token: mira.token), .forbidden, "forbidden")
        assertCode(try await inviteHandle("jonas", to: p.b, by: mira), .forbidden, "forbidden")
    }

    /// The link of a company works for an account that is signed in; only one of two simultaneous openers gets in.
    func testLinkJoinsWithTheExistingAccount() async throws {
        let p = try await people()
        let link = try await invite(app1, by: p.paula, tenant: p.b)
        let looked = try await call(app1, .POST, "api/v1/auth/invitations/lookup", json: ["invite_token": link])
        XCTAssertEqual(looked.json["kind"] as? String, "company"); XCTAssertEqual(looked.json["company"] as? String, "Muster Werkstatt")
        assertCode(try await call(app1, .POST, "api/v1/me/invitations/join", json: ["invite_token": link], token: p.paula.token), .conflict, "already_member")
        async let one = call(app1, .POST, "api/v1/me/invitations/join", json: ["invite_token": link], token: p.jonas.token)
        async let two = call(app2, .POST, "api/v1/me/invitations/join", json: ["invite_token": link], token: p.lino.token)
        let statuses = try await [one.status.code, two.status.code].sorted()
        XCTAssertEqual(statuses, [200, 410])
        try await aEq(try await scalar("SELECT count(*)::bigint AS v FROM memberships WHERE tenant_id = '\(p.b)'", as: Int64.self), 2)
        assertCode(try await call(app1, .POST, "api/v1/auth/invitations/lookup", json: ["invite_token": link]), .gone, "invitation_invalid")
        // The link of a person without a company is no way for somebody else's account.
        let personal = try await addPerson("Noch offen", by: p.lino)
        assertCode(try await call(app1, .POST, "api/v1/me/invitations/join", json: ["invite_token": personal.token], token: p.jonas.token), .gone, "invitation_invalid")
    }

    /// Joining by link ends an open invitation of the same account: after leaving, nothing old lets it back in.
    func testNoOldInvitationLetsAPersonBackIn() async throws {
        let p = try await people()
        try await aEq(try await inviteHandle("jonas", to: p.b, by: p.paula).status, .created)
        let mine = try await myInvitations(p.jonas)
        let id = try XCTUnwrap(mine.first?["id"] as? String)
        let link = try await invite(app1, by: p.paula, tenant: p.b)
        try await aEq(try await call(app1, .POST, "api/v1/me/invitations/join", json: ["invite_token": link], token: p.jonas.token).status, .ok)
        try await aEq(try await call(app1, .DELETE, "api/v1/tenants/\(p.b)/members/\(p.jonas.userID)", token: p.paula.token).status, .noContent)
        try await aEq(try await myInvitations(p.jonas).count, 0)
        assertCode(try await call(app1, .POST, "api/v1/me/invitations/\(id)/accept", token: p.jonas.token), .gone, "invitation_invalid")
    }

    func testNumberOfInvitationsIsLimitedPerPersonAcrossInstances() async throws {
        let p = try await people()
        app1.authSettings?.invitationLimit = 2; app2.authSettings?.invitationLimit = 2
        try await aEq(try await inviteHandle("nobody", to: p.b, by: p.paula).status, .created)
        try await aEq(try await call(app2, .POST, "api/v1/tenants/\(p.b)/invitations", json: ["handle": "jonas"], token: p.paula.token).status, .created)
        let third = try await inviteHandle("lino", to: p.b, by: p.paula)
        assertCode(third, .tooManyRequests, "too_many_requests")
        XCTAssertNotNil(third.headers.first(name: "Retry-After"))
        try await aEq(try await inviteHandle("jonas", to: p.a, by: p.lino).status, .created, "each person has an own limit")
    }

    func testMembersLeaveOnTheirOwnButTheLastOwnerStays() async throws {
        let p = try await people()
        assertCode(try await call(app1, .DELETE, "api/v1/tenants/\(p.b)/membership", token: p.paula.token), .conflict, "last_owner")
        assertCode(try await call(app1, .DELETE, "api/v1/tenants/\(p.b)/membership", token: p.jonas.token), .notFound, "not_found")
        let link = try await invite(app1, by: p.paula, tenant: p.b, role: "customer_viewer")
        try await aEq(try await call(app1, .POST, "api/v1/me/invitations/join", json: ["invite_token": link], token: p.jonas.token).status, .ok)
        try await aEq(try await call(app2, .DELETE, "api/v1/tenants/\(p.b)/membership", token: p.jonas.token).status, .noContent)
        try await aEq(try await companies(p.jonas), [])
    }

    // MARK: MCP

    func testOperatorManagesUsersOverMCPButNeitherDeletesNorGrantsOperatorRights() async throws {
        let p = try await people()
        let refused = try await apiToken(p.paula, tenant: p.b, scopes: ["user.manage"])
        XCTAssertEqual(refused.status, .unprocessableEntity, "only the operator may hand this out")
        let reply = try await apiToken(p.lino, tenant: p.a, scopes: ["user.read", "user.manage"])
        let token = try XCTUnwrap(reply.json["token"] as? String)
        let tools = ((try await call(app1, .POST, "mcp", json: ["jsonrpc": "2.0", "id": 1, "method": "tools/list"], token: token)).json["result"] as? [String: Any])?["tools"] as? [[String: Any]] ?? []
        XCTAssertEqual(Set(tools.compactMap { $0["name"] as? String }), ["user_list", "user_add", "user_update", "user_block", "user_unblock", "user_new_link", "user_sign_out"])

        let added = try await tool(token, "user_add", ["display_name": "Mira Probe", "may_create_company": false])
        XCTAssertFalse(added.error, "\(added.value)")
        let id = try XCTUnwrap(added.value["id"] as? String)
        XCTAssertNotNil(added.value["link"] as? String)
        let list = try await tool(token, "user_list")
        XCTAssertEqual((list.value["items"] as? [[String: Any]])?.count, 4)
        try await aEq(try await tool(token, "user_update", ["user_id": id, "display_name": "Mira Beispiel", "may_create_company": true]).value["display_name"] as? String, "Mira Beispiel")
        for forbidden in [["user_id": id, "is_operator": true], ["user_id": id, "disabled": true]] as [[String: Any]] {
            try await aEq(code(try await tool(token, "user_update", forbidden)), "invalid_arguments", "\(forbidden)")
        }
        try await aEq(code(try await tool(token, "user_block", ["user_id": p.paula.userID])), "user_last_owner")
        try await aEq(try await tool(token, "user_block", ["user_id": p.jonas.userID]).value["state"] as? String, "disabled")
        try await aEq(try await call(app2, .GET, "api/v1/auth/session", token: p.jonas.token).status, .unauthorized)
        try await aEq(try await tool(token, "user_unblock", ["user_id": p.jonas.userID]).value["state"] as? String, "active")
        let link = try await tool(token, "user_new_link", ["user_id": p.jonas.userID])
        let linkToken = try XCTUnwrap(link.value["token"] as? String)
        // A link signs in as its account: over MCP it must not lead to operator rights, neither now nor by a later grant.
        try await aEq(try await patch(p.jonas.userID, ["is_operator": true], by: p.lino).status, .ok)
        try await aEq(try await call(app2, .POST, "api/v1/auth/invitations/lookup", json: ["invite_token": linkToken]).status, .gone)
        try await aEq(code(try await tool(token, "user_new_link", ["user_id": p.jonas.userID])), "forbidden")
        try await aEq(try await tool(token, "user_sign_out", ["user_id": p.paula.userID]).error, false)
        try await db.raw("UPDATE users SET is_operator = false WHERE id = \(bind: UUID(uuidString: p.lino.userID)!)").run()
        try await aEq(code(try await tool(token, "user_list")), "forbidden", "asked at every call")
    }

    func testInvitingAndAcceptingOverMCP() async throws {
        let p = try await people()
        let ownerReply = try await apiToken(p.paula, tenant: p.b, scopes: ["tenant.member.read", "tenant.member.invite"])
        let owner = try XCTUnwrap(ownerReply.json["token"] as? String)
        try await aEq((try await tool(owner, "member_list").value["items"] as? [[String: Any]])?.compactMap { $0["handle"] as? String }, ["paula"])
        let invited = try await tool(owner, "member_invite", ["handle": "lino", "role": "accountant"])
        XCTAssertFalse(invited.error, "\(invited.value)"); XCTAssertNotNil(invited.value["link"] as? String)
        let open = try await tool(owner, "member_invitation_list")
        XCTAssertEqual((open.value["items"] as? [[String: Any]])?.compactMap { $0["handle"] as? String }, ["lino"])

        let guestReply = try await apiToken(p.lino, tenant: p.a, scopes: ["account.invitation.answer"])
        let guest = try XCTUnwrap(guestReply.json["token"] as? String)
        let mine = try await tool(guest, "my_invitations")
        let id = try XCTUnwrap((mine.value["items"] as? [[String: Any]])?.first?["id"] as? String)
        try await aEq(try await tool(guest, "my_invitation_decline", ["invitation_id": id]).error, false)
        try await aEq(code(try await tool(guest, "my_invitation_accept", ["invitation_id": id])), "invitation_invalid")
        let second = try await tool(owner, "member_invite", ["handle": "lino"])
        try await aEq(try await tool(owner, "member_invitation_withdraw", ["invitation_id": second.value["id"] as? String ?? ""]).error, false)
        _ = try await tool(owner, "member_invite", ["handle": "lino"])
        let third = try await myInvitations(p.lino)
        try await aEq(try await tool(guest, "my_invitation_accept", ["invitation_id": third.first?["id"] as? String ?? ""]).error, false)
        try await aEq(try await companies(p.lino).count, 2)

        // A token of a plain member cannot carry the owner's scopes.
        let member = try await apiToken(p.lino, tenant: p.b, scopes: ["tenant.member.invite"])
        XCTAssertEqual(member.status, .unprocessableEntity)
    }
}
