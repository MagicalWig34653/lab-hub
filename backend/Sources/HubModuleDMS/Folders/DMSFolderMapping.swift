import Vapor
import Fluent
import SQLKit
import HubCore

// Card 02AB965A: which tag, document type, storage path or correspondent belongs into which folder, applied once to the documents that lie in the inbox.
// The way is always: proposal (creates nothing) -> confirmed mapping -> numbers -> run -> on request remove the tags that became folders -> undo.
// A document that already lies in a folder is never touched. Several matches: the first line of the mapping wins.

enum DMSFolderSource: String, CaseIterable, Sendable {
    case tag, documentType = "document_type", storagePath = "storage_path", correspondent

    /// Column of `dms_folder_mappings`, table and name column of the source.
    var column: String { self == .tag ? "tag_id" : self == .documentType ? "document_type_id" : self == .storagePath ? "storage_path_id" : "correspondent_id" }
    var table: String { self == .tag ? "dms_tags" : self == .documentType ? "dms_document_types" : self == .storagePath ? "dms_storage_paths" : "contacts" }
    var nameColumn: String { self == .correspondent ? "display_name" : "name" }
}

/// One line of the mapping. What does not apply is missing: `folder_key` only in drafts, the numbers only in the preview.
struct DMSFolderMappingItem: Content, Sendable, Equatable {
    var source_kind: String
    var source_id: UUID
    var source_name: String?
    var folder_id: UUID?
    var folder_key: String?
    var folder_name: String?
    /// Documents in the inbox with this source, and how many of them this line files (the others go to a line further up).
    var matches: Int?
    var documents: Int?
}

/// A folder that does not exist yet. `key` is only valid inside the draft.
struct DMSFolderDraft: Content, Sendable, Equatable {
    var key: String
    var name: String
    var parent_key: String?
    var parent_id: UUID?
}

struct DMSFolderMappingOut: Content, Sendable { let items: [DMSFolderMappingItem] }
struct DMSFolderProposalOut: Content, Sendable { let folders: [DMSFolderDraft]; let items: [DMSFolderMappingItem] }

struct DMSFolderPreviewOut: Content, Sendable {
    struct Folder: Content, Sendable { var folder_id: UUID?; var folder_key: String?; let documents: Int }
    /// Documents the run would file, and documents that stay in the inbox.
    let documents: Int
    let without_folder: Int
    /// Documents for which lines with different folders match; the order decides.
    let several_matches: Int
    let folders: [Folder]
    let items: [DMSFolderMappingItem]
}

struct DMSFolderRunOut: Content, Sendable {
    let id: UUID
    /// applied, undone
    let state: String
    let documents: Int
    /// Tags that became the folder of their document and are still set.
    let removable_tags: Int
    let tags_removed: Int
    /// After undo: documents somebody had moved meanwhile; they stay where they are.
    let kept_documents: Int?
    let created_by: UUID
    let created_at: String
    let undone_at: String?
}

enum DMSFolderMapping {
    static let maxFolders = 500, maxItems = 2_000

    enum Target: Sendable, Hashable {
        case folder(UUID), draft(String)
        var text: String { switch self { case .folder(let id): id.uuidString.lowercased(); case .draft(let key): "key:" + key } }
    }
    struct Line: Sendable { let kind: DMSFolderSource; let source: UUID; let target: Target }
    struct Draft: Sendable { var folders: [DMSFolderDraft]; var lines: [Line] }

    // MARK: Input

