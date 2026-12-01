import XCTVapor
import Fluent
import SQLKit
import Crypto
@testable import HubCore
@testable import HubKit
@testable import HubModuleDMS
@testable import HubModuleInvoice

// WP-AB1 Geräteanmeldung für Modul-Apps (ROADMAP Phase 10, docs/APP-DMS.md Abschnitt 6). Die App öffnet die PWA im System-Browser,
// der angemeldete Nutzer bestätigt, die PWA holt einen Einmalcode (PKCE S256) und leitet an die App zurück; die App tauscht Code und
// Verifier gegen ein Gerätetoken, das nur für ihr Modul und einen Mandanten gilt. Jede Probe läuft über zwei Instanzen (app1/app2).
// Nur synthetische Daten.
final class DeviceLoginTests: AuthTestCase, @unchecked Sendable {
    override var testModules: [any HubModule] {
        [DMSModule(objectStore: ObjectStoreConfig(kind: .db), maxUploadBytes: 1_000_000), InvoiceModule()]
    }

    static let redirect = "org.example.docs:/callback"

    struct World {
        let alice: TestSession
        let tenantA: String
    }

    func world() async throws -> World {
        let alice = try await bootstrap(app1, VirtualAuthenticator())
        // Die API schreibt UUIDs groß (wie `uuidString`), Postgres-Text klein.
        let tenant = try await scalar("SELECT upper(tenant_id::text) AS v FROM memberships WHERE user_id = '\(alice.userID)'", as: String.self)
        for module in ["dms", "invoice"] { try await enable(module, tenant, by: alice) }
        return World(alice: alice, tenantA: tenant)
    }

    func enable(_ module: String, _ tenant: String, by s: TestSession, _ on: Bool = true) async throws {
        let r = try await call(app1, .PUT, "api/v1/tenants/\(tenant)/modules/\(module)", json: ["enabled": on], token: s.token)
        XCTAssertEqual(r.status, .ok, "\(r.json)")
    }

    struct PKCE { let verifier: String; let challenge: String }

    func pkce() -> PKCE {
        let verifier = Data((0..<32).map { _ in UInt8.random(in: 0...255) }).base64URL
        return PKCE(verifier: verifier, challenge: Data(SHA256.hash(data: Data(verifier.utf8))).base64URL)
    }

    func authorize(_ s: TestSession, tenant: String, module: String = "dms", challenge: String, redirect: String = DeviceLoginTests.redirect,
                   extra: [String: Any] = [:], via: Application? = nil) async throws -> Resp {
        let body: [String: Any] = ["module": module, "tenant_id": tenant, "code_challenge": challenge, "code_challenge_method": "S256",
                                   "redirect_uri": redirect, "device_name": "iPhone Synthetic", "state": "st-1"]
        return try await call(via ?? app1, .POST, "api/v1/auth/device-codes", json: body.merging(extra) { _, b in b }, token: s.token)
    }

    func exchange(_ code: String, _ verifier: String, redirect: String = DeviceLoginTests.redirect, via: Application? = nil) async throws -> Resp {
        try await call(via ?? app1, .POST, "api/v1/auth/device-tokens", json: ["code": code, "code_verifier": verifier, "redirect_uri": redirect])
    }

    /// Vollständiger Ablauf; Rückgabe: Gerätetoken und seine ID.
    func deviceToken(_ s: TestSession, tenant: String, module: String = "dms") async throws -> (token: String, id: String) {
        let p = pkce()
        let a = try await authorize(s, tenant: tenant, module: module, challenge: p.challenge)
        XCTAssertEqual(a.status, .created, "\(a.json)")
        let e = try await exchange(a.json["code"] as? String ?? "", p.verifier, via: app2)
        XCTAssertEqual(e.status, .created, "\(e.json)")
        return (e.json["token"] as? String ?? "", e.json["id"] as? String ?? "")
    }

    // MARK: AK-AB1-1 System-Browser, Einmalcode mit PKCE gegen Gerätetoken

