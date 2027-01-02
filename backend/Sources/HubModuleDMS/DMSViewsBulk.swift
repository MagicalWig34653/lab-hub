import Vapor
import Fluent
import SQLKit
import HubCore

// WP-PA5 (MODUL-DMS Abschnitt 4, `dms_saved_views`): gespeicherte Ansichten je Nutzer und Mandant sowie Massenbearbeitung.
// - Eine Ansicht ist ein Name und die Filter der Dokumentübersicht als Schlüssel/Wert-Texte (dieselben Schlüssel wie die URL der PWA-Übersicht).
//   Nur die eigenen Ansichten sind sichtbar; fremde gelten als nicht vorhanden (404). Kein Teilen (Spalte `shared` aus dem Entwurf entfällt, Annahme PA5).
// - Massenbearbeitung ruft je Dokument den vorhandenen Einzelweg auf (`DMSDocuments.patch` bzw. `trash` mit `rev`), jeweils in eigener Transaktion:
//   ein Konflikt betrifft nur sein Dokument, Audit und Änderungs-Feed entstehen wie bei der Einzeländerung.

struct CreateDMSSavedViews: AsyncMigration {
    let name = "dms_048_saved_views"
    func prepare(on db: any Database) async throws {
        try await run(db, ["""
            CREATE TABLE dms_saved_views (id uuid PRIMARY KEY, tenant_id uuid NOT NULL REFERENCES tenants (id), user_id uuid NOT NULL REFERENCES users (id),
              name text NOT NULL CHECK (char_length(name) BETWEEN 1 AND 100), filter jsonb NOT NULL CHECK (jsonb_typeof(filter) = 'object'),
              created_at timestamptz NOT NULL DEFAULT now(), updated_at timestamptz NOT NULL DEFAULT now())
            """, "CREATE UNIQUE INDEX dms_saved_views_name ON dms_saved_views (tenant_id, user_id, lower(name))"])
    }
    func revert(on db: any Database) async throws {
        try await run(db, ["DROP TABLE IF EXISTS dms_saved_views"])
    }
}

struct DMSSavedViewOut: Content, Sendable {
    let id: UUID
    let name: String
    let filter: [String: String]
    let created_at: String
    let updated_at: String
}

enum DMSSavedViews {
    /// Filterschlüssel der Dokumentübersicht (PWA-URL, `contracts/openapi.yaml` DmsSavedViewFilter).
    static let filterKeys: Set<String> = ["q", "type", "corr", "tags", "from", "to", "trash", "kind", "min", "max", "cur", "due", "sort", "order", "open", "source", "folder", "subfolders", "tagmode", "state"]

    private static func out(_ r: any SQLRow) throws -> DMSSavedViewOut {
        let filter = try JSONDecoder().decode([String: String].self, from: Data(try r.decode(column: "filter", as: String.self).utf8))
        return DMSSavedViewOut(id: try r.decode(column: "id", as: UUID.self), name: try r.decode(column: "name", as: String.self), filter: filter,
                               created_at: iso(try r.decode(column: "created_at", as: Date.self)), updated_at: iso(try r.decode(column: "updated_at", as: Date.self)))
    }
    private static let columns = "id, name, filter::text AS filter, created_at, updated_at"

    static func list(tenant: UUID, user: UUID, on s: any SQLDatabase) async throws -> [DMSSavedViewOut] {
        try await s.raw("SELECT \(unsafeRaw: columns) FROM dms_saved_views WHERE tenant_id = \(bind: tenant) AND user_id = \(bind: user) ORDER BY lower(name), id").all().map(out)
    }

    static let nameTaken = HubError(.conflict, "view_name_taken", errors: [FieldError(field: "name", code: "taken")])