    /// Checks the shape of a draft. Every parent of a new folder must stand before it, so a draft cannot contain a circle.
    static func parse(_ body: [String: DMSJSON]) throws -> Draft {
        if let key = Set(body.keys).subtracting(["folders", "items"]).sorted().first { throw DMSError.invalid(key, "unknown_field") }
        func list(_ key: String, max: Int) throws -> [[String: DMSJSON]] {
            guard let value = body[key], value != .null else { return [] }
            guard case .array(let rows) = value else { throw DMSError.invalid(key) }
            guard rows.count <= max else { throw HubError(.unprocessableEntity, "validation_failed", errors: [FieldError(field: key, code: "too_many", max: max)]) }
            return try rows.enumerated().map { i, row in
                guard case .object(let fields) = row else { throw DMSError.invalid("\(key)[\(i)]") }
                return fields
            }
        }
        func text(_ value: DMSJSON?) -> String? { if case .string(let s)? = value { s } else { nil } }

        var folders: [DMSFolderDraft] = [], keys = Set<String>()
        for (i, row) in try list("folders", max: maxFolders).enumerated() {
            let at = "folders[\(i)]"
            if let key = Set(row.keys).subtracting(["key", "name", "parent_key", "parent_id"]).sorted().first { throw DMSError.invalid("\(at).\(key)", "unknown_field") }
            guard let key = text(row["key"]), (1...100).contains(key.count), !key.contains("\0") else { throw DMSError.invalid("\(at).key", "required") }
            let name = try DMSFolders.name(row["name"], field: "\(at).name"), parentID = try DMSFolders.parent(row["parent_id"], field: "\(at).parent_id")
            var parentKey: String?
            if let value = row["parent_key"], value != .null {
                guard let parent = text(value), keys.contains(parent) else { throw DMSError.invalid("\(at).parent_key", "unknown") }
                guard parentID == nil else { throw DMSError.invalid("\(at).parent_id", "not_allowed") }
                parentKey = parent
            }
            guard keys.insert(key).inserted else { throw DMSError.invalid("\(at).key", "duplicate") }
            folders.append(DMSFolderDraft(key: key, name: name, parent_key: parentKey, parent_id: parentID))
        }

        var lines: [Line] = [], seen = Set<String>()
        for (i, row) in try list("items", max: maxItems).enumerated() {
            let at = "items[\(i)]"
            if let key = Set(row.keys).subtracting(["source_kind", "source_id", "folder_id", "folder_key", "source_name", "folder_name"]).sorted().first { throw DMSError.invalid("\(at).\(key)", "unknown_field") }
            guard let kind = text(row["source_kind"]).flatMap(DMSFolderSource.init(rawValue:)) else { throw DMSError.invalid("\(at).source_kind") }
            guard let source = text(row["source_id"]).flatMap(UUID.init(uuidString:)) else { throw DMSError.invalid("\(at).source_id") }
            guard seen.insert(kind.rawValue + source.uuidString).inserted else { throw DMSError.invalid("\(at).source_id", "duplicate") }
            let target: Target
            if let value = row["folder_key"], value != .null {
                guard let key = text(value), keys.contains(key) else { throw DMSError.invalid("\(at).folder_key", "unknown") }
                guard row["folder_id"] == nil || row["folder_id"] == .null else { throw DMSError.invalid("\(at).folder_id", "not_allowed") }
                target = .draft(key)
            } else {
                guard let value = row["folder_id"], value != .null else { throw DMSError.invalid("\(at).folder_id", "required") }
                guard let id = text(value).flatMap(UUID.init(uuidString:)) else { throw DMSError.invalid("\(at).folder_id") }
                target = .folder(id)
            }
            lines.append(Line(kind: kind, source: source, target: target))
        }
        return Draft(folders: folders, lines: lines)
    }

    /// Everything a draft names must belong to the company.
    private static func requireRefs(_ draft: Draft, tenant: UUID, on s: any SQLDatabase) async throws {
        func known(_ table: String, _ ids: [UUID], live: Bool = false) async throws -> Set<UUID> {
            guard !ids.isEmpty else { return [] }
            return Set(try await s.raw("SELECT id FROM \(unsafeRaw: table) WHERE tenant_id = \(bind: tenant) AND id = ANY(\(bind: ids)::uuid[]) \(unsafeRaw: live ? "AND deleted_at IS NULL AND merged_into IS NULL" : "")")
                .all().map { try $0.decode(column: "id", as: UUID.self) })
        }
        var sources: [DMSFolderSource: Set<UUID>] = [:]
        for kind in DMSFolderSource.allCases { sources[kind] = try await known(kind.table, draft.lines.filter { $0.kind == kind }.map(\.source), live: kind == .correspondent) }
        let folders = try await known("dms_folders", draft.folders.compactMap(\.parent_id) + draft.lines.compactMap { if case .folder(let id) = $0.target { id } else { nil } })
        for (i, folder) in draft.folders.enumerated() { if let parent = folder.parent_id, !folders.contains(parent) { throw DMSError.invalid("folders[\(i)].parent_id", "unknown") } }
        for (i, line) in draft.lines.enumerated() {
            guard sources[line.kind]?.contains(line.source) == true else { throw DMSError.invalid("items[\(i)].source_id", "unknown") }
            if case .folder(let id) = line.target, !folders.contains(id) { throw DMSError.invalid("items[\(i)].folder_id", "unknown") }
        }
    }

    // MARK: Saved mapping