    func testAKAB1_1_codeWithPKCEExchangesForModuleDeviceToken() async throws {
        let w = try await world()
        let p = pkce()
        let a = try await authorize(w.alice, tenant: w.tenantA, challenge: p.challenge)
        XCTAssertEqual(a.status, .created, "\(a.json)")
        let code = a.json["code"] as? String ?? ""
        XCTAssertEqual(code.count, 43)
        // Die PWA leitet an die App zurück; Code und state stehen in der Rückleitungsadresse.
        let redirectTo = try XCTUnwrap(URLComponents(string: a.json["redirect_to"] as? String ?? ""))
        XCTAssertEqual(redirectTo.scheme, "org.example.docs")
        XCTAssertEqual(redirectTo.queryItems?.first { $0.name == "code" }?.value, code)
        XCTAssertEqual(redirectTo.queryItems?.first { $0.name == "state" }?.value, "st-1")
        // Nur der Hash steht in der Datenbank.
        let stored = try await scalar("SELECT count(*)::bigint AS v FROM device_auth_codes WHERE code_hash = '\(AuthSecrets.hash(code))'", as: Int64.self)
        XCTAssertEqual(stored, 1)

        let e = try await exchange(code, p.verifier, via: app2)
        XCTAssertEqual(e.status, .created, "\(e.json)")
        let token = e.json["token"] as? String ?? ""
        XCTAssertTrue(token.hasPrefix("lhd_"))
        XCTAssertEqual(token.count, 47)
        XCTAssertEqual(e.json["module"] as? String, "dms")
        XCTAssertEqual(e.json["tenant_id"] as? String, w.tenantA)
        XCTAssertEqual(e.json["device_name"] as? String, "iPhone Synthetic")
        XCTAssertNotNil(e.json["expires_at"] as? String)

        // Das Token öffnet die Modulrouten auf beiden Instanzen und kennt sich selbst.
        for app in [app1!, app2!] {
            let docs = try await call(app, .GET, "api/v1/tenants/\(w.tenantA)/dms/documents", token: token)
            XCTAssertEqual(docs.status, .ok, "\(docs.json)")
        }
        let current = try await call(app1, .GET, "api/v1/auth/device-tokens/current", token: token)
        XCTAssertEqual(current.status, .ok, "\(current.json)")
        XCTAssertEqual(current.json["module"] as? String, "dms")
        XCTAssertEqual(current.json["tenant_id"] as? String, w.tenantA)
        XCTAssertEqual((current.json["user"] as? [String: Any])?["id"] as? String, w.alice.userID)

        // Audit ohne Geheimnis
        let audits = try await scalar("SELECT count(*)::bigint AS v FROM audit_log WHERE action IN ('auth.device_code.created', 'auth.device_token.created')", as: Int64.self)
        XCTAssertEqual(audits, 2)
        let leaked = try await scalar("SELECT count(*)::bigint AS v FROM audit_log WHERE meta::text LIKE '%\(code)%' OR meta::text LIKE '%\(token)%'", as: Int64.self)
        XCTAssertEqual(leaked, 0)
    }

    func testAKAB1_1_deviceTokenIsNoSession() async throws {
        let w = try await world()
        let t = try await deviceToken(w.alice, tenant: w.tenantA)
        // Kern- und Verwaltungsrouten: nie mit Gerätetoken (Tokens verwalten sich nicht selbst, keine Mandantenverwaltung).
        for (method, path) in [(HTTPMethod.GET, "api/v1/auth/session"), (.GET, "api/v1/tenants"), (.GET, "api/v1/tenants/\(w.tenantA)"),
                               (.GET, "api/v1/auth/devices"), (.GET, "api/v1/auth/api-tokens"), (.GET, "api/v1/auth/sessions"),
                               (.GET, "api/v1/tenants/\(w.tenantA)/modules"), (.GET, "api/v1/tenants/\(w.tenantA)/contacts")] {
            let r = try await call(app2, method, path, token: t.token)
            XCTAssertEqual(r.status, .unauthorized, "\(method) \(path): \(r.json)")
        }
        let p = pkce()
        let chained = try await authorize(TestSession(token: t.token, userID: w.alice.userID, csrf: "", handle: "alice"), tenant: w.tenantA, challenge: p.challenge)
        XCTAssertEqual(chained.status, .unauthorized, "Ein Gerätetoken stellt keine weiteren Codes aus")
        // Token-Routen mit API-Scope (Share-API) nehmen kein Gerätetoken.
        let share = try await call(app1, .POST, "api/v1/tenants/\(w.tenantA)/dms/share", token: t.token)
        XCTAssertEqual(share.status, .unauthorized)
        // Eine Sitzung ist kein Gerätetoken.
        let current = try await call(app1, .GET, "api/v1/auth/device-tokens/current", token: w.alice.token)
        XCTAssertEqual(current.status, .unauthorized)
    }