    static func name(_ value: DMSJSON?) throws -> String {
        guard case .string(let rawName)? = value else { throw DMSError.invalid("name", "required") }
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines).precomposedStringWithCanonicalMapping
        guard !name.isEmpty else { throw DMSError.invalid("name", "required") }
        guard name.count <= 100 else { throw DMSError.invalid("name", "too_long") }
        return name
    }

    static func filterJSON(_ value: DMSJSON?) throws -> String {
        guard case .object(let raw)? = value else { throw DMSError.invalid("filter", "required") }
        var filter: [String: String] = [:]
        for (key, value) in raw {
            guard filterKeys.contains(key) else { throw DMSError.invalid("filter.\(key)", "unknown_field") }
            guard case .string(let text) = value else { throw DMSError.invalid("filter.\(key)", "wrong_type") }
            // The tags are a list of ids; the length only keeps the address of the view usable.
            let most = key == "tags" ? 8_000 : 500
            guard text.count <= most else { throw HubError(.unprocessableEntity, "validation_failed", errors: [FieldError(field: "filter.\(key)", code: "too_long", max: most)]) }
            filter[key] = text
        }
        return String(decoding: try JSONEncoder().encode(filter), as: UTF8.self)
    }

    /// `grouped`: the body may name the subfolders (`group_by`) of an automatic folder (card 02AB965A).
    static func create(_ req: Request, grouped: Bool = false) async throws -> DMSSavedViewOut {
        let tenant = try req.requireTenant().tenantID, user = try req.requireAuth().user.id
        guard let body = try? req.content.decode([String: DMSJSON].self) else { throw DMSError.invalid("body") }
        return try await create(body, grouped: grouped, tenant: tenant, user: user, requestID: req.requestId, on: req.db)
    }

    static func create(_ body: [String: DMSJSON], grouped: Bool, tenant: UUID, user: UUID, requestID: String, on db: any Database) async throws -> DMSSavedViewOut {
        if let unknown = Set(body.keys).subtracting(grouped ? ["name", "filter", "group_by"] : ["name", "filter"]).sorted().first { throw DMSError.invalid(unknown, "unknown_field") }
        let name = try name(body["name"]), json = try filterJSON(body["filter"]), by = try DMSAutoFolders.grouping(body["group_by"])
        let id = UUID()
        return try await dmsTransaction(db) { _, s in
            do {
                try await s.raw("""
                    INSERT INTO dms_saved_views (id, tenant_id, user_id, name, filter, group_by) VALUES (\(bind: id), \(bind: tenant), \(bind: user), \(bind: name), \(bind: json)::jsonb, \(bind: by))
                    """).run()
            } catch let e as any DatabaseError where e.isConstraintFailure {
                throw nameTaken
            }
            try await AuditLog.record(AuditEvent(action: "dms.view.created", actor: user, tenant: tenant, subjectType: "dms.view", subjectID: id.uuidString, requestID: requestID), on: s)
            guard let row = try await s.raw("SELECT \(unsafeRaw: columns) FROM dms_saved_views WHERE id = \(bind: id)").first() else { throw DMSError.notFound }
            return try out(row)
        }
    }

    static func delete(_ id: UUID, tenant: UUID, user: UUID, requestID: String, on db: any Database) async throws {
        try await dmsTransaction(db) { _, s in
            guard try await s.raw("DELETE FROM dms_saved_views WHERE tenant_id = \(bind: tenant) AND user_id = \(bind: user) AND id = \(bind: id) RETURNING id").first() != nil
            else { throw DMSError.notFound }
            try await AuditLog.record(AuditEvent(action: "dms.view.deleted", actor: user, tenant: tenant, subjectType: "dms.view", subjectID: id.uuidString, requestID: requestID), on: s)
        }
    }
}

// MARK: Massenbearbeitung

struct DMSBulkTarget: Decodable, Sendable {
    let id: UUID
    let rev: Int
}

/// `null` bei Typ oder Korrespondent entfernt den Wert, bei `folder_id` legt es die Dokumente in den Eingang; Tags werden hinzugefügt bzw. entfernt (die übrigen bleiben).
struct DMSBulkEdit: Decodable, Sendable {
    var documents: [DMSBulkTarget]
    var document_type_id: UUID?
    var correspondent_id: UUID?
    var folder_id: UUID?
    var add_tag_ids: [UUID]?
    var remove_tag_ids: [UUID]?
    private(set) var present: Set<String> = []

    private enum Keys: String, CodingKey { case documents, document_type_id, kind_id, correspondent_id, folder_id, add_tag_ids, remove_tag_ids }
    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        for key in c.allKeys { present.insert(key.rawValue) }
        documents = try c.decode([DMSBulkTarget].self, forKey: .documents)
        let typeID = try c.decodeIfPresent(UUID.self, forKey: .document_type_id), kindID = try c.decodeIfPresent(UUID.self, forKey: .kind_id)
        if present.contains("kind_id") {
            if present.contains("document_type_id"), typeID != kindID { throw DMSError.invalid("kind_id", "conflicting") }
            present.remove("kind_id"); present.insert("document_type_id")
        }
        document_type_id = kindID ?? typeID
        correspondent_id = try c.decodeIfPresent(UUID.self, forKey: .correspondent_id)
        folder_id = try c.decodeIfPresent(UUID.self, forKey: .folder_id)
        add_tag_ids = try c.decodeIfPresent([UUID].self, forKey: .add_tag_ids)
        remove_tag_ids = try c.decodeIfPresent([UUID].self, forKey: .remove_tag_ids)
    }
}

