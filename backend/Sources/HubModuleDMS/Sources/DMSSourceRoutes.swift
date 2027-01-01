import Vapor
import Fluent
import SQLKit
import HubCore

// WP-D4: Routen der Quellen-Verwaltung und der Share-/Scan-API. Vertrag: contracts/openapi.yaml.

private func jsonBody(_ req: Request) throws -> [String: Any] {
    guard let buffer = req.body.data, let object = StrictJSON.object(Data(buffer: buffer)) else { throw DMSError.invalid("body") }
    return object
}

private func sourceID(_ req: Request) throws -> UUID {
    guard let id = req.parameters.get("source", as: UUID.self) else { throw DMSError.notFound }
    return id
}

/// Where and who a mail source logs in, in either form of its configuration.
private struct MailServer: Decodable, Sendable { let host: String; let port: Int; let username: String; var mailbox: String? }

private struct MailLog: Encodable, Sendable { let entries: [MailLogEntry] }

private struct MailPreview: Encodable, Sendable { var ok: Bool; var mails: [DMSMailboxPoll.PreviewMail]?; var error: String? }

private struct MailLogEntry: Encodable, Sendable {
    let folder: String, subject: String?, sender: String?, at: String
    let pdfs: Int, images: Int, mail_pdf: Bool, error: String?
}

/// Server and password of a request that looks into a mailbox: as typed, or the stored password of the source for exactly its server and user.
private func mailLogin(_ body: inout [String: Any], tenant: UUID, box: SecretBox?, on s: any SQLDatabase) async throws -> (server: MailServer, password: String, source: DMSSourceRow?) {
    let given = body.removeValue(forKey: "password"), sourceID = body.removeValue(forKey: "source")
    for key in body.keys where !["host", "port", "username"].contains(key) { throw DMSError.invalid(key, "unknown") }
    let config = try JSONDecoder().decode(MailServer.self, from: try DMSSources.validate(kind: .mail, config: body))
    var stored: DMSSourceRow?
    if let sourceID {
        guard let text = sourceID as? String, let id = UUID(uuidString: text), let row = try await DMSSources.row(id, tenant: tenant, on: s), row.kind == .mail else { throw DMSError.notFound }
        stored = row
    }
    if let given {
        guard let text = given as? String, !text.isEmpty, text.utf8.count <= 512 else { throw DMSError.invalid("password") }
        return (config, text, stored)
    }
    guard let stored, let sealed = stored.secretEnc else { throw DMSError.invalid("password", "required") }
    let own = try stored.decode(MailServer.self)
    guard own.host == config.host, own.port == config.port, own.username == config.username else { throw DMSError.invalid("password", "required") }
    guard let box else { throw DMSError.invalid("password", "secret_key_missing") }
    do { return (config, try box.open(sealed, tenant: tenant, source: stored.id), stored) } catch { throw DMSError.invalid("password", "secret_unreadable") }
}

private struct MailFolderList: Encodable, Sendable { var ok: Bool; var folders: [MailFolder]?; var colors: Bool?; var error: String? }