    func testAKAB1_1_authorizeValidatesInput() async throws {
        let w = try await world()
        let p = pkce()
        let noSession = try await call(app1, .POST, "api/v1/auth/device-codes", json: ["module": "dms", "tenant_id": w.tenantA, "code_challenge": p.challenge,
                                                                                      "code_challenge_method": "S256", "redirect_uri": Self.redirect, "device_name": "x"])
        XCTAssertEqual(noSession.status, .unauthorized)

        func field(_ extra: [String: Any]) async throws -> String? {
            let r = try await authorize(w.alice, tenant: w.tenantA, challenge: p.challenge, extra: extra)
            XCTAssertEqual(r.status, .unprocessableEntity, "\(extra): \(r.json)")
            return (r.json["errors"] as? [[String: Any]])?.first?["field"] as? String
        }
        let challengeField = try await field(["code_challenge": "short"])
        XCTAssertEqual(challengeField, "code_challenge")
        let methodField = try await field(["code_challenge_method": "plain"])
        XCTAssertEqual(methodField, "code_challenge_method")
        for bad in ["https://hub.example.org/callback", "http://localhost:5000/cb", "javascript:alert(1)", "labhubdocs:/callback",
                    "org.example.docs:/callback#frag", "http://127.0.0.1.example.org/cb", "data:text/html,x", ""] {
            let f = try await field(["redirect_uri": bad])
            XCTAssertEqual(f, "redirect_uri", bad)
        }
        let nameField = try await field(["device_name": ""])
        XCTAssertEqual(nameField, "device_name")
        let moduleField = try await field(["module": "unknown"])
        XCTAssertEqual(moduleField, "module")
        let unknownKey = try await field(["scopes": ["dms"]])
        XCTAssertEqual(unknownKey, "scopes")

        // Loopback-Rückleitung (RFC 8252 7.3) ist erlaubt, auch ohne state.
        for ok in ["http://127.0.0.1:53111/callback", "http://[::1]:53111/callback"] {
            let r = try await authorize(w.alice, tenant: w.tenantA, challenge: p.challenge, redirect: ok, extra: ["state": NSNull()])
            XCTAssertEqual(r.status, .created, "\(ok): \(r.json)")
        }
        // Modul für den Mandanten aus: 404 module_disabled; fremder Mandant: 404 not_found.
        try await enable("invoice", w.tenantA, by: w.alice, false)
        let off = try await authorize(w.alice, tenant: w.tenantA, module: "invoice", challenge: p.challenge)
        XCTAssertEqual(off.status, .notFound)
        XCTAssertEqual(off.problemCode, "module_disabled")
        let foreign = try await authorize(w.alice, tenant: UUID().uuidString, challenge: p.challenge)
        XCTAssertEqual(foreign.status, .notFound)
        XCTAssertEqual(foreign.problemCode, "not_found")
    }

    // MARK: AK-AB1-3 Abgefangener oder zweiter Code scheitert; Zwei-Instanzen-Test

    func testAKAB1_3_interceptedCodeWithoutVerifierFails() async throws {
        let w = try await world()
        let p = pkce()
        let code = try await authorize(w.alice, tenant: w.tenantA, challenge: p.challenge).json["code"] as? String ?? ""
        // Wer nur den Code abfängt, kennt den Verifier nicht.
        let attacker = try await exchange(code, pkce().verifier, via: app2)
        XCTAssertEqual(attacker.status, .badRequest)
        XCTAssertEqual(attacker.problemCode, "invalid_grant")
        // Der Code ist danach verbraucht, auch für den richtigen Verifier (ein Versuch je Code).
        let late = try await exchange(code, p.verifier)
        XCTAssertEqual(late.status, .badRequest)
        XCTAssertEqual(late.problemCode, "invalid_grant")
        let tokens = try await scalar("SELECT count(*)::bigint AS v FROM device_tokens", as: Int64.self)
        XCTAssertEqual(tokens, 0)
        // Unbekannter Code und falsche Rückleitungsadresse scheitern genauso.
        let unknown = try await exchange(AuthSecrets.token(), p.verifier)
        XCTAssertEqual(unknown.problemCode, "invalid_grant")
        let q = pkce()
        let code2 = try await authorize(w.alice, tenant: w.tenantA, challenge: q.challenge).json["code"] as? String ?? ""
        let otherRedirect = try await exchange(code2, q.verifier, redirect: "org.example.evil:/callback")
        XCTAssertEqual(otherRedirect.problemCode, "invalid_grant")
        let malformed = try await call(app1, .POST, "api/v1/auth/device-tokens", json: ["code": code2])
        XCTAssertEqual(malformed.status, .unprocessableEntity)
    }