    static func load(tenant: UUID, on s: any SQLDatabase) async throws -> [DMSFolderMappingItem] {
        let names = DMSFolderSource.allCases.map { "WHEN m.\($0.column) IS NOT NULL THEN (SELECT n.\($0.nameColumn) FROM \($0.table) n WHERE n.tenant_id = m.tenant_id AND n.id = m.\($0.column))" }
        let kinds = DMSFolderSource.allCases.map { "WHEN m.\($0.column) IS NOT NULL THEN '\($0.rawValue)'" }
        return try await s.raw("""
            SELECT CASE \(unsafeRaw: kinds.joined(separator: " ")) END AS kind, COALESCE(m.tag_id, m.document_type_id, m.storage_path_id, m.correspondent_id) AS source,
              CASE \(unsafeRaw: names.joined(separator: " ")) END AS source_name, m.folder_id, f.name AS folder_name
            FROM dms_folder_mappings m JOIN dms_folders f ON f.tenant_id = m.tenant_id AND f.id = m.folder_id WHERE m.tenant_id = \(bind: tenant) ORDER BY m.position
            """).all().map {
            DMSFolderMappingItem(source_kind: try $0.decode(column: "kind", as: String.self), source_id: try $0.decode(column: "source", as: UUID.self), source_name: try $0.decode(column: "source_name", as: String?.self),
                                 folder_id: try $0.decode(column: "folder_id", as: UUID.self), folder_name: try $0.decode(column: "folder_name", as: String.self))
        }
    }

    static func lines(_ items: [DMSFolderMappingItem]) -> [Line] {
        items.compactMap { item in
            guard let kind = DMSFolderSource(rawValue: item.source_kind), let folder = item.folder_id else { return nil }
            return Line(kind: kind, source: item.source_id, target: .folder(folder))
        }
    }

    /// Creates the folders of the draft and replaces the whole mapping, or changes nothing.
    static func save(_ draft: Draft, tenant: UUID, actor: UUID, requestID: String, on db: any Database) async throws -> DMSFolderMappingOut {
        try await dmsTransaction(db) { _, s in
            try await DMSFolders.lock(tenant: tenant, on: s)
            try await requireRefs(draft, tenant: tenant, on: s)
            var created: [String: UUID] = [:]
            for (i, folder) in draft.folders.enumerated() {
                created[folder.key] = try await DMSFolders.insert(name: folder.name, parent: folder.parent_key.flatMap { created[$0] } ?? folder.parent_id, field: "folders[\(i)].",
                                                                  tenant: tenant, actor: actor, requestID: requestID, on: s)
            }
            try await s.raw("DELETE FROM dms_folder_mappings WHERE tenant_id = \(bind: tenant)").run()
            for (i, line) in draft.lines.enumerated() {
                let folder: UUID?
                switch line.target { case .folder(let id): folder = id; case .draft(let key): folder = created[key] }
                try await s.raw("INSERT INTO dms_folder_mappings (tenant_id, position, \(unsafeRaw: line.kind.column), folder_id) VALUES (\(bind: tenant), \(bind: i), \(bind: line.source), \(bind: folder))").run()
            }
            try await AuditLog.record(AuditEvent(action: "dms.folder_mapping.updated", actor: actor, tenant: tenant, subjectType: "dms.folder_mapping", subjectID: tenant.uuidString,
                                                 meta: ["items": .number(Int64(draft.lines.count)), "folders": .number(Int64(created.count))], requestID: requestID), on: s)
            return DMSFolderMappingOut(items: try await load(tenant: tenant, on: s))
        }
    }

    // MARK: Who goes where

