import Vapor
import Fluent
import SQLKit
import HubCore

// Card 02AB965A: automatic folders are the saved views (`dms_saved_views`), on request with subfolders (`group_by`). They hold no documents: they show what the filter finds,
// every document stays in its own folder. Personal like the views: others do not see them. The routes `views` of the present web app work on the same rows until card 62A39513 replaces them.

struct DMSAutoFolderOut: Content, Sendable {
    let id: UUID
    let name: String
    let filter: [String: String]
    /// year, month, correspondent, type, kind; missing = no subfolders.
    let group_by: String?
    let created_at: String
    let updated_at: String
}

struct DMSAutoFolderGroup: Content, Sendable {
    /// `2026`, `2026-11`, an id, a kind, or `none` for documents without that value.
    let key: String
    let name: String?
    let documents: Int
}

struct DMSAutoFolderGroups: Content, Sendable { let items: [DMSAutoFolderGroup]; let documents: Int }

enum DMSAutoFolders {
    static let none = "none"

    /// Value of a document for the subfolder (text, NULL = none). The date is the document date, else the recognised one.
    private static func expression(_ by: String) -> String {
        let date = "COALESCE(d.doc_date, x.extracted_date)"
        switch by {
        case "year": return "to_char(\(date), 'YYYY')"
        case "month": return "to_char(\(date), 'YYYY-MM')"
        case "type": return "d.document_type_id::text"
        case "kind": return DMSKinds.effective
        default: return """
            (SELECT l.to_id::text FROM links l WHERE l.tenant_id = d.tenant_id AND l.from_type = 'dms.document' AND l.from_id = d.id AND l.to_type = 'contact'
               AND l.kind = 'correspondent' AND l.removed_at IS NULL ORDER BY l.created_at, l.id LIMIT 1)
            """
        }
    }
    static let groupings: Set<String> = ["year", "month", "correspondent", "type", "kind"]

    static func grouping(_ value: DMSJSON?) throws -> String? {
        switch value {
        case nil, .null?: return nil
        case .string(let by)? where groupings.contains(by): return by
        default: throw DMSError.invalid("group_by")
        }
    }

    // MARK: Rows

    private static let columns = "id, name, filter::text AS filter, group_by, created_at, updated_at"
    private static func out(_ r: any SQLRow) throws -> DMSAutoFolderOut {
        DMSAutoFolderOut(id: try r.decode(column: "id", as: UUID.self), name: try r.decode(column: "name", as: String.self),
                         filter: try JSONDecoder().decode([String: String].self, from: Data(try r.decode(column: "filter", as: String.self).utf8)),
                         group_by: try r.decode(column: "group_by", as: String?.self), created_at: iso(try r.decode(column: "created_at", as: Date.self)), updated_at: iso(try r.decode(column: "updated_at", as: Date.self)))
    }

    static func list(tenant: UUID, user: UUID, on s: any SQLDatabase) async throws -> [DMSAutoFolderOut] {
        try await s.raw("SELECT \(unsafeRaw: columns) FROM dms_saved_views WHERE tenant_id = \(bind: tenant) AND user_id = \(bind: user) ORDER BY lower(name), id").all().map(out)
    }

    static func load(_ id: UUID, tenant: UUID, user: UUID, on s: any SQLDatabase) async throws -> DMSAutoFolderOut {
        guard let row = try await s.raw("SELECT \(unsafeRaw: columns) FROM dms_saved_views WHERE tenant_id = \(bind: tenant) AND user_id = \(bind: user) AND id = \(bind: id)").first() else { throw DMSError.notFound }
        return try out(row)
    }

    static func create(_ req: Request) async throws -> DMSAutoFolderOut {
        let view = try await DMSSavedViews.create(req, grouped: true)
        return try await load(view.id, tenant: try req.requireTenant().tenantID, user: try req.requireAuth().user.id, on: try sql(req.db))
    }

