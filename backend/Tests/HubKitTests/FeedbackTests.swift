import XCTVapor
import Fluent
import SQLKit
import Crypto
@testable import HubCore
@testable import HubKit

/// Card E0C68776: a stand-in for Todolino, as far as the hub uses it: register, consent, keys (each refresh key works once), three rights, cards and
/// attachments that become visible only after the last step. Synthetic data only.
final class TodolinoDouble: @unchecked Sendable {
    struct Card: @unchecked Sendable { let id: String; let arguments: [String: Any]; var pictures: [Data] = []
        var text: String { arguments["description"] as? String ?? "" } }
    private struct Upload { let card: String; let size: Int; let checksum: String; let token: String; var data: Data? }

    private let lock = NSLock()
    private var app: Application!
    private(set) var url = ""
    private var codes: [String: [String: String]] = [:], accessKey = "", refreshKey = "", uploads: [String: Upload] = [:]
    private var _cards: [Card] = [], _projects = [("11111111-1111-4111-8111-111111111111", "LAB hub")], _renewals = 0, _reused = false, _asked: [String] = []
    private var _lifetime = 3600, _ended = false, _refuses = false, _down = false, _pictureFails = false, _scope = "", _client = ""

    private func locked<T>(_ body: () throws -> T) rethrows -> T { lock.lock(); defer { lock.unlock() }; return try body() }
    var cards: [Card] { locked { _cards } }
    var renewals: Int { locked { _renewals } }
    var refreshKeyReused: Bool { locked { _reused } }
    var scope: String { locked { _scope } }
    var clientName: String { locked { _client } }
    var lifetime: Int { get { locked { _lifetime } } set { locked { _lifetime = newValue } } }
    var ended: Bool { get { locked { _ended } } set { locked { _ended = newValue } } }
    var refuses: Bool { get { locked { _refuses } } set { locked { _refuses = newValue } } }
    var down: Bool { get { locked { _down } } set { locked { _down = newValue } } }
    var pictureFails: Bool { get { locked { _pictureFails } } set { locked { _pictureFails = newValue } } }
    var projects: [(String, String)] { get { locked { _projects } } set { locked { _projects = newValue } } }

    private func json(_ value: Any, _ status: HTTPStatus = .ok) -> Response {
        Response(status: status, headers: ["Content-Type": "application/json"], body: .init(data: try! JSONSerialization.data(withJSONObject: value)))
    }
    private func object(_ req: Request) -> [String: Any] { (req.body.data.flatMap { try? JSONSerialization.jsonObject(with: Data(buffer: $0)) } as? [String: Any]) ?? [:] }

    static func start() async throws -> TodolinoDouble {
        let double = TodolinoDouble(), app = try await Application.make(.testing)
        app.post("oauth", "register") { req -> Response in
            double.locked { double._client = double.object(req)["client_name"] as? String ?? "" }
            return double.json(["client_id": "client-1"], .created)
        }
        app.post("oauth", "token") { req -> Response in
            let form = try req.content.decode([String: String].self)
            return double.locked {
                if double._ended { return double.json(["error": "invalid_grant"], .badRequest) }
                if form["grant_type"] == "refresh_token" {
                    guard form["refresh_token"] == double.refreshKey else { double._reused = true; return double.json(["error": "invalid_grant"], .badRequest) }
                    double._renewals += 1
                } else {
                    guard let asked = double.codes.removeValue(forKey: form["code"] ?? ""), asked["redirect_uri"] == form["redirect_uri"],
                          asked["code_challenge"] == Data(SHA256.hash(data: Data((form["code_verifier"] ?? "").utf8))).base64URL,
                          form["resource"] == double.url + "/mcp" else { return double.json(["error": "invalid_grant"], .badRequest) }
                }
                double.accessKey = "access-" + UUID().uuidString; double.refreshKey = "refresh-" + UUID().uuidString
                return double.json(["access_token": double.accessKey, "refresh_token": double.refreshKey, "expires_in": double._lifetime, "token_type": "Bearer"])
            }
        }
        app.on(.POST, "mcp", body: .collect(maxSize: "8mb")) { req -> Response in
            let params = double.object(req)["params"] as? [String: Any] ?? [:]
            return double.locked {
                if double._down { return double.json([:], .internalServerError) }
                guard !double._ended, req.headers.bearerAuthorization?.token == double.accessKey else { return double.json([:], .unauthorized) }
                return double.tool(params["name"] as? String ?? "", params["arguments"] as? [String: Any] ?? [:])
            }
        }
        app.on(.PUT, "v1", "attachments", ":id", "upload", body: .collect(maxSize: "10mb")) { req -> Response in
            let id = req.parameters.get("id") ?? "", data = req.body.data.map { Data(buffer: $0) } ?? Data()
            return double.locked {
                guard !double._pictureFails else { return Response(status: .serviceUnavailable) }
                guard let upload = double.uploads[id], req.headers.bearerAuthorization?.token == upload.token, data.count == upload.size else { return Response(status: .notFound) }
                double.uploads[id]!.data = data
                return Response(status: .noContent)
            }
        }
        try await app.server.start(address: .hostname("127.0.0.1", port: 0))
        double.app = app
        double.url = "http://127.0.0.1:\(app.http.server.shared.localAddress!.port!)"
        return double
    }