    /// `inbox`: the documents a run may touch. `hits`: every line that matches a document. `winner`: the line that decides.
    private static func match(_ lines: [Line], tenant: UUID) -> SQLQueryString {
        """
        m AS MATERIALIZED (SELECT * FROM unnest(\(bind: lines.map(\.kind.rawValue))::text[], \(bind: lines.map(\.source))::uuid[], \(bind: lines.map(\.target.text))::text[]) WITH ORDINALITY AS m (kind, source, target, pos)),
        inbox AS MATERIALIZED (SELECT d.id, d.document_type_id, d.storage_path_id FROM dms_documents d WHERE d.tenant_id = \(bind: tenant) AND d.folder_id IS NULL AND d.trashed_at IS NULL),
        hits AS MATERIALIZED (
          SELECT d.id AS document, m.pos, m.target, NULL::uuid AS tag FROM inbox d JOIN m ON m.kind = 'document_type' AND m.source = d.document_type_id
          UNION ALL SELECT d.id, m.pos, m.target, NULL::uuid FROM inbox d JOIN m ON m.kind = 'storage_path' AND m.source = d.storage_path_id
          UNION ALL SELECT d.id, m.pos, m.target, t.tag_id FROM inbox d JOIN dms_document_tags t ON t.tenant_id = \(bind: tenant) AND t.document_id = d.id JOIN m ON m.kind = 'tag' AND m.source = t.tag_id
          UNION ALL SELECT d.id, m.pos, m.target, NULL::uuid FROM inbox d JOIN links l ON l.tenant_id = \(bind: tenant) AND l.from_type = 'dms.document' AND l.from_id = d.id AND l.to_type = 'contact'
            AND l.kind = 'correspondent' AND l.removed_at IS NULL JOIN m ON m.kind = 'correspondent' AND m.source = l.to_id),
        winner AS MATERIALIZED (SELECT DISTINCT ON (document) document, pos, target, tag FROM hits ORDER BY document, pos)
        """
    }

    /// Numbers of a draft, or of the saved mapping (`nil`). Reads only.
    static func preview(_ draft: Draft?, tenant: UUID, on s: any SQLDatabase) async throws -> DMSFolderPreviewOut {
        let lines: [Line]
        if let draft { try await requireRefs(draft, tenant: tenant, on: s); lines = draft.lines } else { lines = Self.lines(try await load(tenant: tenant, on: s)) }
        // One statement, so that all numbers describe the same moment.
        let rows = try await s.raw("""
            WITH \(match(lines, tenant: tenant)),
            per AS (SELECT m.pos, (SELECT count(DISTINCT h.document) FROM hits h WHERE h.pos = m.pos) AS matches, (SELECT count(*) FROM winner w WHERE w.pos = m.pos) AS documents FROM m)
            SELECT pos::int AS pos, matches::bigint AS matches, documents::bigint AS documents FROM per
            UNION ALL SELECT 0, (SELECT count(*) FROM inbox), (SELECT count(*) FROM (SELECT document FROM hits GROUP BY document HAVING count(DISTINCT target) > 1) several)
            ORDER BY pos
            """).all().map { (pos: Int(try $0.decode(column: "pos", as: Int32.self)), matches: Int(try $0.decode(column: "matches", as: Int64.self)), documents: Int(try $0.decode(column: "documents", as: Int64.self))) }
        guard let head = rows.first, rows.count == lines.count + 1 else { throw Abort(.internalServerError) }
        func ids(_ t: Target) -> (UUID?, String?) { switch t { case .folder(let id): (id, nil); case .draft(let key): (nil, key) } }
        var order: [Target] = [], sums: [Target: Int] = [:], items: [DMSFolderMappingItem] = []
        for (line, row) in zip(lines, rows.dropFirst()) {
            if sums[line.target] == nil { order.append(line.target) }
            sums[line.target, default: 0] += row.documents
            let (id, key) = ids(line.target)
            items.append(DMSFolderMappingItem(source_kind: line.kind.rawValue, source_id: line.source, folder_id: id, folder_key: key, matches: row.matches, documents: row.documents))
        }
        let filed = items.reduce(0) { $0 + ($1.documents ?? 0) }
        return DMSFolderPreviewOut(documents: filed, without_folder: head.matches - filed, several_matches: head.documents,
                                   folders: order.map { let (id, key) = ids($0); return .init(folder_id: id, folder_key: key, documents: sums[$0] ?? 0) }, items: items)
    }

    /// The same decision for one document of the import, which is not in the database yet.
    static func folder(typeID: UUID?, pathID: UUID?, correspondentID: UUID?, tagIDs: [UUID], lines: [Line]) -> UUID? {
        let line = lines.first {
            switch $0.kind {
            case .tag: tagIDs.contains($0.source)
            case .documentType: $0.source == typeID
            case .storagePath: $0.source == pathID
            case .correspondent: $0.source == correspondentID
            }
        }
        if case .folder(let id)? = line?.target { return id }
        return nil
    }

    // MARK: Runs