    func testAKAB1_3_secondUseOfCodeFails() async throws {
        let w = try await world()
        let p = pkce()
        let code = try await authorize(w.alice, tenant: w.tenantA, challenge: p.challenge).json["code"] as? String ?? ""
        let first = try await exchange(code, p.verifier, via: app1)
        XCTAssertEqual(first.status, .created)
        let second = try await exchange(code, p.verifier, via: app2)
        XCTAssertEqual(second.status, .badRequest)
        XCTAssertEqual(second.problemCode, "invalid_grant")
        let tokens = try await scalar("SELECT count(*)::bigint AS v FROM device_tokens", as: Int64.self)
        XCTAssertEqual(tokens, 1)
        let replays = try await scalar("SELECT count(*)::bigint AS v FROM audit_log WHERE action = 'auth.device_code.rejected'", as: Int64.self)
        XCTAssertEqual(replays, 1)
    }

    func testAKAB1_3_expiredCodeFails() async throws {
        let w = try await world()
        let p = pkce()
        let code = try await authorize(w.alice, tenant: w.tenantA, challenge: p.challenge).json["code"] as? String ?? ""
        try await db.raw("UPDATE device_auth_codes SET expires_at = now() - interval '1 second'").run()
        let r = try await exchange(code, p.verifier)
        XCTAssertEqual(r.problemCode, "invalid_grant")
    }

    func testAKAB1_3_twoInstancesExchangeSameCodeConcurrently() async throws {
        let w = try await world()
        for _ in 0..<5 {
            let p = pkce()
            let code = try await authorize(w.alice, tenant: w.tenantA, challenge: p.challenge).json["code"] as? String ?? ""
            async let a = exchange(code, p.verifier, via: app1)
            async let b = exchange(code, p.verifier, via: app2)
            let statuses = [try await a.status, try await b.status]
            XCTAssertEqual(statuses.filter { $0 == .created }.count, 1, "\(statuses)")
            XCTAssertEqual(statuses.filter { $0 == .badRequest }.count, 1, "\(statuses)")
        }
        let tokens = try await scalar("SELECT count(*)::bigint AS v FROM device_tokens", as: Int64.self)
        XCTAssertEqual(tokens, 5)
    }

    // MARK: AK-AB1-2 Scopes, Mandantenbindung, Widerruf wirkt sofort, Liste in der PWA

    func testAKAB1_2_tenantBinding() async throws {
        let w = try await world()
        let tenantB = (try await call(app1, .POST, "api/v1/tenants", json: ["name": "Zweiter Mandant"], token: w.alice.token)).json["id"] as! String
        try await enable("dms", tenantB, by: w.alice)
        let t = try await deviceToken(w.alice, tenant: w.tenantA)
        let own = try await call(app2, .GET, "api/v1/tenants/\(w.tenantA)/dms/documents", token: t.token)
        XCTAssertEqual(own.status, .ok)
        // Der Nutzer ist auch in B Mitglied, das Token gilt dort trotzdem nicht.
        let other = try await call(app2, .GET, "api/v1/tenants/\(tenantB)/dms/documents", token: t.token)
        XCTAssertEqual(other.status, .notFound)
        XCTAssertEqual(other.problemCode, "not_found")
        // Mitgliedschaft im gebundenen Mandanten endet: Token wirkt nicht mehr (Prüfung bei jeder Nutzung).
        try await db.raw("DELETE FROM memberships WHERE user_id = \(bind: UUID(uuidString: w.alice.userID)!) AND tenant_id = \(bind: UUID(uuidString: w.tenantA)!)").run()
        let gone = try await call(app1, .GET, "api/v1/tenants/\(w.tenantA)/dms/documents", token: t.token)
        XCTAssertEqual(gone.status, .notFound)
    }