    /// What is not sent stays.
    static func update(_ id: UUID, _ body: [String: DMSJSON], tenant: UUID, user: UUID, requestID: String, on db: any Database) async throws -> DMSAutoFolderOut {
        if let key = Set(body.keys).subtracting(["name", "filter", "group_by"]).sorted().first { throw DMSError.invalid(key, "unknown_field") }
        let name = try body["name"].map { try DMSSavedViews.name($0) }, filter = try body["filter"].map { try DMSSavedViews.filterJSON($0) }
        let by = try grouping(body["group_by"]), regroup = body["group_by"] != nil
        return try await dmsTransaction(db) { _, s in
            let row: (any SQLRow)?
            do {
                row = try await s.raw("""
                    UPDATE dms_saved_views SET name = COALESCE(\(bind: name)::text, name), filter = COALESCE(\(bind: filter)::text::jsonb, filter),
                      group_by = CASE WHEN \(bind: regroup) THEN \(bind: by)::text ELSE group_by END, updated_at = now()
                    WHERE tenant_id = \(bind: tenant) AND user_id = \(bind: user) AND id = \(bind: id) RETURNING id
                    """).first()
            } catch let e as any DatabaseError where e.isConstraintFailure { throw DMSSavedViews.nameTaken }
            guard row != nil else { throw DMSError.notFound }
            try await AuditLog.record(AuditEvent(action: "dms.view.updated", actor: user, tenant: tenant, subjectType: "dms.view", subjectID: id.uuidString, requestID: requestID), on: s)
            return try await load(id, tenant: tenant, user: user, on: s)
        }
    }

    // MARK: Contents