    private static let runColumns = """
        r.id, r.documents, r.kept_documents, r.created_by, r.created_at, r.undone_at,
        (SELECT count(*) FROM dms_folder_run_items i WHERE i.tenant_id = r.tenant_id AND i.run_id = r.id AND i.tag_removed)::bigint AS removed,
        (SELECT count(*) FROM dms_folder_run_items i JOIN dms_documents d ON d.tenant_id = i.tenant_id AND d.id = i.document_id AND d.folder_id = i.folder_id
           JOIN dms_document_tags t ON t.tenant_id = i.tenant_id AND t.document_id = i.document_id AND t.tag_id = i.tag_id
           WHERE i.tenant_id = r.tenant_id AND i.run_id = r.id AND r.undone_at IS NULL)::bigint AS removable
        """
    private static func run(_ r: any SQLRow) throws -> DMSFolderRunOut {
        let undone = try r.decode(column: "undone_at", as: Date?.self)
        return DMSFolderRunOut(id: try r.decode(column: "id", as: UUID.self), state: undone == nil ? "applied" : "undone", documents: Int(try r.decode(column: "documents", as: Int32.self)),
                               removable_tags: Int(try r.decode(column: "removable", as: Int64.self)), tags_removed: Int(try r.decode(column: "removed", as: Int64.self)),
                               kept_documents: try r.decode(column: "kept_documents", as: Int32?.self).map(Int.init), created_by: try r.decode(column: "created_by", as: UUID.self),
                               created_at: iso(try r.decode(column: "created_at", as: Date.self)), undone_at: undone.map(iso))
    }
    private static func loadRun(_ id: UUID, tenant: UUID, on s: any SQLDatabase) async throws -> DMSFolderRunOut {
        guard let row = try await s.raw("SELECT \(unsafeRaw: runColumns) FROM dms_folder_runs r WHERE r.tenant_id = \(bind: tenant) AND r.id = \(bind: id)").first() else { throw DMSError.notFound }
        return try run(row)
    }
    static func runs(tenant: UUID, on s: any SQLDatabase) async throws -> [DMSFolderRunOut] {
        try await s.raw("SELECT \(unsafeRaw: runColumns) FROM dms_folder_runs r WHERE r.tenant_id = \(bind: tenant) ORDER BY r.created_at DESC, r.id LIMIT 50").all().map(run)
    }

    /// Files the documents of the inbox by the saved mapping. `expected` is the number the person saw; if it no longer fits, nothing happens.
    static func apply(expected: Int, tenant: UUID, actor: UUID, requestID: String, on db: any Database) async throws -> DMSFolderRunOut {
        try await dmsTransaction(db) { _, s in
            // One run at a time, and no folder disappears meanwhile.
            try await DMSFolders.lock(tenant: tenant, on: s)
            let lines = Self.lines(try await load(tenant: tenant, on: s))
            guard let created = try await s.raw("INSERT INTO dms_folder_runs (tenant_id, created_by) VALUES (\(bind: tenant), \(bind: actor)) RETURNING id").first() else { throw Abort(.internalServerError) }
            let id = try created.decode(column: "id", as: UUID.self)
            let filed = Int(try await s.raw("""
                WITH \(match(lines, tenant: tenant)),
                filed AS (UPDATE dms_documents d SET folder_id = w.target::uuid, rev = d.rev + 1, updated_at = now() FROM winner w
                  WHERE d.tenant_id = \(bind: tenant) AND d.id = w.document AND d.folder_id IS NULL AND d.trashed_at IS NULL RETURNING d.id, d.folder_id, w.tag),
                noted AS (INSERT INTO dms_folder_run_items (tenant_id, run_id, document_id, folder_id, tag_id) SELECT \(bind: tenant), \(bind: id), id, folder_id, tag FROM filed RETURNING 1)
                SELECT count(*)::bigint AS n FROM noted
                """).first()?.decode(column: "n", as: Int64.self) ?? 0)
            guard filed == expected else { throw HubError(.conflict, "folder_count_changed") }
            guard filed > 0 else { throw DMSError.invalid("expected_documents", "nothing_to_file") }
            try await s.raw("UPDATE dms_folder_runs SET documents = \(bind: filed) WHERE tenant_id = \(bind: tenant) AND id = \(bind: id)").run()
            try await AuditLog.record(AuditEvent(action: "dms.folder_run.applied", actor: actor, tenant: tenant, subjectType: "dms.folder_run", subjectID: id.uuidString,
                                                 meta: ["documents": .number(Int64(filed))], requestID: requestID), on: s)
            return try await loadRun(id, tenant: tenant, on: s)
        }
    }