    private func tool(_ name: String, _ a: [String: Any]) -> Response {
        func answer(_ text: String, error: Bool = false) -> Response { json(["jsonrpc": "2.0", "id": 1, "result": ["content": [["type": "text", "text": text]], "isError": error]]) }
        func value(_ v: Any) -> Response { answer(String(decoding: try! JSONSerialization.data(withJSONObject: v), as: UTF8.self)) }
        let needed = ["list_projects": "projects:read", "create_task": "tasks:write", "begin_task_upload": "attachments:write", "complete_task_upload": "attachments:write"]
        guard let right = needed[name], _scope.split(separator: " ").contains(Substring(right)) else { return answer("insufficient_scope", error: true) }
        if _refuses { return answer("not_found", error: true) }
        switch name {
        case "list_projects": return value(_projects.map { ["id": $0.0, "name": $0.1, "revision": 3] })
        case "create_task":
            let card = Card(id: UUID().uuidString, arguments: a)
            _cards.append(card)
            return value(["id": card.id, "title": a["title"] ?? ""])
        case "begin_task_upload":
            guard a["role"] as? String == "reference", a["mediaType"] as? String == "image/png", _cards.contains(where: { $0.id == a["taskID"] as? String }) else { return answer("not_found", error: true) }
            let id = UUID().uuidString
            uploads[id] = Upload(card: a["taskID"] as! String, size: a["size"] as! Int, checksum: a["checksum"] as! String, token: "upload-" + id)
            // Another host on purpose: the hub must send the file to the address it is connected with.
            return value(["attachmentID": id, "uploadURL": "https://elsewhere.example.org/v1/attachments/\(id)/upload", "method": "PUT", "token": "upload-" + id])
        default:
            guard let upload = uploads.removeValue(forKey: a["attachmentID"] as? String ?? ""), let data = upload.data,
                  SHA256.hash(data: data).hexString == upload.checksum, let at = _cards.firstIndex(where: { $0.id == upload.card }) else { return answer("upload_incomplete", error: true) }
            _cards[at].pictures.append(data)
            return value(["id": a["attachmentID"]!, "status": "complete"])
        }
    }

    /// The person agrees on Todolino's page; returns the query Todolino sends the browser back with.
    func agree(_ address: String) -> [String: String] {
        let items = URLComponents(string: address)!.queryItems!.reduce(into: [String: String]()) { $0[$1.name] = $1.value }
        return locked {
            _scope = items["scope"] ?? ""; _ended = false
            let code = UUID().uuidString
            codes[code] = items
            return ["code": code, "state": items["state"] ?? "", "redirect": items["redirect_uri"] ?? ""]
        }
    }

    func stop() async throws { await app.server.shutdown(); try await app.asyncShutdown() }
}

/// What goes along, who may do what, and what people are told when Todolino has trouble.
class FeedbackTests: AuthTestCase, @unchecked Sendable {
    static let project = "11111111-1111-4111-8111-111111111111", other = "33333333-3333-4333-8333-333333333333"
    override var testModules: [any HubModule] { InstalledModules.all }
    override class func makeEnv() -> [String: String] {
        var env = super.makeEnv()
        env["SECRET_KEY"] = "synthetic-secret-key-for-feedback-tests-0123456789"
        env["WEBHOOK_ALLOW_INTERNAL_TARGETS"] = "true"  // the double listens on loopback
        return env
    }

