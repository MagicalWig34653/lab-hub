import AsyncHTTPClient
import Crypto
import Fluent
import Foundation
import NIOCore
import SQLKit
import Vapor

// Card E0C68776: the connection of this installation to the Todolino of whoever runs it. The operator connects it once in the app (OAuth with PKCE);
// Todolino asks which projects. The keys are kept sealed (`SecretBox`), never logged and never shown.

struct CreateFeedbackConnection: AsyncMigration {
    let name = "035_feedback_connection"
    func prepare(on db: any Database) async throws {
        try await run(db, [
            """
            CREATE TABLE feedback_connection (id boolean PRIMARY KEY DEFAULT true CHECK (id), address text, project_id text, project_name text,
              ended boolean NOT NULL DEFAULT false, keys text, keys_expire_at timestamptz, started text, started_at timestamptz)
            """,
            "INSERT INTO feedback_connection DEFAULT VALUES"])
    }
    func revert(on db: any Database) async throws { try await run(db, ["DROP TABLE feedback_connection"]) }
}

struct TodolinoProject: Content, Equatable {
    let id: String
    let name: String
}

/// What went wrong over there. `ended`: Todolino says no, the connection has to be made again. `passing`: it did not happen, later it may.
/// `unclear`: what was asked for may have happened all the same.
enum TodolinoTrouble: Error, Equatable { case ended, passing(String), unclear(String) }

private struct ToolCall<Arguments: Encodable>: Encodable {
    struct Params: Encodable { let name: String; let arguments: Arguments }
    var jsonrpc = "2.0", id = 1, method = "tools/call"
    let params: Params
}
private struct ToolReply: Decodable {
    struct Result: Decodable { struct Part: Decodable { let text: String? }; let content: [Part]; let isError: Bool? }
    let result: Result?
}

struct TodolinoConnection: Sendable {
    /// Read projects, add cards, attach files: nothing less lets a card with a picture arrive, and nothing else is asked for.
    static let scopes = "projects:read tasks:write attachments:write"
    static let protocolVersion = "2025-11-25"
    private static let aad = Data("feedback-connection".utf8)

    struct State: Sendable {
        var address: String?
        var project: TodolinoProject?
        var ended: Bool
        var connected: Bool
    }

    private struct Keys: Codable { var client_id, access, refresh: String }
    /// A connection somebody began and Todolino has not sent back yet.
    private struct Started: Codable { var address, client_id, verifier, redirect, state: String }

    let box: SecretBox?
    let policy: NetworkTargetPolicy
    let resolver: NetworkTarget.Resolver

    // MARK: what is kept

    func state(on db: any SQLDatabase) async throws -> State {
        guard let row = try await db.raw("SELECT address, project_id, project_name, ended, keys IS NOT NULL AS connected FROM feedback_connection").first() else {
            return State(ended: false, connected: false)
        }
        var project: TodolinoProject?
        if let id = try row.decode(column: "project_id", as: String?.self) { project = .init(id: id, name: try row.decode(column: "project_name", as: String?.self) ?? "") }
        return State(address: try row.decode(column: "address", as: String?.self), project: project,
                     ended: try row.decode(column: "ended", as: Bool.self), connected: try row.decode(column: "connected", as: Bool.self))
    }

    func choose(_ project: TodolinoProject?, on db: any SQLDatabase) async throws {
        try await db.raw("UPDATE feedback_connection SET project_id = \(bind: project?.id), project_name = \(bind: project?.name)").run()
    }

    func disconnect(on db: any SQLDatabase) async throws {
        try await db.raw("""
            UPDATE feedback_connection SET address = NULL, project_id = NULL, project_name = NULL, ended = false, keys = NULL, keys_expire_at = NULL,
              started = NULL, started_at = NULL
            """).run()
    }

    private func seal(_ value: some Encodable) throws -> String {
        guard let box else { throw HubError.invalid("address", "secret_key_missing") }
        return try box.seal(String(decoding: try JSONEncoder().encode(value), as: UTF8.self), aad: Self.aad)
    }