    /// Locks the run and then its documents in a fixed order; an undone run is finished.
    private static func lockRun(_ id: UUID, tenant: UUID, on s: any SQLDatabase) async throws {
        try await DMSFolders.lock(tenant: tenant, on: s)
        guard let row = try await s.raw("SELECT undone_at FROM dms_folder_runs WHERE tenant_id = \(bind: tenant) AND id = \(bind: id) FOR UPDATE").first() else { throw DMSError.notFound }
        guard try row.decode(column: "undone_at", as: Date?.self) == nil else { throw HubError(.conflict, "folder_run_undone") }
        try await s.raw("""
            SELECT d.id FROM dms_documents d WHERE d.tenant_id = \(bind: tenant) AND d.id IN (SELECT document_id FROM dms_folder_run_items WHERE tenant_id = \(bind: tenant) AND run_id = \(bind: id)) ORDER BY d.id FOR UPDATE
            """).run()
    }

    /// Removes from each document the one tag that became its folder. Other tags stay, and so does the tag itself.
    static func removeTags(_ id: UUID, tenant: UUID, actor: UUID, requestID: String, on db: any Database) async throws -> DMSFolderRunOut {
        try await dmsTransaction(db) { _, s in
            try await lockRun(id, tenant: tenant, on: s)
            let removed = try await s.raw("""
                WITH gone AS (DELETE FROM dms_document_tags t USING dms_folder_run_items i, dms_documents d
                    WHERE i.tenant_id = \(bind: tenant) AND i.run_id = \(bind: id) AND t.tenant_id = i.tenant_id AND t.document_id = i.document_id AND t.tag_id = i.tag_id
                      AND d.tenant_id = i.tenant_id AND d.id = i.document_id AND d.folder_id = i.folder_id
                    RETURNING t.document_id, t.source, t.assigned_by, t.assigned_at),
                noted AS (UPDATE dms_folder_run_items i SET tag_removed = true, tag_source = g.source, tag_assigned_by = g.assigned_by, tag_assigned_at = g.assigned_at FROM gone g
                    WHERE i.tenant_id = \(bind: tenant) AND i.run_id = \(bind: id) AND i.document_id = g.document_id),
                touched AS (UPDATE dms_documents d SET rev = d.rev + 1, updated_at = now() FROM gone g WHERE d.tenant_id = \(bind: tenant) AND d.id = g.document_id)
                SELECT count(*)::bigint AS n FROM gone
                """).first()?.decode(column: "n", as: Int64.self) ?? 0
            try await s.raw("UPDATE dms_folder_runs SET tags_removed_at = now() WHERE tenant_id = \(bind: tenant) AND id = \(bind: id)").run()
            try await AuditLog.record(AuditEvent(action: "dms.folder_run.tags_removed", actor: actor, tenant: tenant, subjectType: "dms.folder_run", subjectID: id.uuidString,
                                                 meta: ["documents": .number(removed)], requestID: requestID), on: s)
            return try await loadRun(id, tenant: tenant, on: s)
        }
    }

    /// Takes a run back: documents that still lie where the run put them return to the inbox, removed tags come back.
    /// What somebody moved meanwhile stays. A tag stays away if it was deleted or its exclusive group is taken by now.
    static func undo(_ id: UUID, tenant: UUID, actor: UUID, requestID: String, on db: any Database) async throws -> DMSFolderRunOut {
        try await dmsTransaction(db) { _, s in
            try await lockRun(id, tenant: tenant, on: s)
            let kept = try await s.raw("""
                SELECT count(*)::bigint AS n FROM dms_folder_run_items i JOIN dms_documents d ON d.tenant_id = i.tenant_id AND d.id = i.document_id
                WHERE i.tenant_id = \(bind: tenant) AND i.run_id = \(bind: id) AND d.folder_id <> i.folder_id
                """).first()?.decode(column: "n", as: Int64.self) ?? 0
            try await s.raw("""
                WITH back AS (INSERT INTO dms_document_tags (tenant_id, document_id, tag_id, source, assigned_by, assigned_at)
                    SELECT i.tenant_id, i.document_id, i.tag_id, i.tag_source, i.tag_assigned_by, i.tag_assigned_at FROM dms_folder_run_items i
                    JOIN dms_tags t ON t.tenant_id = i.tenant_id AND t.id = i.tag_id LEFT JOIN dms_tag_groups g ON g.tenant_id = t.tenant_id AND g.id = t.group_id
                    WHERE i.tenant_id = \(bind: tenant) AND i.run_id = \(bind: id) AND i.tag_removed AND NOT (COALESCE(g.exclusive, false) AND EXISTS (
                      SELECT 1 FROM dms_document_tags o JOIN dms_tags ot ON ot.tenant_id = o.tenant_id AND ot.id = o.tag_id
                      WHERE o.tenant_id = i.tenant_id AND o.document_id = i.document_id AND ot.group_id = t.group_id))
                    ON CONFLICT DO NOTHING RETURNING document_id)
                UPDATE dms_documents d SET folder_id = CASE WHEN d.folder_id = i.folder_id THEN NULL ELSE d.folder_id END, rev = d.rev + 1, updated_at = now() FROM dms_folder_run_items i
                WHERE i.tenant_id = \(bind: tenant) AND i.run_id = \(bind: id) AND d.tenant_id = i.tenant_id AND d.id = i.document_id
                  AND (d.folder_id = i.folder_id OR d.id IN (SELECT document_id FROM back))
                """).run()
            try await s.raw("UPDATE dms_folder_runs SET undone_at = now(), undone_by = \(bind: actor), kept_documents = \(bind: Int(kept)) WHERE tenant_id = \(bind: tenant) AND id = \(bind: id)").run()
            try await AuditLog.record(AuditEvent(action: "dms.folder_run.undone", actor: actor, tenant: tenant, subjectType: "dms.folder_run", subjectID: id.uuidString,
                                                 meta: ["kept": .number(kept)], requestID: requestID), on: s)
            return try await loadRun(id, tenant: tenant, on: s)
        }
    }

