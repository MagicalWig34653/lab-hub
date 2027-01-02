import Vapor
import Fluent
import SQLKit
import HubCore

// Card E6DED770: inbox, filing with history and undo, due dates, seen, PDF password.

private struct DoneBody: Content { let done: Bool }
private struct SeenBody: Content { let ids: [UUID] }
private struct PasswordBody: Content { let password: String }

/// Input errors are 422 with a field, never an echo of what was sent.
private func body<T: Decodable>(_ type: T.Type, _ req: Request) throws -> T {
    do { return try req.content.decode(T.self) }
    catch { throw DMSError.invalid("body", "invalid") }
}

extension DMSModule {
    func registerInboxRoutes(_ routes: ModuleRoutes) {
        let module = self
        routes.on(.GET, "inbox", permission: "dms.document.read") { req in
            let sources = (try? req.require("dms.source.read")) != nil
            return try dmsJSON(try await DMSInbox.list(tenant: try req.requireTenant().tenantID, user: try req.requireAuth().user.id, page: try HubPageRequest(req),
                                                      withSources: sources, on: req.db))
        }
        routes.on(.POST, "inbox", "file", permission: "dms.document.update", body: .collect(maxSize: "1mb")) { req in
            let mayRule = (try? req.require("dms.rule.manage")) != nil
            return try dmsJSON(try await DMSFiling.file(try body([String: DMSJSON].self, req), tenant: try req.requireTenant().tenantID, actor: try req.requireAuth().user.id,
                                                       mayRule: mayRule, requestID: req.requestId, on: req.db))
        }
        routes.on(.GET, "filings", permission: "dms.document.read") { req in
            try dmsJSON(try await DMSFiling.history(tenant: try req.requireTenant().tenantID, page: try HubPageRequest(req), on: req.db))
        }
        routes.on(.POST, "filings", ":filing", "undo", permission: "dms.document.update") { req in
            guard let id = req.parameters.get("filing", as: UUID.self) else { throw DMSError.notFound }
            return try dmsJSON(try await DMSFiling.undo(id, tenant: try req.requireTenant().tenantID, actor: try req.requireAuth().user.id, requestID: req.requestId, on: req.db))
        }
        routes.on(.GET, "due", permission: "dms.document.read") { req in
            let raw: String = req.query["done"] ?? "false"
            guard raw == "true" || raw == "false" else { throw DMSError.invalid("done") }
            return try dmsJSON(try await DMSDue.list(tenant: try req.requireTenant().tenantID, done: raw == "true", page: try HubPageRequest(req), on: req.db))
        }
        routes.on(.PUT, "documents", ":document", "done", permission: "dms.document.update") { req in
            try dmsJSON(try await DMSDue.setDone(try dmsDocumentID(req), done: try body(DoneBody.self, req).done, tenant: try req.requireTenant().tenantID,
                                                 actor: try req.requireAuth().user.id, requestID: req.requestId, on: req.db))
        }
        routes.on(.POST, "documents", "seen", permission: "dms.document.read") { req in
            let n = try await DMSDue.seen(try body(SeenBody.self, req).ids, tenant: try req.requireTenant().tenantID, user: try req.requireAuth().user.id, on: try sql(req.db))
            return try dmsJSON(["seen": n])
        }
        routes.on(.POST, "documents", ":document", "processing", "password", permission: "dms.document.update") { req in
            let quota = try await module.limits(req).quotaBytes
            return try dmsJSON(try await DMSUnlock.unlock(try dmsDocumentID(req), password: try body(PasswordBody.self, req).password, tenant: try req.requireTenant().tenantID,
                                                         actor: try req.requireAuth().user.id, quotaBytes: quota, config: try module.objectStore.get(), requestID: req.requestId,
                                                         logger: req.logger, on: req.db))
        }
    }
}