struct DMSBulkTrash: Decodable, Sendable {
    var documents: [DMSBulkTarget]
    var reason: String?
}

struct DMSBulkResult: Content, Sendable {
    let id: UUID
    /// updated, conflict (rev passt nicht), not_found, trashed, invalid (z. B. zweiter Tag einer exklusiven Gruppe)
    let status: String
    var rev: Int?
    var code: String?
    /// Card 62A39513: the values the change replaced (`folder_id`, `kind_id`, `correspondent_id`, `tag_ids`), so it can be taken back.
    var previous: [String: DMSJSON]?
}

/// One document and the values it gets back (`previous` of a bulk change).
struct DMSBulkRevertTarget: Decodable, Sendable {
    let id: UUID
    let rev: Int
    let previous: [String: DMSJSON]
}
struct DMSBulkRevert: Decodable, Sendable { var documents: [DMSBulkRevertTarget] }

struct DMSBulkOut: Content, Sendable {
    let results: [DMSBulkResult]
    let updated: Int
}

enum DMSBulk {
    /// One block. The user has no upper limit: the web app sends as many blocks as the selection needs and shows the progress.
    static let maxDocuments = 200

    private static func checkTargets(_ documents: [DMSBulkTarget]) throws {
        guard !documents.isEmpty else { throw DMSError.invalid("documents", "required") }
        guard documents.count <= maxDocuments else { throw HubError(.unprocessableEntity, "validation_failed", errors: [FieldError(field: "documents", code: "too_many", max: maxDocuments)]) }
        guard Set(documents.map(\.id)).count == documents.count else { throw DMSError.invalid("documents", "duplicate") }
    }

    /// Fehler eines Einzelwegs als Ergebnis des Dokuments; alles andere bricht ab.
    private static func result(_ id: UUID, _ error: any Error) throws -> DMSBulkResult {
        guard let e = error as? HubError else { throw error }
        switch (e.status, e.code) {
        case (.notFound, _): return DMSBulkResult(id: id, status: "not_found")
        case (.preconditionFailed, _): return DMSBulkResult(id: id, status: "conflict")
        case (.conflict, "conflict"): return DMSBulkResult(id: id, status: "conflict")
        case (.conflict, "document_trashed"): return DMSBulkResult(id: id, status: "trashed")
        case (.conflict, "document_linked"): return DMSBulkResult(id: id, status: "linked")
        case (.unprocessableEntity, _): return DMSBulkResult(id: id, status: "invalid", code: e.errors.first.map { "\($0.field):\($0.code)" } ?? e.code)
        default: throw error
        }
    }

    static func edit(_ body: DMSBulkEdit, tenant: UUID, actor: UUID, requestID: String, on db: any Database) async throws -> DMSBulkOut {
        try checkTargets(body.documents)
        let add = Set(body.add_tag_ids ?? []), remove = Set(body.remove_tag_ids ?? [])
        guard body.present.contains("document_type_id") || body.present.contains("correspondent_id") || body.present.contains("folder_id") || !add.isEmpty || !remove.isEmpty
        else { throw DMSError.invalid("changes", "required") }
        guard add.isDisjoint(with: remove) else { throw DMSError.invalid("remove_tag_ids", "overlaps_add") }
        // Bezüge einmal vorab prüfen: ein unbekannter Bezug ist ein Fehler der Anfrage, nicht eines Dokuments.
        let s = try sql(db)
        if let t = body.document_type_id { try await DMSDocuments.requireRef("dms_document_types", t, tenant: tenant, field: "document_type_id", on: s) }
        if let c = body.correspondent_id, !(try await ContactService.exists(c, tenant: tenant, on: s)) { throw DMSError.invalid("correspondent_id", "unknown") }
        if let f = body.folder_id { try await DMSDocuments.requireRef("dms_folders", f, tenant: tenant, field: "folder_id", on: s) }
        for (field, tags) in [("add_tag_ids", add), ("remove_tag_ids", remove)] where !tags.isEmpty {
            let known = try await s.raw("SELECT count(*)::bigint AS n FROM dms_tags WHERE tenant_id = \(bind: tenant) AND id = ANY(\(bind: Array(tags))::uuid[])").first()?
                .decode(column: "n", as: Int64.self) ?? 0
            guard known == tags.count else { throw DMSError.invalid(field, "unknown") }
        }

        var results: [DMSBulkResult] = []
        for target in body.documents {
            do {
                guard let current = try await DMSDocuments.load(target.id, tenant: tenant, on: s) else { throw DMSError.notFound }
                var previous: [String: DMSJSON] = [:]
                func value(_ id: UUID?) -> DMSJSON { id.map { .string($0.uuidString) } ?? .null }
                if body.present.contains("document_type_id") { previous["kind_id"] = value(current.document_type_id) }
                if body.present.contains("correspondent_id") { previous["correspondent_id"] = value(current.correspondent_id) }
                if body.present.contains("folder_id") { previous["folder_id"] = value(current.folder_id) }
                if !add.isEmpty || !remove.isEmpty { previous["tag_ids"] = .array((current.tag_ids ?? []).map { value($0) }) }
                var patch = DMSDocumentPatch()
                if body.present.contains("document_type_id") { patch.set(document_type_id: body.document_type_id) }
                if body.present.contains("correspondent_id") { patch.set(correspondent_id: body.correspondent_id) }
                if body.present.contains("folder_id") { patch.set(folder_id: body.folder_id) }
                if !add.isEmpty || !remove.isEmpty {
                    patch.set(tag_ids: Array(Set(current.tag_ids ?? []).union(add).subtracting(remove)))
                }
                let out = try await DMSDocuments.patch(target.id, tenant: tenant, actor: actor, requestID: requestID, body: patch, ifMatch: target.rev, on: db)
                results.append(DMSBulkResult(id: target.id, status: "updated", rev: out.rev, previous: previous))
            } catch {
                results.append(try result(target.id, error))
            }
        }
        return DMSBulkOut(results: results, updated: results.filter { $0.status == "updated" }.count)
    }