    // MARK: Proposal

    /// A tree from what the inbox documents carry. Creates nothing; folders and lines already confirmed stay as they are.
    static func proposal(tenant: UUID, on s: any SQLDatabase) async throws -> DMSFolderProposalOut {
        let rows = try await s.raw("""
            WITH inbox AS MATERIALIZED (SELECT id, document_type_id, storage_path_id FROM dms_documents WHERE tenant_id = \(bind: tenant) AND folder_id IS NULL AND trashed_at IS NULL)
            SELECT 'storage_path' AS kind, p.id, p.name, array_agg(d.id) AS documents FROM inbox d JOIN dms_storage_paths p ON p.tenant_id = \(bind: tenant) AND p.id = d.storage_path_id GROUP BY p.id, p.name
            UNION ALL SELECT 'tag', t.id, t.name, array_agg(d.id) FROM inbox d JOIN dms_document_tags x ON x.tenant_id = \(bind: tenant) AND x.document_id = d.id JOIN dms_tags t ON t.tenant_id = x.tenant_id AND t.id = x.tag_id GROUP BY t.id, t.name
            UNION ALL SELECT 'document_type', t.id, t.name, array_agg(d.id) FROM inbox d JOIN dms_document_types t ON t.tenant_id = \(bind: tenant) AND t.id = d.document_type_id GROUP BY t.id, t.name
            """).all()
        let sources = try rows.compactMap { r -> DMSFolderProposal.Source? in
            guard let kind = DMSFolderSource(rawValue: try r.decode(column: "kind", as: String.self)) else { return nil }
            return .init(kind: kind, id: try r.decode(column: "id", as: UUID.self), name: try r.decode(column: "name", as: String.self), documents: Set(try r.decode(column: "documents", as: [UUID].self)))
        }
        let tree = try await DMSFolders.tree(tenant: tenant, on: s)
        return DMSFolderProposal.make(sources: sources, inbox: try await DMSFolders.inboxCount(tenant: tenant, on: s), existing: tree.ordered.map { ($0.id, $0.name, $0.parent) }, saved: try await load(tenant: tenant, on: s))
    }
}

/// The proposal as a pure function: same input, same tree.
/// - Storage paths: their name is already a path, `Haus/Strom` becomes two folders.
/// - Tags: a tag whose documents all carry a bigger tag too goes below it. Marks like „Neu“ say what to do, not what something is; they are left out, as is a tag on nearly every document.
/// - Types last: they are the rough fallback. Correspondents are not proposed, one folder per sender would be too many.
enum DMSFolderProposal {
    struct Source: Sendable { let kind: DMSFolderSource; let id: UUID; let name: String; let documents: Set<UUID> }

    static let marks: Set<String> = ["neu", "new", "inbox", "eingang", "posteingang", "todo", "to do", "offen", "zu prüfen", "prüfen", "wichtig", "important", "erledigt", "done", "bezahlt", "paid", "favorit", "import", "importiert"]

    private enum Node: Hashable { case folder(UUID), draft(String) }