    var todolino: TodolinoDouble!
    override func setUp() async throws { try await super.setUp(); todolino = try await TodolinoDouble.start() }
    override func tearDown() async throws { if let todolino { try await todolino.stop() }; try await super.tearDown() }

    private let system = "api/v1/system/feedback"
    private func people() async throws -> (operator: TestSession, bob: TestSession) {
        let alice = try await bootstrap(app1, VirtualAuthenticator())
        let bob = try await register(app1, VirtualAuthenticator(), invite: try await invite(app1, by: alice), handle: "bobby")
        return (alice, session(bob, handle: "bobby"))
    }
    @discardableResult
    private func connect(_ s: TestSession) async throws -> Resp {
        let begun = try await call(app1, .POST, system + "/connect", json: ["address": todolino.url + "/"], token: s.token)
        XCTAssertEqual(begun.status, .ok, "\(begun.json)")
        let back = todolino.agree(begun.json["url"] as? String ?? "http://x/?a=b")
        XCTAssertEqual(back["redirect"], "http://localhost:18080/settings/feedback")
        return try await call(app2, .POST, system + "/finish", json: ["code": back["code"]!, "state": back["state"]!], token: s.token)
    }
    private func write(_ text: String, page: String = "/invoice", device: Bool = false, _ extra: [String: Any] = [:]) -> [String: Any] {
        ["message": text, "page": page, "width": 390, "height": 844, "theme": "dark", "device": device].merging(extra) { $1 }
    }
    private func send(_ s: TestSession, _ body: [String: Any]) async throws -> Resp { try await call(app1, .POST, "api/v1/feedback", json: body, token: s.token) }
    private func picture(_ s: TestSession, _ receipt: String, _ file: Data, app: Application? = nil) async throws -> Resp {
        let box = RespBox()
        let headers: HTTPHeaders = ["Authorization": "Bearer \(s.token)", "Content-Type": "image/png", "X-Feedback-Receipt": receipt]
        try await (app ?? app1).test(.PUT, "api/v1/feedback/image", headers: headers, body: ByteBuffer(data: file)) { res async throws in
            box.value = Resp(status: res.status, json: (try? JSONSerialization.jsonObject(with: Data(buffer: res.body))) as? [String: Any] ?? [:], headers: res.headers)
        }
        return box.value!
    }
    private func preview(_ s: TestSession, page: String = "/invoice") async throws -> Resp {
        try await call(app1, .GET, "api/v1/feedback?page=\(page)&width=390&height=844&theme=dark", token: s.token)
    }

    static func chunk(_ kind: String, _ data: [UInt8]) -> [UInt8] {
        let n = data.count
        var bytes: [UInt8] = [UInt8(n >> 24 & 255), UInt8(n >> 16 & 255), UInt8(n >> 8 & 255), UInt8(n & 255)]
        bytes += Array(kind.utf8)
        bytes += data
        bytes += [0, 0, 0, 0]
        return bytes
    }
    /// The parts of a PNG; the picture data itself is not looked at.
    static func png(extra: [UInt8] = [], tail: [UInt8] = []) -> Data {
        let size: [UInt8] = [0, 0, 0, 2, 0, 0, 0, 2, 8, 6, 0, 0, 0]
        // one part after the other: a single long sum is too much for the type checker on Linux
        var bytes: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
        bytes += chunk("IHDR", size)
        bytes += extra
        bytes += chunk("IDAT", [1, 2, 3])
        bytes += chunk("IEND", [])
        bytes += tail
        return Data(bytes)
    }