    private func open<T: Decodable>(_ type: T.Type, _ sealed: String) -> T? {
        guard let text = try? box?.open(sealed, aad: Self.aad) else { return nil }
        return try? JSONDecoder().decode(type, from: Data(text.utf8))
    }

    // MARK: connecting

    /// https only (`WEBHOOK_ALLOW_INTERNAL_TARGETS=true` also allows plain http, for tests). Returned without a slash at the end.
    func checkedAddress(_ raw: String) throws -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while text.hasSuffix("/") { text.removeLast() }
        guard !text.isEmpty else { throw HubError.invalid("address", "required") }
        guard text.utf8.count <= 200, let parts = URLComponents(string: text), parts.path.isEmpty, parts.query == nil else { throw HubError.invalid("address") }
        do {
            let target = try WebhookTarget.validate(text, policy: policy)
            guard !target.isPlain || policy.scope == .everything else { throw WebhookTarget.httpsRequired }
            return target.url
        } catch let error as NetworkTargetError {
            throw HubError.invalid("address", error.code)
        } catch let error as HubError {
            throw HubError.invalid("address", error.errors.first?.code ?? "invalid")
        }
    }

    /// Registers at Todolino and returns where the operator agrees.
    func begin(address raw: String, origin: String, on db: any SQLDatabase) async throws -> String {
        let address = try checkedAddress(raw)
        // Before anything is asked over there.
        guard box != nil else { throw HubError.invalid("address", "secret_key_missing") }
        let redirect = origin + "/settings/feedback"
        let host = URLComponents(string: origin)?.host ?? ""
        struct Registration: Encodable { let client_name: String; let redirect_uris: [String] }
        struct Registered: Decodable { let client_id: String }
        var request = HTTPClientRequest(url: "")
        request.method = .POST
        request.headers = ["Content-Type": "application/json", "Accept": "application/json"]
        request.body = .bytes(ByteBuffer(data: try JSONEncoder().encode(Registration(client_name: "LAB hub (\(host))", redirect_uris: [redirect]))))
        guard let answer = try? await send(request, address + "/oauth/register"), (200..<300).contains(answer.status),
              let registered = try? JSONDecoder().decode(Registered.self, from: Data(buffer: answer.body)) else {
            throw HubError.invalid("address", "no_todolino")
        }
        let started = Started(address: address, client_id: registered.client_id, verifier: AuthSecrets.token(), redirect: redirect, state: AuthSecrets.token())
        let sealed = try seal(started)
        try await db.raw("UPDATE feedback_connection SET started = \(bind: sealed), started_at = now()").run()
        return address + "/oauth/authorize?" + Self.form([
            ("response_type", "code"), ("client_id", started.client_id), ("redirect_uri", redirect), ("scope", Self.scopes), ("state", started.state),
            ("resource", address + "/mcp"), ("code_challenge", Data(SHA256.hash(data: Data(started.verifier.utf8))).base64URL), ("code_challenge_method", "S256")])
    }

    /// The operator came back from Todolino. Only who began knows the state; it works once and for ten minutes.
    func finish(code: String, state: String, on db: any Database) async throws {
        let sealed = try await sql(db).raw("SELECT started FROM feedback_connection WHERE started_at > now() - interval '10 minutes'").first()?
            .decode(column: "started", as: String?.self)
        guard let sealed = sealed ?? nil, let started = open(Started.self, sealed), !code.isEmpty, AuthSecrets.equal(started.state, state),
              try await sql(db).raw("UPDATE feedback_connection SET started = NULL, started_at = NULL WHERE started = \(bind: sealed) RETURNING id").first() != nil else {
            throw HubError(.conflict, "todolino_refused")
        }
        let (keys, lifetime) = try await keys(address: started.address, client: started.client_id, [
            ("grant_type", "authorization_code"), ("code", code), ("redirect_uri", started.redirect), ("code_verifier", started.verifier)])
        let before = try await self.state(on: try sql(db)).project
        let kept = try seal(keys)
        try await sql(db).raw("""
            UPDATE feedback_connection SET address = \(bind: started.address), project_id = NULL, project_name = NULL, ended = false,
              keys = \(bind: kept), keys_expire_at = now() + make_interval(secs => \(bind: lifetime)::int)
            """).run()
        // The one Todolino offers, or the one chosen before; otherwise the operator chooses.
        // Without an answer the connection stands and the page asks for the project.
        guard let list = try? await projects(on: db) else { return }
        try await choose(list.count == 1 ? list[0] : list.first { $0.id == before?.id }, on: try sql(db))
    }

    private func keys(address: String, client: String, _ fields: [(String, String)]) async throws -> (Keys, Int) {
        struct Tokens: Decodable { let access_token, refresh_token: String; let expires_in: Int }
        var request = HTTPClientRequest(url: "")
        request.method = .POST
        request.headers = ["Content-Type": "application/x-www-form-urlencoded", "Accept": "application/json"]
        request.body = .bytes(ByteBuffer(string: Self.form(fields + [("client_id", client), ("resource", address + "/mcp")])))
        let answer = try await answer(request, address + "/oauth/token", doubt: false)
        guard let tokens = try? JSONDecoder().decode(Tokens.self, from: Data(buffer: answer)) else { throw TodolinoTrouble.passing("token_answer") }
        return (Keys(client_id: client, access: tokens.access_token, refresh: tokens.refresh_token), max(0, min(tokens.expires_in, 30 * 24 * 3600)))
    }

    /// A key that works, renewed when it is about to run out. The row stays locked meanwhile: a refresh key is good for one renewal, also with
    /// several instances.
    private func access(on db: any Database) async throws -> (address: String, key: String) {
        try await inTransaction(db) { s in
            guard let row = try await s.raw("""
                SELECT address, keys, ended, coalesce(keys_expire_at <= now() + interval '60 seconds', true) AS stale FROM feedback_connection FOR UPDATE
                """).first(), let address = try row.decode(column: "address", as: String?.self),
                let sealed = try row.decode(column: "keys", as: String?.self), !(try row.decode(column: "ended", as: Bool.self)),
                let kept = open(Keys.self, sealed) else { throw TodolinoTrouble.ended }
            guard try row.decode(column: "stale", as: Bool.self) else { return (address, kept.access) }
            let (new, lifetime) = try await keys(address: address, client: kept.client_id, [("grant_type", "refresh_token"), ("refresh_token", kept.refresh)])
            let renewed = try seal(new)
            try await s.raw("UPDATE feedback_connection SET keys = \(bind: renewed), keys_expire_at = now() + make_interval(secs => \(bind: lifetime)::int)").run()
            return (address, new.access)
        }
    }

    // MARK: talking to Todolino

    private func send(_ request: HTTPClientRequest, _ url: String) async throws -> (status: Int, body: ByteBuffer) {
        // The stored address is checked again before every request: the switch or the DNS answer may have changed.
        try await OutboundHTTP.send(request, to: try WebhookTarget.validate(url, policy: policy), policy: policy, resolver: resolver, maxAnswer: 4 * 1024 * 1024)
    }

    /// The body of a good answer. `doubt`: the request changes something, so silence does not mean that nothing happened.
    private func answer(_ request: HTTPClientRequest, _ url: String, doubt: Bool) async throws -> ByteBuffer {
        let result: (status: Int, body: ByteBuffer)
        do { result = try await send(request, url) } catch is CancellationError { throw CancellationError() } catch {
            throw doubt && !OutboundHTTP.neverArrived(error) ? TodolinoTrouble.unclear("no_answer") : .passing("unreachable")
        }
        switch result.status {
        case 200..<300: return result.body
        case 401, 403: throw TodolinoTrouble.ended
        case 400 where url.hasSuffix("/oauth/token"): throw TodolinoTrouble.ended
        case 500...: throw doubt ? TodolinoTrouble.unclear("status_\(result.status)") : .passing("status_\(result.status)")
        default: throw TodolinoTrouble.passing("status_\(result.status)")
        }
    }

    /// One tool of Todolino's MCP interface. Ended keys are noted, so that the operator sees it and nobody is offered a dead end.
    private func call<T: Decodable>(_ tool: String, _ arguments: some Encodable & Sendable, as type: T.Type, doubt: Bool, on db: any Database) async throws -> T {
        do {
            let (address, key) = try await access(on: db)
            var request = HTTPClientRequest(url: "")
            request.method = .POST
            request.headers = ["Content-Type": "application/json", "Accept": "application/json, text/event-stream", "Authorization": "Bearer \(key)",
                               "MCP-Protocol-Version": Self.protocolVersion]
            request.body = .bytes(ByteBuffer(data: try JSONEncoder().encode(ToolCall(params: .init(name: tool, arguments: arguments)))))
            let body = try await answer(request, address + "/mcp", doubt: doubt)
            guard let reply = try? JSONDecoder().decode(ToolReply.self, from: Data(buffer: body)) else { throw doubt ? TodolinoTrouble.unclear("answer") : .passing("answer") }
            let text = reply.result?.content.first?.text ?? ""
            guard let result = reply.result, result.isError != true else {
                // Only a short code reaches the log, never a sentence of the other side.
                throw TodolinoTrouble.passing(AuditValue.isSafeToken(text) ? "\(tool):\(text)" : tool)
            }
            guard let value = try? JSONDecoder().decode(type, from: Data(text.utf8)) else { throw doubt ? TodolinoTrouble.unclear("answer") : .passing("answer") }
            return value
        } catch TodolinoTrouble.ended {
            try await sql(db).raw("UPDATE feedback_connection SET ended = true WHERE keys IS NOT NULL").run()
            throw TodolinoTrouble.ended
        }
    }

    private struct Nothing: Encodable {}

    func projects(on db: any Database) async throws -> [TodolinoProject] {
        try await call("list_projects", Nothing(), as: [TodolinoProject].self, doubt: false, on: db)
    }

    /// Returns the id of the card.
    func addCard(project: String, title: String, description: String, on db: any Database) async throws -> String {
        struct Card: Encodable { let projectID, title, description: String }
        struct Made: Decodable { let id: String }
        return try await call("create_task", Card(projectID: project, title: title, description: description), as: Made.self, doubt: true, on: db).id
    }

    /// Attaches a PNG as material of the card. A failure leaves nothing visible on it: Todolino shows a file only after the last step.
    func attach(_ png: Data, to card: String, on db: any Database) async throws {
        struct Begin: Encodable { let taskID, filename, role, mediaType: String; let size: Int; let checksum: String }
        struct Upload: Decodable { let attachmentID, uploadURL, token: String }
        struct Complete: Encodable { let attachmentID: String }
        struct Done: Decodable {}
        let upload = try await call("begin_task_upload", Begin(taskID: card, filename: "rueckmeldung.png", role: "reference", mediaType: "image/png", size: png.count,
                                                              checksum: SHA256.hash(data: png).hexString), as: Upload.self, doubt: false, on: db)
        // Only the path counts: the file goes to the address the operator connected, wherever the answer points to.
        guard let address = try await state(on: try sql(db)).address, let path = URLComponents(string: upload.uploadURL)?.percentEncodedPath, path.hasPrefix("/") else {
            throw TodolinoTrouble.passing("upload_address")
        }
        var request = HTTPClientRequest(url: "")
        request.method = .PUT
        request.headers = ["Content-Type": "image/png", "Authorization": "Bearer \(upload.token)"]
        request.body = .bytes(ByteBuffer(data: png))
        do { _ = try await answer(request, address + path, doubt: false) } catch TodolinoTrouble.ended { throw TodolinoTrouble.passing("upload_refused") }
        _ = try await call("complete_task_upload", Complete(attachmentID: upload.attachmentID), as: Done.self, doubt: false, on: db)
    }

    static func form(_ fields: [(String, String)]) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return fields.map { "\($0)=\($1.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")" }.joined(separator: "&")
    }
}