    func testAKAB1_2_rolePermissionsStillApply() async throws {
        let w = try await world()
        let bobInvite = try await invite(app1, by: w.alice, tenant: w.tenantA, role: "member")
        let bob = session(try await register(app1, VirtualAuthenticator(), invite: bobInvite, handle: "bob"), handle: "bob")
        let t = try await deviceToken(bob, tenant: w.tenantA)
        let read = try await call(app1, .GET, "api/v1/tenants/\(w.tenantA)/dms/documents", token: t.token)
        XCTAssertEqual(read.status, .ok)
        let manage = try await call(app1, .GET, "api/v1/tenants/\(w.tenantA)/dms/sources", token: t.token)
        XCTAssertEqual(manage.status, .forbidden, "Die Rolle member darf keine Quellen verwalten, auch nicht über die App")
        // Bob sieht nur seine Geräte und kann fremde nicht widerrufen.
        let alices = try await deviceToken(w.alice, tenant: w.tenantA)
        let list = try await call(app2, .GET, "api/v1/auth/devices", token: bob.token)
        XCTAssertEqual((list.json["items"] as? [[String: Any]])?.compactMap { $0["id"] as? String }, [t.id])
        let foreign = try await call(app2, .DELETE, "api/v1/auth/devices/\(alices.id)", token: bob.token)
        XCTAssertEqual(foreign.status, .notFound)
        let still = try await call(app1, .GET, "api/v1/tenants/\(w.tenantA)/dms/documents", token: alices.token)
        XCTAssertEqual(still.status, .ok)
    }

    func testAKAB1_2_listAndRevokeTakeEffectImmediatelyOnOtherInstance() async throws {
        let w = try await world()
        let docs = try await deviceToken(w.alice, tenant: w.tenantA, module: "dms")
        let invoice = try await deviceToken(w.alice, tenant: w.tenantA, module: "invoice")
        let list = try await call(app2, .GET, "api/v1/auth/devices", token: w.alice.token)
        XCTAssertEqual(list.status, .ok, "\(list.json)")
        let items = list.json["items"] as? [[String: Any]] ?? []
        XCTAssertEqual(Set(items.compactMap { $0["id"] as? String }), [docs.id, invoice.id])
        let first = try XCTUnwrap(items.first { $0["id"] as? String == docs.id })
        XCTAssertEqual(first["module"] as? String, "dms")
        XCTAssertEqual(first["tenant_id"] as? String, w.tenantA)
        XCTAssertNotNil(first["tenant_name"] as? String)
        XCTAssertEqual(first["device_name"] as? String, "iPhone Synthetic")
        XCTAssertNil(first["token"], "Kein Klartext in der Liste")

        let before = try await call(app2, .GET, "api/v1/tenants/\(w.tenantA)/dms/documents", token: docs.token)
        XCTAssertEqual(before.status, .ok)
        let lastUsed = try await scalar("SELECT last_used_at::text AS v FROM device_tokens WHERE id = '\(docs.id)'", as: String?.self)
        XCTAssertNotNil(lastUsed)
        let revoke = try await call(app1, .DELETE, "api/v1/auth/devices/\(docs.id)", token: w.alice.token)
        XCTAssertEqual(revoke.status, .noContent)
        let again = try await call(app1, .DELETE, "api/v1/auth/devices/\(docs.id)", token: w.alice.token)
        XCTAssertEqual(again.status, .noContent, "Widerruf ist wiederholbar")
        let after = try await call(app2, .GET, "api/v1/tenants/\(w.tenantA)/dms/documents", token: docs.token)
        XCTAssertEqual(after.status, .unauthorized, "Widerruf wirkt sofort auf der anderen Instanz")
        let listAfter = try await call(app2, .GET, "api/v1/auth/devices", token: w.alice.token)
        XCTAssertEqual((listAfter.json["items"] as? [[String: Any]])?.compactMap { $0["id"] as? String }, [invoice.id])

        // Die App meldet sich selbst ab.
        let signOut = try await call(app2, .DELETE, "api/v1/auth/device-tokens/current", token: invoice.token)
        XCTAssertEqual(signOut.status, .noContent)
        let afterSignOut = try await call(app1, .GET, "api/v1/tenants/\(w.tenantA)/invoice/documents", token: invoice.token)
        XCTAssertEqual(afterSignOut.status, .unauthorized)
        let revocations = try await scalar("SELECT count(*)::bigint AS v FROM audit_log WHERE action = 'auth.device_token.revoked'", as: Int64.self)
        XCTAssertEqual(revocations, 2)

        // Abgelaufene Tokens und deaktivierte Nutzer: abgewiesen.
        let third = try await deviceToken(w.alice, tenant: w.tenantA)
        try await db.raw("UPDATE device_tokens SET expires_at = now() - interval '1 second' WHERE id = \(bind: UUID(uuidString: third.id)!)").run()
        let expired = try await call(app1, .GET, "api/v1/tenants/\(w.tenantA)/dms/documents", token: third.token)
        XCTAssertEqual(expired.status, .unauthorized)
    }