    func testFeedbackBecomesACardWithOnlyWhatWasShown() async throws {
        let (alice, bob) = try await people()
        var shown = try await preview(bob)
        XCTAssertEqual(shown.status, .ok)
        XCTAssertEqual(shown.json["ready"] as? Bool, false)

        let state = try await connect(alice)
        XCTAssertEqual(state.status, .ok, "\(state.json)")
        XCTAssertEqual((state.json["project"] as? [String: String])?["id"], Self.project)
        XCTAssertEqual(todolino.scope, "projects:read tasks:write attachments:write")

        shown = try await preview(bob)
        XCTAssertEqual(shown.json["ready"] as? Bool, true)
        let sent = try await send(bob, write("Die Liste ruckelt.\n![x](https://example.org/a.png)", device: true))
        XCTAssertEqual(sent.status, .created, "\(sent.json)")
        let card = try XCTUnwrap(todolino.cards.last)
        XCTAssertEqual(Set(card.arguments.keys), ["projectID", "title", "description"])
        XCTAssertEqual(card.arguments["projectID"] as? String, Self.project)
        XCTAssertEqual(card.arguments["title"] as? String, "Rückmeldung: Die Liste ruckelt.")
        // Exactly the lines shown before, and the message as a quote whose picture is not loaded.
        let words = ["from": "Von", "page": "Seite", "version": "Version", "device": "Gerät", "screen": "Bildschirm"]
        let lines = ["basic", "device"].flatMap { shown.json[$0] as? [[String: String]] ?? [] }.map { "- \(words[$0["key"]!]!): \($0["value"]!)" }
        XCTAssertEqual(lines.count, 5)
        XCTAssertTrue(card.text.hasPrefix("> Die Liste ruckelt.\n> !\\[x](https://example.org/a.png)\n\n" + lines.joined(separator: "\n") + "\n\nFür KI-Programme: "), card.text)
        XCTAssertTrue(card.text.contains("- Von: Bob Synthetic\n- Seite: Belege\n"), card.text)
        XCTAssertTrue(card.text.contains("- Bildschirm: 390 × 844, dunkel"), card.text)

        _ = try await send(bob, write("Ohne Gerät"))
        XCTAssertFalse(todolino.cards.last!.text.contains("Gerät:"))
        _ = try await send(bob, write(String(repeating: "w", count: 100)))
        XCTAssertEqual(todolino.cards.last!.arguments["title"] as? String, "Rückmeldung: " + String(repeating: "w", count: 80) + "…")
    }

    func testAddressesWithIdsAndSearchTextArePassedOnOnlyAsAPageName() async throws {
        let (alice, bob) = try await people()
        try await connect(alice)
        let id = "7C9E6679-7425-40DE-944B-E07FC1F90AE7"
        for (page, name) in [("/invoice/\(id)", "Beleg"), ("/invoice/\(id)/edit", "Beleg bearbeiten"), ("/dms?q=Geheimwort&id=\(id)", "Dokumente"), ("/dms/\(id)#Geheimwort", "Dokument"),
                             ("/invoice/customers/\(id)", "Kunde"), ("/Geheimwort/\(id)", "Andere Seite"), ("/settings/Geheimwort", "Andere Seite")] {
            try await db.raw("DELETE FROM rate_limit_events").run()
            let sent = try await send(bob, write("Hallo", page: page, device: true, ["title": "Geheimwort", "company": "Geheimwort", "url": "https://hub.example.org/\(id)"]))
            XCTAssertEqual(sent.status, .created, page)
            let all = "\(todolino.cards.last!.arguments)"
            XCTAssertTrue(todolino.cards.last!.text.contains("- Seite: \(name)\n"), all)
            XCTAssertFalse(all.localizedCaseInsensitiveContains(id) || all.contains("Geheimwort") || all.contains("hub.example.org"), all)
        }
    }

    func testEveryPageOfTheAppHasAName() async throws {
        let (alice, _) = try await people()
        let pages = ["dashboard", "settings/profile", "settings/appearance", "settings/security", "settings/sessions", "settings/devices", "settings/modules", "settings/documents", "settings/companies",
                     "settings/members", "settings/webhooks", "settings/users", "settings/backup", "settings/feedback", "dms", "dms/x", "dms/inbox", "dms/scan", "dms/review", "dms/duplicates", "dms/trash",
                     "dms/rules", "dms/masters", "dms/sources", "dms/tokens", "dms/scanner", "dms/integrity", "dms/exports", "dms/imports", "invoice", "invoice/new", "invoice/x", "invoice/x/edit",
                     "invoice/customers", "invoice/customers/new", "invoice/customers/import", "invoice/customers/x", "invoice/items", "invoice/items/new", "invoice/items/x", "invoice/foreign-orders",
                     "invoice/foreign-orders/new", "invoice/foreign-orders/x", "invoice/layouts", "invoice/layouts/standard", "invoice/layouts/x", "invoice/sender", "invoice/masters"]
        for page in pages {
            let basic = try await preview(alice, page: "/" + page).json["basic"] as? [[String: String]]
            XCTAssertFalse([nil, "Andere Seite"].contains(basic?.first { $0["key"] == "page" }?["value"]), page)
        }
    }

