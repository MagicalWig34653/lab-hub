import Vapor
import Fluent
import SQLKit
import HubCore

// Card 02AB965A: the folders of a company. A document lies in at most one folder; without one it lies in the inbox (`folder_id IS NULL`).
// Every change of the tree takes the lock `dms.folders:<tenant>` first, then folder rows, then documents. A single filing takes the folder row, then the document.

struct DMSFolderOut: Content, Sendable {
    let id: UUID
    let name: String
    let parent_id: UUID?
    /// Documents directly in this folder and with all its subfolders, without the trash.
    let documents: Int
    let documents_total: Int
    let created_at: String
    let updated_at: String
}

struct DMSFolderList: Content, Sendable {
    let items: [DMSFolderOut]
    /// Documents without a folder, without the trash.
    let inbox: Int
}

struct DMSFolderDeleted: Content, Sendable { let folders: Int; let documents: Int }

/// Where to look: the inbox or a folder, on request with everything below it.
enum DMSFolderFilter: Sendable, Equatable {
    case inbox
    case folder(UUID, subfolders: Bool)

    /// `folder_id=<id>|inbox`, `subfolders=true|false`.
    static func parse(_ raw: String?, subfolders: String?) throws -> DMSFolderFilter? {
        guard subfolders == nil || subfolders == "true" || subfolders == "false" else { throw DMSError.invalid("subfolders") }
        guard let raw else { return nil }
        if raw == "inbox" { return .inbox }
        guard let id = UUID(uuidString: raw) else { throw DMSError.invalid("folder_id") }
        return .folder(id, subfolders: subfolders == "true")
    }

    /// Condition on `d` = dms_documents.
    var condition: SQLQueryString {
        switch self {
        case .inbox: return " AND d.folder_id IS NULL"
        case .folder(let id, false): return " AND d.folder_id = \(bind: id)"
        case .folder(let id, true): return " AND d.folder_id IN (SELECT id FROM dms_folders WHERE tenant_id = d.tenant_id AND id = ANY(\(DMSFolders.branch(id))))"
        }
    }
}

enum DMSFolders {
    static let maxDepth = 10, pathSeparator = " / "

    /// The folder and everything below it as an array of ids; `UNION` ends even if the tree were broken.
    static func branch(_ id: UUID) -> SQLQueryString {
        "ARRAY(WITH RECURSIVE b AS (SELECT \(bind: id)::uuid AS id UNION SELECT c.id FROM dms_folders c JOIN b ON c.parent_id = b.id) SELECT id FROM b)"
    }

    struct Row: Sendable { let id: UUID; let name: String; let parent: UUID?; let documents: Int; let created: Date; let updated: Date }

    /// Folders in reading order: by name, children right after their parent.
    struct Tree: Sendable {
        private(set) var ordered: [Row] = []
        private(set) var paths: [UUID: [String]] = [:]
        private(set) var totals: [UUID: Int] = [:]
        private var children: [UUID?: [Row]] = [:]

        init(_ rows: [Row]) {
            children = Dictionary(grouping: rows, by: \.parent)
            _ = walk(nil, path: [])
        }
        private mutating func walk(_ parent: UUID?, path: [String]) -> Int {
            var sum = 0
            for row in children[parent] ?? [] {
                ordered.append(row); paths[row.id] = path + [row.name]
                let total = row.documents + walk(row.id, path: path + [row.name])
                totals[row.id] = total; sum += total
            }
            return sum
        }
        func depth(_ id: UUID) -> Int { paths[id]?.count ?? 0 }
        /// Levels of the branch starting at `id` (the folder itself counts).
        func height(_ id: UUID) -> Int { 1 + ((children[id] ?? []).map { height($0.id) }.max() ?? 0) }
        func contains(_ id: UUID, in root: UUID) -> Bool { id == root || (children[root] ?? []).contains { contains(id, in: $0.id) } }
        func path(_ id: UUID) -> String { (paths[id] ?? []).joined(separator: pathSeparator) }
    }