    static func make(sources: [Source], inbox: Int, existing: [(id: UUID, name: String, parent: UUID?)], saved: [DMSFolderMappingItem]) -> DMSFolderProposalOut {
        var drafts: [DMSFolderDraft] = [], depth: [Node: Int] = [:], byName: [String: [Node]] = [:], children: [Node?: [String: Node]] = [:]
        func add(_ node: Node, _ name: String, below parent: Node?) {
            depth[node] = (parent.flatMap { depth[$0] } ?? 0) + 1
            byName[name.lowercased(), default: []].append(node); children[parent, default: [:]][name.lowercased()] = node
        }
        // `existing` is in reading order: parents first
        for folder in existing { add(.folder(folder.id), folder.name, below: folder.parent.map { .folder($0) }) }

        /// The folder with this name below `parent`, new if there is none. Without a parent a name that exists exactly once anywhere is that folder.
        func place(_ raw: String, below parent: Node?) -> Node? {
            let clean = String(String.UnicodeScalarView(raw.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) })).trimmingCharacters(in: .whitespaces).precomposedStringWithCanonicalMapping
            let name = clean.prefixScalars(100).trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty else { return parent }
            if let same = children[parent]?[name.lowercased()] { return same }
            if parent == nil, let same = byName[name.lowercased()], same.count == 1 { return same[0] }
            guard (parent.flatMap { depth[$0] } ?? 0) < DMSFolders.maxDepth, drafts.count < DMSFolderMapping.maxFolders else { return parent }
            let key = "n\(drafts.count + 1)"
            var draft = DMSFolderDraft(key: key, name: name)
            switch parent { case .folder(let id)?: draft.parent_id = id; case .draft(let k)?: draft.parent_key = k; case nil: break }
            drafts.append(draft); add(.draft(key), name, below: parent)
            return .draft(key)
        }

        var items = saved, placed: [UUID: Node] = [:]
        for line in saved { if let folder = line.folder_id { placed[line.source_id] = .folder(folder) } }
        func line(_ s: Source, _ node: Node?) {
            guard let node, items.count < DMSFolderMapping.maxItems else { return }
            var item = DMSFolderMappingItem(source_kind: s.kind.rawValue, source_id: s.id, source_name: s.name)
            switch node { case .folder(let id): item.folder_id = id; case .draft(let key): item.folder_key = key }
            items.append(item); placed[s.id] = node
        }
        func order(_ a: Source, _ b: Source) -> Bool { (a.name.lowercased(), a.id.uuidString) < (b.name.lowercased(), b.id.uuidString) }

        for path in sources.filter({ $0.kind == .storagePath && placed[$0.id] == nil }).sorted(by: order) {
            line(path, path.name.split(separator: "/").reduce(Node?.none) { place(String($1), below: $0) })
        }

        let tags = sources.filter { $0.kind == .tag && !marks.contains($0.name.trimmingCharacters(in: .whitespaces).lowercased()) && !(inbox >= 10 && $0.documents.count * 10 >= inbox * 9) }
        // biggest first, so a parent is always placed before its children
        var level: [UUID: Int] = [:], nodes: [(tag: Source, node: Node)] = []
        for tag in tags.sorted(by: { ($1.documents.count, $0.name.lowercased(), $0.id.uuidString) < ($0.documents.count, $1.name.lowercased(), $1.id.uuidString) }) {
            let parent = tag.documents.count < 2 ? nil : tags.filter { $0.documents.count > tag.documents.count && tag.documents.isSubset(of: $0.documents) }
                .min { ($0.documents.count, $0.name.lowercased(), $0.id.uuidString) < ($1.documents.count, $1.name.lowercased(), $1.id.uuidString) }
            level[tag.id] = (parent.flatMap { level[$0.id] } ?? 0) + 1
            if placed[tag.id] == nil, let node = place(tag.name, below: parent.flatMap { placed[$0.id] }) { placed[tag.id] = node; nodes.append((tag, node)) }
        }
        // the special one decides before the general one
        for (tag, node) in nodes.sorted(by: { a, b in
            (-(level[a.tag.id] ?? 0), a.tag.documents.count, a.tag.name.lowercased(), a.tag.id.uuidString) < (-(level[b.tag.id] ?? 0), b.tag.documents.count, b.tag.name.lowercased(), b.tag.id.uuidString)
        }) { line(tag, node) }

        for type in sources.filter({ $0.kind == .documentType && placed[$0.id] == nil }).sorted(by: order) { line(type, place(type.name, below: nil)) }
        return DMSFolderProposalOut(folders: drafts, items: items)
    }
}
