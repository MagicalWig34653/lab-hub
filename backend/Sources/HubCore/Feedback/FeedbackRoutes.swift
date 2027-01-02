import Fluent
import SQLKit
import Vapor

extension Application {
    private struct FeedbackSecretBoxKey: StorageKey { typealias Value = SecretBox }
    var feedbackSecretBox: SecretBox? {
        get { storage[FeedbackSecretBoxKey.self] }
        set { storage[FeedbackSecretBoxKey.self] = newValue }
    }
}

/// The keys to Todolino and the receipts are sealed with `SECRET_KEY`; without one nothing can be connected.
public func configureFeedback(_ app: Application, environment: [String: String]) {
    app.feedbackSecretBox = SecretBox.fromEnvironment(environment, info: "labhub-feedback")
}

private struct Preview: Content { let ready: Bool; let basic: [FeedbackLine]; let device: [FeedbackLine] }
private struct Message: Content { var message, page: String; var width, height: Int; var theme: String; var device: Bool }
private struct Receipt: Content { let receipt: String }

private struct Status: Content {
    let connected: Bool
    let address: String?
    let project: TodolinoProject?
    let projects: [TodolinoProject]
    let ended: Bool
    let unreachable: Bool
}

/// `/api/v1/feedback` for everybody signed in, `/api/v1/system/feedback` for the instance operator only.
public func registerFeedbackRoutes(_ app: Application) {
    let person = app.grouped("api", "v1", "feedback").grouped(SessionMiddleware(), RequireSession())
    person.get { req async throws -> Preview in
        let feedback = Feedback(req.application)
        let lines = try feedback.context(name: try req.requireAuth().user.displayName, agent: req.headers.first(name: .userAgent) ?? "",
                                         screen: try req.query.decode(FeedbackScreen.self))
        return Preview(ready: try await feedback.ready(on: try sql(req.db)), basic: lines.basic, device: lines.device)
    }
    person.post { req async throws -> Response in
        let input = try req.content.decode(Message.self), me = try req.requireAuth().user
        let receipt = try await Feedback(req.application).send(
            input.message, name: me.displayName, agent: req.headers.first(name: .userAgent) ?? "",
            screen: FeedbackScreen(page: input.page, width: input.width, height: input.height, theme: input.theme),
            withDevice: input.device, user: me.id, on: req.db)
        return try await Receipt(receipt: receipt).encodeResponse(status: .created, for: req)
    }
    person.on(.PUT, "image", body: .collect(maxSize: ByteCount(value: PNGImage.maxBytes))) { req async throws -> HTTPStatus in
        guard let receipt = req.headers.first(name: "X-Feedback-Receipt"), let body = req.body.data else { throw HubError.invalid("receipt", "required") }
        try await Feedback(req.application).attach(Data(buffer: body), receipt: receipt, user: try req.requireAuth().user.id, on: req.db)
        return .noContent
    }

    let system = app.grouped("api", "v1", "system", "feedback").grouped(SessionMiddleware(), RequireSession(operator: true))
    @Sendable func record(_ action: String, _ req: Request) async throws {
        try await AuditLog.record(AuditEvent(action: action, actor: try req.requireAuth().user.id, subjectType: "feedback", requestID: req.requestId), on: try sql(req.db))
    }
    @Sendable func status(_ req: Request) async throws -> Status {
        let feedback = Feedback(req.application)
        var list: [TodolinoProject] = [], unreachable = false
        if try await feedback.connection.state(on: try sql(req.db)).connected {
            do { list = try await feedback.connection.projects(on: req.db) } catch TodolinoTrouble.ended {} catch let trouble as TodolinoTrouble {
                if case .passing(let cause) = trouble { feedback.note(cause) }
                unreachable = true
            }
        }
        // Read after asking: asking may have shown that the connection ended.
        let state = try await feedback.connection.state(on: try sql(req.db))
        return Status(connected: state.connected, address: state.address, project: state.project, projects: list, ended: state.ended, unreachable: unreachable)
    }
    system.get { req async throws -> Status in try await status(req) }
    system.post("connect") { req async throws -> [String: String] in
        struct Input: Content { var address: String }
        guard let origin = req.application.authSettings?.origin else { throw HubError(.serviceUnavailable, "service_unavailable") }
        let url = try await Feedback(req.application).connection.begin(address: try req.content.decode(Input.self).address, origin: origin, on: try sql(req.db))
        return ["url": url]
    }
    system.post("finish") { req async throws -> Status in
        struct Input: Content { var code, state: String }
        let input = try req.content.decode(Input.self)
        do { try await Feedback(req.application).connection.finish(code: input.code, state: input.state, on: req.db) } catch is TodolinoTrouble {
            throw HubError(.conflict, "todolino_refused")
        }
        try await record("feedback.connect", req)
        return try await status(req)
    }
    system.put("project") { req async throws -> Status in
        struct Input: Content { var id: String }
        let wanted = try req.content.decode(Input.self).id, connection = Feedback(req.application).connection
        let list: [TodolinoProject]
        do { list = try await connection.projects(on: req.db) } catch is TodolinoTrouble { throw HubError(.serviceUnavailable, "todolino_unreachable") }
        // Only what Todolino released for this connection.
        guard let project = list.first(where: { $0.id == wanted }) else { throw HubError.invalid("id") }
        try await connection.choose(project, on: try sql(req.db))
        try await record("feedback.project", req)
        return try await status(req)
    }
    system.delete { req async throws -> HTTPStatus in
        try await Feedback(req.application).connection.disconnect(on: try sql(req.db))
        try await record("feedback.disconnect", req)
        return .noContent
    }
}
