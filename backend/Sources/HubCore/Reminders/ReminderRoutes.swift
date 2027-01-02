import Vapor
import SQLKit

// Routes of card 46E0D83B. The core permission opens the route; per record type the module's own permission and switch decide as well.
// Contract: contracts/openapi.yaml.

private struct ReminderAccess: Sendable {
    let installed: [ReminderSource]
    /// Sources of active modules the role may read, and of those the ones it may write.
    let readable: [ReminderSource]
    let writable: Set<String>

    init(_ req: Request) async throws {
        let context = try req.requireTenant()
        let registry = req.application.hubModules
        let effective = Set(try await ModuleService.statuses(registry, tenant: context.tenantID, on: try sql(req.db)).filter(\.effective).map(\.key))
        var installed: [ReminderSource] = [], readable: [ReminderSource] = [], writable: Set<String> = []
        for module in registry.modules {
            installed += module.reminderSources
            guard effective.contains(module.key) else { continue }
            let allowed = registry.permissions(of: context.role, module: module.key)
            for source in module.reminderSources where allowed.contains(source.readPermission) {
                readable.append(source)
                if allowed.contains(source.writePermission) { writable.insert(source.type) }
            }
        }
        self.installed = installed; self.readable = readable; self.writable = writable
    }

    func known(_ type: String) throws -> String {
        guard installed.contains(where: { $0.type == type }) else { throw HubError.invalid("record_type", "invalid") }
        return type
    }

    func write(_ type: String) throws -> ReminderSource {
        _ = try known(type)
        guard let source = readable.first(where: { $0.type == type }) else { throw HubError(.notFound, "not_found") }
        guard writable.contains(type) else { throw HubError(.forbidden, "forbidden") }
        return source
    }
}

/// The body as an object with known keys only, so that nothing (like `deadline_on` in an update) is ignored silently.
private func body(_ req: Request, _ allowed: Set<String>) throws -> [String: Any] {
    guard let data = req.body.data, let object = (try? JSONSerialization.jsonObject(with: Data(buffer: data))) as? [String: Any] else {
        throw HubError.invalid("body", "invalid")
    }
    if let unknown = object.keys.filter({ !allowed.contains($0) }).sorted().first { throw HubError.invalid(unknown, "unknown") }
    return object
}

private func text(_ object: [String: Any], _ key: String) throws -> String? {
    guard let value = object[key], !(value is NSNull) else { return nil }
    guard let s = value as? String else { throw HubError.invalid(key, "invalid") }
    return s
}

private func required(_ object: [String: Any], _ key: String) throws -> String {
    guard let s = try text(object, key) else { throw HubError.invalid(key, "required") }
    return s
}

private func uuid(_ s: String, _ field: String) throws -> UUID {
    guard let id = UUID(uuidString: s) else { throw HubError.invalid(field, "invalid") }
    return id
}

private func actor(_ req: Request) throws -> ReminderActor {
    ReminderActor(tenant: try req.requireTenant().tenantID, user: try req.requireAuth().user.id, requestID: req.requestId)
}

private func reminderID(_ req: Request) throws -> UUID {
    guard let id = req.parameters.get("reminder", as: UUID.self) else { throw HubError(.notFound, "not_found") }
    return id
}

private func record(_ req: Request, _ access: ReminderAccess) throws -> (type: String?, id: UUID?) {
    let type: String? = try req.query.get(String?.self, at: "record_type").map { try access.known($0) }
    let id = try req.query.get(String?.self, at: "record_id").map { try uuid($0, "record_id") }
    if id != nil, type == nil { throw HubError.invalid("record_type", "required") }
    return (type, id)
}

package func registerReminderRoutes(_ app: Application) {
    let api = app.grouped("api", "v1").grouped(SessionMiddleware())
    let routes = TenantRouteBuilder(app, api: api)
    let read = "reminder.reminder.read", write = "reminder.reminder.write"

    routes.on(.GET, "reminders", permission: read) { req in
        let access = try await ReminderAccess(req)
        let only = try record(req, access)
        let done = try req.query.get(String?.self, at: "done") == "true"
        return try await Reminders.list(tenant: try req.requireTenant().tenantID, sources: access.readable, recordType: only.type, recordID: only.id, done: done,
                                        today: try req.query.get(String?.self, at: "today"), on: req.db).encodeResponse(for: req)
    }
    routes.on(.POST, "reminders", permission: write) { req in
        let access = try await ReminderAccess(req)
        let object = try body(req, ["record_type", "record_id", "kind", "title", "deadline_on", "remind_on"])
        let source = try access.write(try required(object, "record_type"))
        let draft = ReminderDraft(recordType: source.type, recordID: try uuid(try required(object, "record_id"), "record_id"), kind: try required(object, "kind"),
                                  title: try required(object, "title"), deadline: try text(object, "deadline_on"), remind: try text(object, "remind_on"))
        return try await Reminders.create(draft, source: source, actor: try actor(req), on: req.db).encodeResponse(status: .created, for: req)
    }
    routes.on(.PATCH, "reminders", ":reminder", permission: write) { req in
        let access = try await ReminderAccess(req)
        let id = try reminderID(req)
        let object = try body(req, ["remind_on", "done", "rev"])
        var done: Bool?, rev: Int?
        if let value = object["done"] { guard let b = value as? Bool else { throw HubError.invalid("done", "invalid") }; done = b }
        if let value = object["rev"] { guard let n = value as? Int else { throw HubError.invalid("rev", "invalid") }; rev = n }
        return try await Reminders.update(id, remind: try text(object, "remind_on"), done: done, rev: rev, sources: access.readable,
                                          mayWrite: { access.writable.contains($0.type) }, actor: try actor(req), on: req.db).encodeResponse(for: req)
    }
    routes.on(.DELETE, "reminders", ":reminder", permission: write) { req in
        let access = try await ReminderAccess(req)
        try await Reminders.delete(try reminderID(req), sources: access.readable, mayWrite: { access.writable.contains($0.type) }, actor: try actor(req), on: req.db)
        return Response(status: .noContent)
    }
    routes.on(.GET, "reminders", "suggestions", permission: read) { req in
        let access = try await ReminderAccess(req)
        let only = try record(req, access)
        if let type = only.type, !access.readable.contains(where: { $0.type == type }) { throw HubError(.notFound, "not_found") }
        return try await Reminders.suggestions(tenant: try req.requireTenant().tenantID, sources: access.readable, recordType: only.type, recordID: only.id,
                                               today: try req.query.get(String?.self, at: "today"), on: req.db).encodeResponse(for: req)
    }
    routes.on(.POST, "reminders", "suggestions", "decide", permission: write) { req in
        let access = try await ReminderAccess(req)
        let object = try body(req, ["record_type", "record_id", "key", "decision", "remind_on"])
        let source = try access.write(try required(object, "record_type"))
        let decision = try required(object, "decision")
        guard decision == "accept" || decision == "dismiss" else { throw HubError.invalid("decision", "invalid") }
        let out = try await Reminders.decide(key: try required(object, "key"), recordID: try uuid(try required(object, "record_id"), "record_id"),
                                             accept: decision == "accept", remind: try text(object, "remind_on"), source: source, actor: try actor(req),
                                             today: try req.query.get(String?.self, at: "today"), on: req.db)
        return try await out.encodeResponse(status: decision == "accept" ? .created : .ok, for: req)
    }
}