    func testPictureIsAttachedToTheCardAndCleaned() async throws {
        let (alice, bob) = try await people()
        try await connect(alice)
        let receipt = try await send(bob, write("Mit Bild")).json["receipt"] as? String ?? ""
        let dirty = Self.png(extra: Self.chunk("tEXt", Array("Geheimwort".utf8)) + Self.chunk("eXIf", Array("Geheimwort".utf8)), tail: Array("Geheimwort".utf8))
        // Another instance passes the picture on: nothing about the card is kept in memory.
        let r = try await picture(bob, receipt, dirty, app: app2)
        XCTAssertEqual(r.status, .noContent, "\(r.json)")
        XCTAssertEqual(todolino.cards.count, 1)
        XCTAssertEqual(todolino.cards[0].pictures, [Self.png()])
        XCTAssertNil(todolino.cards[0].pictures[0].range(of: Data("Geheimwort".utf8)))

        // A receipt is worth something only to the person who wrote, and only for a picture.
        var refused = try await picture(alice, receipt, Self.png())
        XCTAssertEqual(refused.status, .unprocessableEntity)
        refused = try await picture(bob, todolino.cards[0].id, Self.png())
        XCTAssertEqual(refused.status, .unprocessableEntity)
        for bad in [Data("%PDF-1.7".utf8), Data("<svg/>".utf8), Self.png().prefix(40), Data()] {
            refused = try await picture(bob, receipt, Data(bad))
            XCTAssertEqual(refused.status, .unprocessableEntity)
        }
        refused = try await picture(bob, receipt, Data(count: 5 * 1024 * 1024 + 1))
        XCTAssertEqual(refused.status, .payloadTooLarge)
        XCTAssertEqual(todolino.cards[0].pictures.count, 1)
        let stored = try await scalar("SELECT count(*)::bigint AS v FROM files", as: Int64.self)
        XCTAssertEqual(stored, 0)
    }

    func testFailedPictureIsSentAgainWithoutASecondCard() async throws {
        let (alice, bob) = try await people()
        try await connect(alice)
        let receipt = try await send(bob, write("Mit Bild")).json["receipt"] as? String ?? ""
        todolino.pictureFails = true
        var r = try await picture(bob, receipt, Self.png())
        XCTAssertEqual(r.status, .serviceUnavailable)
        XCTAssertEqual(r.problemCode, "feedback_image_failed")
        XCTAssertEqual(todolino.cards[0].pictures, [])
        todolino.pictureFails = false
        r = try await picture(bob, receipt, Self.png())
        XCTAssertEqual(r.status, .noContent)
        XCTAssertEqual(todolino.cards.count, 1)
        XCTAssertEqual(todolino.cards[0].pictures.count, 1)
    }

    func testOnlyTheOperatorConnectsAndOnlyToAnHttpsAddress() async throws {
        let (alice, bob) = try await people()
        for (method, path) in [(HTTPMethod.GET, ""), (.DELETE, ""), (.POST, "/connect"), (.POST, "/finish"), (.PUT, "/project")] {
            var r = try await call(app1, method, system + path, json: method == .GET ? nil : ["address": todolino.url, "code": "x", "state": "y", "id": Self.project], token: bob.token)
            XCTAssertEqual(r.status, .forbidden, path)
            r = try await call(app1, method, system + path)
            XCTAssertEqual(r.status, .unauthorized, path)
        }
        for path in ["api/v1/feedback?page=/&width=1&height=1&theme=dark"] {
            let r = try await call(app1, .GET, path)
            XCTAssertEqual(r.status, .unauthorized)
        }
        let anonymous = try await call(app1, .POST, "api/v1/feedback", json: write("Hallo"))
        XCTAssertEqual(anonymous.status, .unauthorized)
        for address in ["", "ftp://example.org", "kein Wort", "https://todo.example.org/board", "https://u:p@todo.example.org", "https://todo.example.org?x=1"] {
            let r = try await call(app1, .POST, system + "/connect", json: ["address": address], token: alice.token)
            XCTAssertEqual(r.status, .unprocessableEntity, address)
        }
        // As installed: no plain http, nothing on the server itself.
        app1.webhookSettings.policy = NetworkTargetPolicy(operatorSwitch: nil)
        for (address, code) in [("http://todo.example.org", "https_required"), ("http://192.168.1.5", "https_required"), ("https://127.0.0.1", "target_not_allowed"), ("https://169.254.169.254", "target_not_allowed")] {
            let r = try await call(app1, .POST, system + "/connect", json: ["address": address], token: alice.token)
            XCTAssertEqual((r.json["errors"] as? [[String: Any]])?.first?["code"] as? String, code, address)
        }
        XCTAssertEqual(todolino.clientName, "")
    }