    /// The stored filter as a search. Keys and meaning are those of the document list of the web app (`overview.ts`); like there, an unreadable value is ignored.
    /// An unreadable id finds nothing instead, otherwise the folder would show too much.
    static func params(_ f: [String: String], today: String, tenant: UUID, page: HubPageRequest) -> DMSSearch.Params {
        func value(_ key: String) -> String? { f[key].flatMap { $0.isEmpty ? nil : $0 } }
        func id(_ key: String) -> UUID? { value(key).map { UUID(uuidString: $0) ?? UUID() } }
        func date(_ key: String) -> String? { value(key).flatMap { try? DMSError.date($0, key) } }
        func amount(_ key: String) -> String? {
            value(key).map { $0.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".") }.flatMap { $0.range(of: "^-?[0-9]{1,13}(\\.[0-9]{1,2})?$", options: .regularExpression) != nil ? $0 : nil }
        }
        let q = (value("q") ?? "").replacingOccurrences(of: "\0", with: "").trimmingCharacters(in: .whitespacesAndNewlines).precomposedStringWithCanonicalMapping
        var p = DMSSearch.Params(tenant: tenant, q: String(q.prefix(DMSSearch.maxQueryLength)), page: page)
        p.typeID = id("type"); p.correspondentID = id("corr")
        p.tagIDs = (value("tags") ?? "").split(separator: ",").map { UUID(uuidString: String($0)) ?? UUID() }
        p.dateFrom = date("from"); p.dateTo = date("to")
        p.trashed = value("trash") == "1"
        p.ext.kind = value("kind").flatMap { DocumentKind(rawValue: $0)?.rawValue }
        p.ext.amountMin = amount("min"); p.ext.amountMax = amount("max")
        p.ext.currency = value("cur").map { $0.uppercased() }.flatMap { $0.range(of: "^[A-Z]{3}$", options: .regularExpression) != nil ? $0 : nil }
        p.ext.source = value("source").flatMap { DMSDocumentSource(rawValue: $0)?.rawValue }
        if value("open") == "1" { p.ext.hasOpenSuggestions = true }
        switch value("due") {
        case "overdue": p.ext.dueTo = shift(today, -1)
        case "week": p.ext.dueFrom = today; p.ext.dueTo = shift(today, 6)
        case "due": p.ext.dueTo = today
        default: break
        }
        if let folder = value("folder") { p.ext.folder = folder == "inbox" ? .inbox : .folder(UUID(uuidString: folder) ?? UUID(), subfolders: true) }
        let sort = ["date": "extracted_date", "amount": "amount", "due": "due_date"][value("sort") ?? ""]
        p.sorted = sort != nil || value("order") == "asc" || p.q.isEmpty
        p.ext.sort = sort ?? "created_at"
        p.ext.descending = value("order").map { $0 != "asc" } ?? (value("sort") != "due")
        return p
    }

    private static func shift(_ day: String, _ days: Int) -> String {
        let f = ISO8601DateFormatter(); f.formatOptions = [.withFullDate]
        guard let d = f.date(from: day) else { return day }
        return f.string(from: d.addingTimeInterval(Double(days) * 86_400))
    }

    private static func today(_ raw: String?, on s: any SQLDatabase) async throws -> String {
        if let raw { return try DMSError.date(raw, "today") }
        guard let row = try await s.raw("SELECT current_date::text AS d").first() else { throw Abort(.internalServerError) }
        return try row.decode(column: "d", as: String.self)
    }

    /// The subfolders with their numbers, newest time first, otherwise by name; `none` last. Without `group_by` only the total.
    static func groups(_ id: UUID, today raw: String?, tenant: UUID, user: UUID, on db: any Database) async throws -> DMSAutoFolderGroups {
        let folder = try await load(id, tenant: tenant, user: user, on: try sql(db))
        let by = folder.group_by
        return try await db.transaction { tx in
            let s = try sql(tx)
            try await DMSSearch.prepareFuzzy(on: s)
            let p = params(folder.filter, today: try await today(raw, on: s), tenant: tenant, page: HubPageRequest(limit: 1, cursor: nil))
            let rows = try await s.raw("""
                WITH hits AS (\(DMSSearch.hitsSQL(p))), g AS (SELECT \(unsafeRaw: by.map(expression) ?? "NULL::text") AS key, count(*)::bigint AS n
                  FROM hits h JOIN dms_documents d ON d.id = h.id LEFT JOIN dms_extractions x ON x.document_id = d.id AND x.tenant_id = d.tenant_id GROUP BY 1)
                SELECT g.key, g.n, CASE \(bind: by)::text
                  WHEN 'type' THEN (SELECT t.name FROM dms_document_types t WHERE t.tenant_id = \(bind: tenant) AND t.id::text = g.key)
                  WHEN 'correspondent' THEN (SELECT c.display_name FROM contacts c WHERE c.tenant_id = \(bind: tenant) AND c.id::text = g.key)
                  ELSE g.key END AS name FROM g
                """).all()
            let time = by == "year" || by == "month"
            let items = try rows.map { r -> DMSAutoFolderGroup in
                let key = try r.decode(column: "key", as: String?.self)
                return DMSAutoFolderGroup(key: key.map { UUID(uuidString: $0)?.uuidString ?? $0 } ?? none, name: try r.decode(column: "name", as: String?.self), documents: Int(try r.decode(column: "n", as: Int64.self)))
            }.sorted { a, b in
                if (a.key == none) != (b.key == none) { return b.key == none }
                if time { return a.key > b.key }
                let (x, y) = ((a.name ?? a.key).lowercased(), (b.name ?? b.key).lowercased())
                return (x, a.key) < (y, b.key)
            }
            return DMSAutoFolderGroups(items: by == nil ? [] : items, documents: items.reduce(0) { $0 + $1.documents })
        }
    }

    /// Documents of the automatic folder or of one subfolder (`group`), in the form of the search.
    static func documents(_ id: UUID, group: String?, today raw: String?, page: HubPageRequest, tenant: UUID, user: UUID, on db: any Database) async throws -> DMSSearchPage {
        let s = try sql(db)
        let folder = try await load(id, tenant: tenant, user: user, on: s)
        var p = params(folder.filter, today: try await today(raw, on: s), tenant: tenant, page: page)
        if let group {
            guard let by = folder.group_by else { throw DMSError.invalid("group", "not_allowed") }
            guard let key = normalized(group, by: by) else { throw DMSError.invalid("group") }
            let value = expression(by)
            p.extra = key == none ? " AND (\(unsafeRaw: value)) IS NULL" : " AND (\(unsafeRaw: value)) = \(bind: key)"
        }
        return try await DMSSearch.run(p, on: db)
    }

    /// The key as the database writes it; `nil` if it cannot be one of this grouping.
    private static func normalized(_ group: String, by: String) -> String? {
        if group == none { return none }
        switch by {
        case "year": return group.range(of: "^[0-9]{4}$", options: .regularExpression) != nil ? group : nil
        case "month": return group.range(of: "^[0-9]{4}-(0[1-9]|1[0-2])$", options: .regularExpression) != nil ? group : nil
        case "kind": return DocumentKind(rawValue: group)?.rawValue
        default: return UUID(uuidString: group)?.uuidString.lowercased()
        }
    }
}
