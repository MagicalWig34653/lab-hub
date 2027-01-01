import Vapor
import HubCore

// Card 02AB965A: routes of the folders. Reading needs `dms.document.read`, changing the tree and the mapping `dms.folder.manage`, filing a document `dms.document.update` (document routes).

extension DMSModule {
    func registerFolderRoutes(_ routes: ModuleRoutes) {
        let manage = "dms.folder.manage", read = "dms.document.read"
        @Sendable func json(_ body: some Encodable, _ status: HTTPStatus = .ok) throws -> Response {
            Response(status: status, headers: ["Content-Type": "application/json; charset=utf-8"], body: .init(data: try JSONEncoder().encode(body)))
        }
        @Sendable func object(_ req: Request) throws -> [String: DMSJSON] {
            guard let body = try? req.content.decode([String: DMSJSON].self) else { throw DMSError.invalid("body") }
            return body
        }
        @Sendable func id(_ req: Request, _ name: String) throws -> UUID {
            guard let id = req.parameters.get(name, as: UUID.self) else { throw DMSError.notFound }
            return id
        }
        @Sendable func tenant(_ req: Request) throws -> UUID { try req.requireTenant().tenantID }
        @Sendable func user(_ req: Request) throws -> UUID { try req.requireAuth().user.id }

        routes.on(.GET, "folders", permission: read) { req in try json(try await DMSFolders.list(tenant: try tenant(req), on: try sql(req.db))) }
        routes.on(.POST, "folders", permission: manage) { req in
            try json(try await DMSFolders.create(try object(req), tenant: try tenant(req), actor: try user(req), requestID: req.requestId, on: req.db), .created)
        }
        routes.on(.PATCH, "folders", ":folder", permission: manage) { req in
            try json(try await DMSFolders.update(try id(req, "folder"), try object(req), tenant: try tenant(req), actor: try user(req), requestID: req.requestId, on: req.db))
        }
        routes.on(.DELETE, "folders", ":folder", permission: manage) { req in
            guard let raw: String = req.query["expected_documents"] else { throw DMSError.invalid("expected_documents", "required") }
            guard let expected = Int(raw), expected >= 0 else { throw DMSError.invalid("expected_documents") }
            return try json(try await DMSFolders.delete(try id(req, "folder"), expected: expected, tenant: try tenant(req), actor: try user(req), requestID: req.requestId, on: req.db))
        }

        // automatic folders: everybody's own
        routes.on(.GET, "auto-folders", permission: read) { req in try json(["items": try await DMSAutoFolders.list(tenant: try tenant(req), user: try user(req), on: try sql(req.db))]) }
        routes.on(.POST, "auto-folders", permission: read) { req in try json(try await DMSAutoFolders.create(req), .created) }
        routes.on(.PATCH, "auto-folders", ":folder", permission: read) { req in
            try json(try await DMSAutoFolders.update(try id(req, "folder"), try object(req), tenant: try tenant(req), user: try user(req), requestID: req.requestId, on: req.db))
        }
        routes.on(.DELETE, "auto-folders", ":folder", permission: read) { req in
            try await DMSSavedViews.delete(try id(req, "folder"), tenant: try tenant(req), user: try user(req), requestID: req.requestId, on: req.db)
            return Response(status: .noContent)
        }
        routes.on(.GET, "auto-folders", ":folder", "groups", permission: read) { req in
            try json(try await DMSAutoFolders.groups(try id(req, "folder"), today: req.query["today"], tenant: try tenant(req), user: try user(req), on: req.db))
        }
        routes.on(.GET, "auto-folders", ":folder", "documents", permission: read) { req in
            try json(try await DMSAutoFolders.documents(try id(req, "folder"), group: req.query["group"], today: req.query["today"], page: try HubPageRequest(req), tenant: try tenant(req), user: try user(req), on: req.db))
        }

        // filing what is already there
        routes.on(.GET, "folder-mapping", permission: manage) { req in try json(DMSFolderMappingOut(items: try await DMSFolderMapping.load(tenant: try tenant(req), on: try sql(req.db)))) }
        routes.on(.PUT, "folder-mapping", permission: manage, body: .collect(maxSize: "1mb")) { req in
            try json(try await DMSFolderMapping.save(try DMSFolderMapping.parse(try object(req)), tenant: try tenant(req), actor: try user(req), requestID: req.requestId, on: req.db))
        }
        routes.on(.GET, "folder-mapping", "proposal", permission: manage) { req in try json(try await DMSFolderMapping.proposal(tenant: try tenant(req), on: try sql(req.db))) }
        routes.on(.POST, "folder-mapping", "preview", permission: manage, body: .collect(maxSize: "1mb")) { req in
            let body = try object(req)
            return try json(try await DMSFolderMapping.preview(body.isEmpty ? nil : try DMSFolderMapping.parse(body), tenant: try tenant(req), on: try sql(req.db)))
        }
        routes.on(.GET, "folder-mapping", "runs", permission: manage) { req in try json(["items": try await DMSFolderMapping.runs(tenant: try tenant(req), on: try sql(req.db))]) }
        routes.on(.POST, "folder-mapping", "runs", permission: manage) { req in
            let body = try object(req)
            if let key = Set(body.keys).subtracting(["expected_documents"]).sorted().first { throw DMSError.invalid(key, "unknown_field") }
            guard let value = body["expected_documents"] else { throw DMSError.invalid("expected_documents", "required") }
            guard case .int(let expected) = value, expected >= 0 else { throw DMSError.invalid("expected_documents") }
            return try json(try await DMSFolderMapping.apply(expected: expected, tenant: try tenant(req), actor: try user(req), requestID: req.requestId, on: req.db), .created)
        }
        routes.on(.POST, "folder-mapping", "runs", ":run", "remove-tags", permission: manage) { req in
            try json(try await DMSFolderMapping.removeTags(try id(req, "run"), tenant: try tenant(req), actor: try user(req), requestID: req.requestId, on: req.db))
        }
        routes.on(.POST, "folder-mapping", "runs", ":run", "undo", permission: manage) { req in
            try json(try await DMSFolderMapping.undo(try id(req, "run"), tenant: try tenant(req), actor: try user(req), requestID: req.requestId, on: req.db))
        }
    }
}