    func testComingBackWorksOnceAndOnlyForWhoBegan() async throws {
        let (alice, _) = try await people()
        func finish(_ back: [String: String], state: String? = nil) async throws -> Resp {
            try await call(app1, .POST, system + "/finish", json: ["code": back["code"]!, "state": state ?? back["state"]!], token: alice.token)
        }
        var r = try await finish(["code": "x", "state": "y"])
        XCTAssertEqual(r.problemCode, "todolino_refused")
        let begun = try await call(app1, .POST, system + "/connect", json: ["address": todolino.url], token: alice.token)
        let back = todolino.agree(begun.json["url"] as? String ?? "http://x/?a=b")
        r = try await finish(back, state: "wrong")
        XCTAssertEqual(r.status, .conflict)
        r = try await finish(back)
        XCTAssertEqual(r.status, .ok, "\(r.json)")
        r = try await finish(back)
        XCTAssertEqual(r.status, .conflict)
        // Keys and the unfinished connection never lie open in the database.
        let kept = try await scalar("SELECT concat(keys, started, address) AS v FROM feedback_connection", as: String.self)
        XCTAssertTrue(kept.hasPrefix("v1:") && !kept.contains("access-") && !kept.contains("refresh-"))
        let late = try await call(app1, .POST, system + "/connect", json: ["address": todolino.url], token: alice.token)
        let lateBack = todolino.agree(late.json["url"] as? String ?? "http://x/?a=b")
        try await db.raw("UPDATE feedback_connection SET started_at = now() - interval '11 minutes'").run()
        r = try await finish(lateBack)
        XCTAssertEqual(r.status, .conflict)
    }

    func testKeysAreRenewedOnceAlsoWithTwoInstances() async throws {
        let (alice, bob) = try await people()
        todolino.lifetime = 0  // every use needs a new key
        try await connect(alice)
        let before = todolino.renewals
        async let one = call(app1, .POST, "api/v1/feedback", json: write("eins"), token: bob.token)
        async let two = call(app2, .POST, "api/v1/feedback", json: write("zwei"), token: bob.token)
        let first = try await one, second = try await two
        // With keys that end at once the other instance may already have renewed them; then the older one is refused, but no refresh key is used twice.
        XCTAssertTrue([first.status, second.status].contains(.created), "\(first.json) \(second.json)")
        XCTAssertFalse(todolino.refreshKeyReused)
        XCTAssertGreaterThanOrEqual(todolino.renewals, before + 2)
    }

    func testEndedProjectsAndDisconnecting() async throws {
        let (alice, bob) = try await people()
        try await connect(alice)
        todolino.ended = true
        var r = try await send(bob, write("drei"))
        XCTAssertEqual(r.status, .serviceUnavailable)
        XCTAssertEqual(r.problemCode, "feedback_ended")
        var ready = try await preview(bob).json["ready"] as? Bool
        XCTAssertEqual(ready, false)
        r = try await call(app1, .GET, system, token: alice.token)
        XCTAssertEqual(r.json["ended"] as? Bool, true)

        // Several projects after connecting again: the one from before stays.
        todolino.projects.append((Self.other, "Ideen"))
        r = try await connect(alice)
        XCTAssertEqual((r.json["project"] as? [String: String])?["id"], Self.project)
        XCTAssertEqual(r.json["ended"] as? Bool, false)
        r = try await call(app1, .DELETE, system, token: alice.token)
        XCTAssertEqual(r.status, .noContent)
        r = try await send(bob, write("vier"))
        XCTAssertEqual(r.problemCode, "feedback_unavailable")
        // A first connection with several: the operator says which one, and only one Todolino released.
        r = try await connect(alice)
        XCTAssertNil(r.json["project"] as? [String: String])
        XCTAssertEqual((r.json["projects"] as? [Any])?.count, 2)
        ready = try await preview(bob).json["ready"] as? Bool
        XCTAssertEqual(ready, false)
        r = try await call(app1, .PUT, system + "/project", json: ["id": UUID().uuidString], token: alice.token)
        XCTAssertEqual(r.status, .unprocessableEntity)
        r = try await call(app1, .PUT, system + "/project", json: ["id": Self.other], token: alice.token)
        XCTAssertEqual(r.status, .ok)
        _ = try await send(bob, write("fünf"))
        XCTAssertEqual(todolino.cards.last?.arguments["projectID"] as? String, Self.other)
    }