    static func lock(tenant: UUID, on s: any SQLDatabase) async throws {
        try await s.raw("SELECT pg_advisory_xact_lock(hashtextextended(\(bind: "dms.folders:" + tenant.uuidString.lowercased()), 0))").run()
    }

    static func tree(tenant: UUID, on s: any SQLDatabase) async throws -> Tree {
        Tree(try await s.raw("""
            SELECT f.id, f.name, f.parent_id, f.created_at, f.updated_at, COALESCE(n.n, 0)::bigint AS n FROM dms_folders f
            LEFT JOIN (SELECT folder_id, count(*) AS n FROM dms_documents WHERE tenant_id = \(bind: tenant) AND trashed_at IS NULL GROUP BY folder_id) n ON n.folder_id = f.id
            WHERE f.tenant_id = \(bind: tenant) ORDER BY lower(f.name), f.id
            """).all().map {
            Row(id: try $0.decode(column: "id", as: UUID.self), name: try $0.decode(column: "name", as: String.self), parent: try $0.decode(column: "parent_id", as: UUID?.self),
                documents: Int(try $0.decode(column: "n", as: Int64.self)), created: try $0.decode(column: "created_at", as: Date.self), updated: try $0.decode(column: "updated_at", as: Date.self))
        })
    }

    private static func out(_ r: Row, _ tree: Tree) -> DMSFolderOut {
        DMSFolderOut(id: r.id, name: r.name, parent_id: r.parent, documents: r.documents, documents_total: tree.totals[r.id] ?? 0, created_at: iso(r.created), updated_at: iso(r.updated))
    }

    static func inboxCount(tenant: UUID, on s: any SQLDatabase) async throws -> Int {
        Int(try await s.raw("SELECT count(*)::bigint AS n FROM dms_documents WHERE tenant_id = \(bind: tenant) AND folder_id IS NULL AND trashed_at IS NULL").first()?.decode(column: "n", as: Int64.self) ?? 0)
    }

    static func list(tenant: UUID, on s: any SQLDatabase) async throws -> DMSFolderList {
        let tree = try await tree(tenant: tenant, on: s)
        return DMSFolderList(items: tree.ordered.map { out($0, tree) }, inbox: try await inboxCount(tenant: tenant, on: s))
    }

    static func load(_ id: UUID, tenant: UUID, on s: any SQLDatabase) async throws -> DMSFolderOut {
        let tree = try await tree(tenant: tenant, on: s)
        guard let row = tree.ordered.first(where: { $0.id == id }) else { throw DMSError.notFound }
        return out(row, tree)
    }

    /// A folder as the target of a document: must belong to the company, and stays until this transaction ends (deleting it waits).
    static func requireTarget(_ id: UUID, tenant: UUID, field: String = "folder_id", on s: any SQLDatabase) async throws {
        guard try await s.raw("SELECT 1 AS x FROM dms_folders WHERE tenant_id = \(bind: tenant) AND id = \(bind: id) FOR KEY SHARE").first() != nil else { throw DMSError.invalid(field, "unknown") }
    }

    // MARK: Changing the tree