extension DMSModule {
    func registerSourceRoutes(_ routes: ModuleRoutes, module: DMSModule) {
        let box = module.secretBox
        routes.on(.GET, "sources", permission: "dms.source.read") { req in
            try dmsJSON(["items": try await DMSSources.list(tenant: try req.requireTenant().tenantID, on: try sql(req.db))])
        }
        routes.on(.POST, "sources", permission: "dms.source.manage") { req in
            try dmsJSON(try await DMSSources.create(try jsonBody(req), tenant: try req.requireTenant().tenantID, actor: try req.requireAuth().user.id, requestID: req.requestId, box: box, on: req.db), status: .created)
        }
        routes.on(.GET, "sources", ":source", permission: "dms.source.read") { req in
            guard let out = try await DMSSources.load(try sourceID(req), tenant: try req.requireTenant().tenantID, on: try sql(req.db)) else { throw DMSError.notFound }
            return try dmsJSON(out)
        }
        routes.on(.PATCH, "sources", ":source", permission: "dms.source.manage") { req in
            try dmsJSON(try await DMSSources.update(try sourceID(req), body: try jsonBody(req), tenant: try req.requireTenant().tenantID, actor: try req.requireAuth().user.id,
                                                 requestID: req.requestId, box: box, on: req.db))
        }
        routes.on(.DELETE, "sources", ":source", permission: "dms.source.manage") { req in
            try await DMSSources.delete(try sourceID(req), tenant: try req.requireTenant().tenantID, actor: try req.requireAuth().user.id, requestID: req.requestId, on: req.db)
            return Response(status: .noContent)
        }
        routes.on(.POST, "sources", ":source", "run", permission: "dms.source.manage") { req in
            try dmsJSON(try await DMSSources.runNow(try sourceID(req), tenant: try req.requireTenant().tenantID, actor: try req.requireAuth().user.id, requestID: req.requestId, on: req.db), status: .accepted)
        }
        // Verbindungstest (nur Mail): Anmeldung und Postfach, keine Verarbeitung. Antwort nur mit Fehlercode, nie mit Servertext.
        routes.on(.POST, "sources", ":source", "test", permission: "dms.source.manage") { req in
            let tenant = try req.requireTenant().tenantID
            let s = try sql(req.db)
            guard let source = try await DMSSources.row(try sourceID(req), tenant: tenant, on: s) else { throw DMSError.notFound }
            guard source.kind == .mail else { throw HubError(.conflict, "conflict", detail: "test_not_supported") }
            let config = try source.decode(MailServer.self)
            // A mailbox with folders has no filters of its own: the test counts what is unread in the inbox.
            let legacy = MailboxConfig.of(source.configJSON) == nil ? try source.decode(MailSourceConfig.self) : nil
            let imap = IMAPOptions.forRequest()
            var result: [String: DMSFieldValue] = [:]
            do {
                guard let box else { throw IMAPError(code: "secret_key_missing") }
                guard let sealed = source.secretEnc else { throw IMAPError(code: "secret_missing") }
                let password: String
                do { password = try box.open(sealed, tenant: tenant, source: source.id) } catch { throw IMAPError(code: "secret_unreadable") }
                guard DMSSources.hostAllowed(config.host) else { throw IMAPError.hostNotAllowed }
                let unseen: Int = try await IMAPClient.withSession(host: config.host, port: config.port, user: config.username, password: password, options: imap) { session in
                    try await session.select(legacy?.mailbox ?? "INBOX")
                    return try await session.searchUnseen(from: legacy?.sender_contains, subject: legacy?.subject_contains).count
                }
                result = ["ok": .bool(true), "unseen": .int(Int64(unseen))]
            } catch let e as IMAPError {
                result = ["ok": .bool(false), "error": .string(e.code)]
            } catch {
                result = ["ok": .bool(false), "error": .string("test_failed")]
            }
            try await AuditLog.record(AuditEvent(action: "dms.source.tested", actor: try req.requireAuth().user.id, tenant: tenant, subjectType: "dms.source", subjectID: source.id.uuidString,
                                                 meta: ["ok": .number(result["ok"] == .bool(true) ? 1 : 0)], requestID: req.requestId), on: s)
            return try dmsJSON(result)
        }

        // Folders of the mail server for the rule in the form, before a new source is saved. The stored password only goes to the stored connection.
        routes.on(.POST, "sources", "mail-folders", permission: "dms.source.manage") { req in
            let tenant = try req.requireTenant().tenantID
            let s = try sql(req.db)
            var body = try jsonBody(req)
            let (config, password, stored) = try await mailLogin(&body, tenant: tenant, box: box, on: s)
            let imap = IMAPOptions.forRequest()
            var result = MailFolderList(ok: false)
            do {
                result = try await IMAPClient.withSession(host: config.host, port: config.port, user: config.username, password: password, options: imap) { session in
                    let folders = try await session.folders()
                    try await session.select("INBOX")
                    return MailFolderList(ok: true, folders: folders, colors: session.keepsKeywords)
                }
            } catch let e as IMAPError { result.error = e.code } catch { result.error = "test_failed" }
            try await AuditLog.record(AuditEvent(action: "dms.source.folders_listed", actor: try req.requireAuth().user.id, tenant: tenant, subjectType: "dms.source", subjectID: stored?.id.uuidString ?? "new",
                                                 meta: ["ok": .number(result.ok ? 1 : 0)], requestID: req.requestId), on: s)
            return try dmsJSON(result)
        }

        // Card 96C2AA27: what the settings of one folder would do with its newest mails, before saving. Read only, never older than the boundary.
        routes.on(.POST, "sources", "mail-preview", permission: "dms.source.manage") { req in
            let tenant = try req.requireTenant().tenantID
            let s = try sql(req.db)
            var body = try jsonBody(req)
            let folder = try MailboxConfig.folder(body.removeValue(forKey: "folder"), "folder")
            let (config, password, stored) = try await mailLogin(&body, tenant: tenant, box: box, on: s)
            var result = MailPreview(ok: false)
            do {
                result = try await IMAPClient.withSession(host: config.host, port: config.port, user: config.username, password: password, options: IMAPOptions.forRequest()) { session in
                    MailPreview(ok: true, mails: try await DMSMailboxPoll.preview(folder, session))
                }
            } catch let e as IMAPError { result.error = e.code } catch { result.error = "test_failed" }
            try await AuditLog.record(AuditEvent(action: "dms.source.mail_previewed", actor: try req.requireAuth().user.id, tenant: tenant, subjectType: "dms.source", subjectID: stored?.id.uuidString ?? "new",
                                                 meta: ["ok": .number(result.ok ? 1 : 0)], requestID: req.requestId), on: s)
            return try dmsJSON(result)
        }

        // Card 96C2AA27: what came in last, and what waits because it failed. Subjects and senders, so only for those who manage sources.
        routes.on(.GET, "sources", ":source", "mail-log", permission: "dms.source.manage") { req in
            let tenant = try req.requireTenant().tenantID
            let s = try sql(req.db)
            let id = try sourceID(req)
            guard try await DMSSources.row(id, tenant: tenant, on: s) != nil else { throw DMSError.notFound }
            let rows = try await s.raw("""
                SELECT folder, subject, sender, created_at, pdfs, images, mail_pdf, error FROM dms_mail_log
                WHERE tenant_id = \(bind: tenant) AND source_id = \(bind: id) ORDER BY (error IS NOT NULL) DESC, created_at DESC, uid DESC LIMIT 20
                """).all()
            return try dmsJSON(MailLog(entries: try rows.map { r in
                MailLogEntry(folder: try r.decode(column: "folder", as: String.self), subject: try r.decode(column: "subject", as: String?.self), sender: try r.decode(column: "sender", as: String?.self),
                             at: ISO8601DateFormatter().string(from: try r.decode(column: "created_at", as: Date.self)), pdfs: try r.decode(column: "pdfs", as: Int.self),
                             images: try r.decode(column: "images", as: Int.self), mail_pdf: try r.decode(column: "mail_pdf", as: Bool.self), error: try r.decode(column: "error", as: String?.self))
            }))
        }

        // Share-/Scan-API: wie der Upload, aber mit persönlichem API-Token (Scope dms.upload) statt Sitzung; Idempotency-Key optional.
        routes.onToken(.POST, "share", scope: "dms.upload", permission: "dms.document.create", body: .stream) { req in
            guard let tokenID = req.storage[ApiTokenIDKey.self] else { throw HubError(.unauthorized, "unauthorized") }
            return try await DMSUpload.handle(req, module: module, shareToken: tokenID)
        }
    }
}