    /// Takes a bulk change back: each document gets its former values, unless somebody changed it in between (`rev`).
    static func revert(_ body: DMSBulkRevert, tenant: UUID, actor: UUID, requestID: String, on db: any Database) async throws -> DMSBulkOut {
        try checkTargets(body.documents.map { DMSBulkTarget(id: $0.id, rev: $0.rev) })
        func id(_ value: DMSJSON, _ field: String) throws -> UUID? {
            switch value {
            case .null: return nil
            case .string(let raw): if let id = UUID(uuidString: raw) { return id }
            default: break
            }
            throw DMSError.invalid(field)
        }
        var results: [DMSBulkResult] = []
        for target in body.documents {
            var patch = DMSDocumentPatch()
            for (key, value) in target.previous {
                switch key {
                case "kind_id": patch.set(document_type_id: try id(value, key))
                case "correspondent_id": patch.set(correspondent_id: try id(value, key))
                case "folder_id": patch.set(folder_id: try id(value, key))
                case "tag_ids":
                    guard case .array(let tags) = value else { throw DMSError.invalid(key) }
                    patch.set(tag_ids: try tags.compactMap { try id($0, key) })
                default: throw DMSError.invalid("previous.\(key)", "unknown_field")
                }
            }
            do {
                let out = try await DMSDocuments.patch(target.id, tenant: tenant, actor: actor, requestID: requestID, body: patch, ifMatch: target.rev, on: db)
                results.append(DMSBulkResult(id: target.id, status: "updated", rev: out.rev))
            } catch {
                results.append(try result(target.id, error))
            }
        }
        return DMSBulkOut(results: results, updated: results.filter { $0.status == "updated" }.count)
    }

    /// Takes "move to trash" back.
    static func restore(_ body: DMSBulkTrash, tenant: UUID, actor: UUID, requestID: String, on db: any Database) async throws -> DMSBulkOut {
        try checkTargets(body.documents)
        var results: [DMSBulkResult] = []
        for target in body.documents {
            do {
                let out = try await DMSDocuments.restore(target.id, tenant: tenant, actor: actor, requestID: requestID, on: db)
                results.append(DMSBulkResult(id: target.id, status: "updated", rev: out.rev))
            } catch {
                results.append(try result(target.id, error))
            }
        }
        return DMSBulkOut(results: results, updated: results.filter { $0.status == "updated" }.count)
    }

    static func trash(_ body: DMSBulkTrash, tenant: UUID, actor: UUID, requestID: String, on db: any Database) async throws -> DMSBulkOut {
        try checkTargets(body.documents)
        guard let reason = body.reason?.trimmingCharacters(in: .whitespacesAndNewlines), !reason.isEmpty else { throw DMSError.invalid("reason", "required") }
        var results: [DMSBulkResult] = []
        for target in body.documents {
            do {
                let out = try await DMSDocuments.trash(target.id, reason: reason, tenant: tenant, actor: actor, requestID: requestID, ifMatch: target.rev, on: db)
                results.append(DMSBulkResult(id: target.id, status: "updated", rev: out.rev))
            } catch {
                results.append(try result(target.id, error))
            }
        }
        return DMSBulkOut(results: results, updated: results.filter { $0.status == "updated" }.count)
    }
}