    static func name(_ value: DMSJSON?, field: String = "name") throws -> String {
        guard case .string(let raw)? = value else { throw DMSError.invalid(field, "required") }
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines).precomposedStringWithCanonicalMapping
        guard !name.isEmpty else { throw DMSError.invalid(field, "required") }
        guard name.count <= 100, name.unicodeScalars.count <= 100 else { throw DMSError.invalid(field, "too_long") }
        guard !name.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else { throw DMSError.invalid(field) }
        return name
    }

    /// `nil` = top level.
    static func parent(_ value: DMSJSON?, field: String = "parent_id") throws -> UUID? {
        switch value {
        case nil, .null?: return nil
        case .string(let raw)?:
            guard let id = UUID(uuidString: raw) else { throw DMSError.invalid(field) }
            return id
        default: throw DMSError.invalid(field)
        }
    }

    private static func nameTaken(_ field: String = "name") -> HubError { HubError(.conflict, "folder_name_taken", errors: [FieldError(field: field, code: "taken")]) }

    /// Caller holds the lock of the tree. `field` is the path of the input, for error messages.
    static func insert(name: String, parent: UUID?, field: String = "", tenant: UUID, actor: UUID, requestID: String, on s: any SQLDatabase) async throws -> UUID {
        if let parent {
            // levels above the new folder; the limit in the recursion only guards against a broken tree
            let above = Int(try await s.raw("""
                WITH RECURSIVE up AS (SELECT id, parent_id, 1 AS n FROM dms_folders WHERE tenant_id = \(bind: tenant) AND id = \(bind: parent)
                  UNION ALL SELECT f.id, f.parent_id, up.n + 1 FROM dms_folders f JOIN up ON f.id = up.parent_id WHERE f.tenant_id = \(bind: tenant) AND up.n < 100)
                SELECT count(*)::bigint AS n FROM up
                """).first()?.decode(column: "n", as: Int64.self) ?? 0)
            guard above > 0 else { throw DMSError.invalid(field + "parent_id", "unknown") }
            guard above < maxDepth else { throw DMSError.invalid(field + "parent_id", "too_deep") }
        }
        let row: (any SQLRow)?
        do { row = try await s.raw("INSERT INTO dms_folders (tenant_id, parent_id, name, created_by) VALUES (\(bind: tenant), \(bind: parent), \(bind: name), \(bind: actor)) RETURNING id").first() }
        catch let e as any DatabaseError where e.isConstraintFailure { throw nameTaken(field + "name") }
        guard let id = try row?.decode(column: "id", as: UUID.self) else { throw Abort(.internalServerError) }
        try await AuditLog.record(AuditEvent(action: "dms.folder.created", actor: actor, tenant: tenant, subjectType: "dms.folder", subjectID: id.uuidString, requestID: requestID), on: s)
        return id
    }

    static func create(_ body: [String: DMSJSON], tenant: UUID, actor: UUID, requestID: String, on db: any Database) async throws -> DMSFolderOut {
        if let key = Set(body.keys).subtracting(["name", "parent_id"]).sorted().first { throw DMSError.invalid(key, "unknown_field") }
        let name = try name(body["name"]), parent = try parent(body["parent_id"])
        return try await dmsTransaction(db) { _, s in
            try await lock(tenant: tenant, on: s)
            let id = try await insert(name: name, parent: parent, tenant: tenant, actor: actor, requestID: requestID, on: s)
            return try await load(id, tenant: tenant, on: s)
        }
    }

    /// Rename and move; what is not sent stays.
    static func update(_ id: UUID, _ body: [String: DMSJSON], tenant: UUID, actor: UUID, requestID: String, on db: any Database) async throws -> DMSFolderOut {
        if let key = Set(body.keys).subtracting(["name", "parent_id"]).sorted().first { throw DMSError.invalid(key, "unknown_field") }
        let newName = try body["name"].map { try name($0) }, newParent = try parent(body["parent_id"]), moves = body["parent_id"] != nil
        return try await dmsTransaction(db) { _, s in
            try await lock(tenant: tenant, on: s)
            let tree = try await tree(tenant: tenant, on: s)
            guard tree.depth(id) > 0 else { throw DMSError.notFound }
            if let newParent {
                guard tree.depth(newParent) > 0 else { throw DMSError.invalid("parent_id", "unknown") }
                guard !tree.contains(newParent, in: id) else { throw DMSError.invalid("parent_id", "cycle") }
                guard tree.depth(newParent) + tree.height(id) <= maxDepth else { throw DMSError.invalid("parent_id", "too_deep") }
            }
            do {
                try await s.raw("""
                    UPDATE dms_folders SET name = COALESCE(\(bind: newName)::text, name), parent_id = CASE WHEN \(bind: moves) THEN \(bind: newParent)::uuid ELSE parent_id END, updated_at = now()
                    WHERE tenant_id = \(bind: tenant) AND id = \(bind: id)
                    """).run()
            } catch let e as any DatabaseError where e.isConstraintFailure { throw nameTaken() }
            try await AuditLog.record(AuditEvent(action: "dms.folder.updated", actor: actor, tenant: tenant, subjectType: "dms.folder", subjectID: id.uuidString,
                                                 meta: ["name": .number(newName == nil ? 0 : 1), "parent_id": .number(moves ? 1 : 0)], requestID: requestID), on: s)
            return try await load(id, tenant: tenant, on: s)
        }
    }

    /// Deletes the folder with its subfolders. Documents are never deleted: all of them, the trashed ones too, go back to the inbox.
    /// `expected` is the number the person was shown; if it no longer fits, nothing happens.
    static func delete(_ id: UUID, expected: Int, tenant: UUID, actor: UUID, requestID: String, on db: any Database) async throws -> DMSFolderDeleted {
        try await dmsTransaction(db) { _, s in
            try await lock(tenant: tenant, on: s)
            // Waits for everybody who is filing into one of these folders right now; whoever comes later finds no folder.
            let ids = try await s.raw("SELECT id FROM dms_folders WHERE tenant_id = \(bind: tenant) AND id = ANY(\(branch(id))) ORDER BY id FOR UPDATE").all().map { try $0.decode(column: "id", as: UUID.self) }
            guard ids.contains(id) else { throw DMSError.notFound }
            // Every document this changes, locked in one fixed order: those in the folders and those with an open proposal for one of them.
            let keys = ids.map { $0.uuidString.lowercased() }
            let proposed = try await s.raw("""
                SELECT d.id, EXISTS (SELECT 1 FROM dms_suggestions g WHERE g.tenant_id = d.tenant_id AND g.document_id = d.id AND g.kind = 'folder' AND g.state = 'open' AND g.value_key = ANY(\(bind: keys)::text[])) AS proposed
                FROM dms_documents d WHERE d.tenant_id = \(bind: tenant) AND (d.folder_id = ANY(\(bind: ids)::uuid[]) OR d.id IN (
                  SELECT document_id FROM dms_suggestions WHERE tenant_id = \(bind: tenant) AND kind = 'folder' AND state = 'open' AND value_key = ANY(\(bind: keys)::text[]))) ORDER BY d.id FOR UPDATE OF d
                """).all().filter { try $0.decode(column: "proposed", as: Bool.self) }.map { try $0.decode(column: "id", as: UUID.self) }
            let rows = try await s.raw("""
                UPDATE dms_documents SET folder_id = NULL, rev = rev + 1, updated_at = now() WHERE tenant_id = \(bind: tenant) AND folder_id = ANY(\(bind: ids)::uuid[]) RETURNING trashed_at IS NULL AS live
                """).all()
            let live = try rows.filter { try $0.decode(column: "live", as: Bool.self) }.count
            guard live == expected else { throw HubError(.conflict, "folder_count_changed") }
            // Open proposals for these folders are no longer possible; decided ones stay as history.
            try await s.raw("DELETE FROM dms_suggestions WHERE tenant_id = \(bind: tenant) AND kind = 'folder' AND state = 'open' AND value_key = ANY(\(bind: keys)::text[])").run()
            for document in proposed { try await DMSImportStatus.settle(document, tenant: tenant, on: s) }
            try await s.raw("DELETE FROM dms_folders WHERE tenant_id = \(bind: tenant) AND id = ANY(\(bind: ids)::uuid[])").run()
            try await AuditLog.record(AuditEvent(action: "dms.folder.deleted", actor: actor, tenant: tenant, subjectType: "dms.folder", subjectID: id.uuidString,
                                                 meta: ["folders": .number(Int64(ids.count)), "documents": .number(Int64(rows.count))], requestID: requestID), on: s)
            return DMSFolderDeleted(folders: ids.count, documents: live)
        }
    }

    /// One folder in the form of the change feed (no numbers: they change with every document).
    static func feedRow(_ id: UUID, tenant: UUID, on s: any SQLDatabase) async throws -> String? {
        try await s.raw("SELECT (to_jsonb(r) - 'tenant_id' - 'created_by')::text AS j FROM dms_folders r WHERE r.tenant_id = \(bind: tenant) AND r.id = \(bind: id)")
            .first().map { DMSMasterSpec.canonical(try $0.decode(column: "j", as: String.self)) }
    }
}