    // MARK: AK-AB1-4 Jede Modul-App erhält ein eigenes Token, begrenzt auf ihr Modul

    func testAKAB1_4_docsTokenReachesNoInvoiceRoute() async throws {
        let w = try await world()
        let docs = try await deviceToken(w.alice, tenant: w.tenantA, module: "dms")
        let invoice = try await deviceToken(w.alice, tenant: w.tenantA, module: "invoice")
        XCTAssertNotEqual(docs.token, invoice.token)
        // Jede registrierte Rechnungsroute weist das docs-Token ab, bevor ein Handler läuft (Platzhalter mit erfundenen IDs).
        let invoiceRoutes = app1.moduleRoutes.filter { $0.module == "invoice" }
        XCTAssertGreaterThan(invoiceRoutes.count, 10)
        for route in invoiceRoutes {
            let path = route.path.dropFirst().replacingOccurrences(of: "{tenant}", with: w.tenantA)
                .replacingOccurrences(of: "\\{[a-z_]+\\}", with: UUID().uuidString, options: .regularExpression)
            let r = try await call(app2, HTTPMethod(rawValue: route.method), String(path), json: [:], token: docs.token)
            XCTAssertEqual(r.status, .unauthorized, "\(route.method) \(route.path)")
        }
        // Und umgekehrt: das invoice-Token erreicht keine DMS-Route, aber die eigenen.
        for route in app1.moduleRoutes where route.module == "dms" {
            let path = route.path.dropFirst().replacingOccurrences(of: "{tenant}", with: w.tenantA)
                .replacingOccurrences(of: "\\{[a-z_]+\\}", with: UUID().uuidString, options: .regularExpression)
            let r = try await call(app1, HTTPMethod(rawValue: route.method), String(path), json: [:], token: invoice.token)
            XCTAssertEqual(r.status, .unauthorized, "\(route.method) \(route.path)")
        }
        let own = try await call(app1, .GET, "api/v1/tenants/\(w.tenantA)/invoice/documents", token: invoice.token)
        XCTAssertEqual(own.status, .ok, "\(own.json)")
        let ownDocs = try await call(app1, .GET, "api/v1/tenants/\(w.tenantA)/dms/documents", token: docs.token)
        XCTAssertEqual(ownDocs.status, .ok)
    }

    // MARK: Migration (Expand, Revert)

    func testMigrationRevertAndReapply() async throws {
        let migration = CreateDeviceLogins()
        XCTAssertEqual(migration.name, "024_device_logins")
        try await migration.revert(on: app1.db(.psql))
        let gone = try await scalar("SELECT count(*)::bigint AS v FROM information_schema.tables WHERE table_name IN ('device_tokens', 'device_auth_codes')", as: Int64.self)
        XCTAssertEqual(gone, 0)
        try await migration.prepare(on: app1.db(.psql))
        let back = try await scalar("SELECT count(*)::bigint AS v FROM information_schema.tables WHERE table_name IN ('device_tokens', 'device_auth_codes')", as: Int64.self)
        XCTAssertEqual(back, 2)
    }
}