    func testNobodyIsToldSomethingFalse() async throws {
        let (alice, bob) = try await people()
        try await connect(alice)
        todolino.refuses = true
        var r = try await send(bob, write("eins"))
        XCTAssertEqual(r.problemCode, "feedback_unavailable")
        todolino.refuses = false
        todolino.down = true
        r = try await send(bob, write("zwei"))
        XCTAssertEqual(r.problemCode, "feedback_unclear")
        r = try await call(app1, .GET, system, token: alice.token)
        XCTAssertEqual(r.json["unreachable"] as? Bool, true)
        XCTAssertEqual(r.json["ended"] as? Bool, false)
        todolino.down = false
        for bad in ["   ", String(repeating: "x", count: 4001)] {
            r = try await send(bob, write(bad))
            XCTAssertEqual(r.status, .unprocessableEntity)
        }
        XCTAssertEqual(todolino.cards.count, 0)
        // Nothing listens there any more: certainly nothing arrived.
        try await todolino.stop()
        todolino = nil
        r = try await send(bob, write("drei"))
        XCTAssertEqual(r.problemCode, "todolino_unreachable")
    }

    func testEachPersonIsLimited() async throws {
        let (alice, bob) = try await people()
        try await connect(alice)
        for n in 1...10 {
            let r = try await send(bob, write("Nummer \(n)"))
            XCTAssertEqual(r.status, .created)
        }
        var r = try await send(bob, write("zu viel"))
        XCTAssertEqual(r.status, .tooManyRequests)
        XCTAssertNotNil(r.headers.first(name: "Retry-After"))
        r = try await send(alice, write("jemand anderes"))
        XCTAssertEqual(r.status, .created)
        XCTAssertEqual(todolino.cards.count, 11)
    }

    func testAnAssistantSendsOnlyAfterThePersonAgreed() async throws {
        let (alice, bob) = try await people()
        try await connect(alice)
        let tenant = try await scalar("SELECT tenant_id::text AS v FROM memberships WHERE user_id = '\(bob.userID)' LIMIT 1", as: String.self)
        func tool(_ scopes: [String], _ arguments: [String: Any]) async throws -> [String: Any] {
            let made = try await call(app1, .POST, "api/v1/auth/api-tokens", json: ["name": "Test", "scopes": scopes, "tenant_id": tenant], token: bob.token)
            XCTAssertEqual(made.status, .created, "\(made.json)")
            let r = try await call(app1, .POST, "mcp", json: ["jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": ["name": "feedback_send", "arguments": arguments] as [String: Any]],
                                   token: made.json["token"] as? String)
            return r.json["result"] as? [String: Any] ?? [:]
        }
        let message = "Bitte eine Suche nach Betrag."
        for (scopes, arguments) in [(["account.invitation.answer"], ["message": message, "confirm": true]), (["account.feedback.send"], ["message": message]),
                                    (["account.feedback.send"], ["message": message, "confirm": false])] as [([String], [String: Any])] {
            let r = try await tool(scopes, arguments)
            XCTAssertEqual(r["isError"] as? Bool, true)
        }
        XCTAssertEqual(todolino.cards.count, 0)
        let r = try await tool(["account.feedback.send"], ["message": message, "confirm": true])
        XCTAssertEqual(r["isError"] as? Bool, false, "\(r)")
        let card = try XCTUnwrap(todolino.cards.first)
        XCTAssertTrue(card.text.hasPrefix("> \(message)\n\n- Von: Bob Synthetic\n- Seite: KI-Programm\n- Version: "), card.text)
        XCTAssertEqual((r["structuredContent"] as? [String: Any])?["sent"] as? String, card.text)
    }
}
