import Vapor
import Fluent
import SQLKit
import HubCore

// Card 62A39513: the page "all documents". One list over all documents of a folder, sorted and filtered by the server, with the number of
// hits behind every filter value, the sums per currency and the month groups, readable from any position (`offset`). Built on the shared
// `TableQuery` (card 841EB776). The filter keys are the ones of the page address and of the automatic folders, so all three mean the same.

/// A set of filter values as text. Lists are comma separated.
struct DMSTableFilter: Sendable {
    static let keys: Set<String> = ["q", "type", "kind", "corr", "tags", "tagmode", "source", "state", "open", "from", "to", "min", "max", "cur", "due", "folder", "subfolders", "trash"]
    static let states = ["inbox", "review", "duplicate", "overdue", "unreadable", "kind_conflict"]
    static let dues = ["overdue", "due", "week", "month", "none"]

    var q = ""
    var types: [UUID] = [], kinds: [String] = [], correspondents: [UUID] = [], tags: [UUID] = []
    var allTags = true
    var sources: [String] = [], states: [String] = []
    var from: String?, to: String?, min: String?, max: String?, currency: String?, due: String?
    var folder: DMSFolderFilter?
    var trashed = false

    /// `strict`: a request; an unreadable value is an error. Otherwise a stored filter: an unreadable id finds nothing, other values are ignored.
    init(_ values: [String: String], strict: Bool) throws {
        func value(_ key: String) -> String? { values[key].flatMap { $0.isEmpty ? nil : $0 } }
        func list(_ key: String) -> [String] { (value(key) ?? "").split(separator: ",").map(String.init) }
        func ids(_ key: String) throws -> [UUID] {
            try list(key).map {
                if let id = UUID(uuidString: $0) { return id }
                if strict { throw DMSError.invalid(key) }
                return UUID()
            }
        }
        func oneOf(_ key: String, _ allowed: [String]) throws -> [String] {
            try list(key).filter {
                if allowed.contains($0) { return true }
                if strict { throw DMSError.invalid(key) }
                return false
            }
        }
        func read(_ key: String, _ convert: (String) -> String?) throws -> String? {
            guard let raw = value(key) else { return nil }
            if let v = convert(raw) { return v }
            if strict { throw DMSError.invalid(key) }
            return nil
        }
        func amount(_ raw: String) -> String? {
            let v = raw.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
            return v.range(of: "^-?[0-9]{1,13}(\\.[0-9]{1,2})?$", options: .regularExpression) != nil ? v : nil
        }
        q = (value("q") ?? "").replacingOccurrences(of: "\0", with: "").trimmingCharacters(in: .whitespacesAndNewlines).precomposedStringWithCanonicalMapping
        if q.count > DMSSearch.maxQueryLength {
            if strict { throw DMSError.invalid("q", "too_long") }
            q = String(q.prefix(DMSSearch.maxQueryLength))
        }
        types = try ids("type")
        kinds = try oneOf("kind", DocumentKind.allCases.map(\.rawValue))
        correspondents = try ids("corr")
        tags = try ids("tags")
        allTags = (try oneOf("tagmode", ["all", "any"])).first != "any"
        sources = try oneOf("source", DMSDocumentSource.allCases.map(\.rawValue))
        states = try oneOf("state", Self.states)
        if value("open") == "1", !states.contains("review") { states.append("review") }
        from = try read("from") { try? DMSError.date($0, "from") }
        to = try read("to") { try? DMSError.date($0, "to") }
        min = try read("min", amount)
        max = try read("max", amount)
        currency = try read("cur") { let c = $0.uppercased(); return c.range(of: "^[A-Z]{3}$", options: .regularExpression) != nil ? c : nil }
        due = try read("due") { Self.dues.contains($0) ? $0 : nil }
        if let raw = value("folder") {
            if raw == "inbox" { folder = .inbox }
            else if let id = UUID(uuidString: raw) { folder = .folder(id, subfolders: value("subfolders") != "false") }
            else if strict { throw DMSError.invalid("folder") }
            else { folder = .folder(UUID(), subfolders: true) }
        }
        trashed = value("trash") == "1"
    }
}

/// What to list: the filter of the request and, if one is open, an automatic folder (its filter narrows on top) or one of its subfolders.
struct DMSTableRequest: Sendable {
    var filter: DMSTableFilter
    var auto: UUID?
    var group: String?
    var today: String?

    static let keys = DMSTableFilter.keys.union(["auto", "group", "today"])

    init(_ values: [String: String]) throws {
        filter = try DMSTableFilter(values, strict: true)
        if let raw = values["auto"], !raw.isEmpty {
            guard let id = UUID(uuidString: raw) else { throw DMSError.invalid("auto") }
            auto = id
        }
        group = values["group"].flatMap { $0.isEmpty ? nil : $0 }
        today = try values["today"].flatMap { $0.isEmpty ? nil : $0 }.map { try DMSError.date($0, "today") }
    }
}

enum DMSTable {
    static let sortKeys = ["title", "sender", "date", "received", "amount", "due", "folder", "kind", "source", "asn", "reference", "relevance"]
    private static let sorts = ["title": "s_title", "sender": "s_sender", "date": "ddate", "received": "received", "amount": "amount", "due": "due", "folder": "s_folder",
                                "kind": "s_kind", "source": "source", "asn": "asn", "reference": "s_ref", "relevance": "score"]

    private static func list(_ values: [String]) -> String { values.joined(separator: ",") }

    /// Conditions over the columns of the rows. `match` is the column of the text search belonging to this filter.
    private static func conditions(_ f: DMSTableFilter, match: String?, today: String, faceted: Bool) -> [TableQuery.Filter] {
        var out: [TableQuery.Filter] = []
        func add(_ facet: String, _ condition: SQLQueryString) { out.append(TableQuery.Filter(faceted ? facet : nil, condition)) }
        if let match { add("q", "r.\(unsafeRaw: match)") }
        if !f.types.isEmpty || !f.kinds.isEmpty { add("kind", "r.type_id = ANY(\(bind: f.types)::uuid[]) OR r.eff_kind = ANY(string_to_array(\(bind: list(f.kinds)), ','))") }
        if !f.correspondents.isEmpty { add("correspondent", "r.corr_id = ANY(\(bind: f.correspondents)::uuid[])") }
        if !f.tags.isEmpty { add("tag", "r.tags \(unsafeRaw: f.allTags ? "@>" : "&&") \(bind: f.tags)::uuid[]") }
        if !f.sources.isEmpty { add("source", "r.source = ANY(string_to_array(\(bind: list(f.sources)), ','))") }
        if !f.states.isEmpty {
            let parts = f.states.map { stateCondition($0) }
            add("state", "\(unsafeRaw: parts.map { "(\($0))" }.joined(separator: " OR "))")
        }
        if f.from != nil || f.to != nil {
            add("year", "(\(bind: f.from)::text IS NULL OR r.ddate >= \(bind: f.from)::text::date) AND (\(bind: f.to)::text IS NULL OR r.ddate <= \(bind: f.to)::text::date)")
        }
        if f.min != nil || f.max != nil {
            add("amount", "(\(bind: f.min)::text IS NULL OR r.amount >= \(bind: f.min)::text::numeric) AND (\(bind: f.max)::text IS NULL OR r.amount <= \(bind: f.max)::text::numeric)")
        }
        if let currency = f.currency { add("currency", "r.currency = \(bind: currency)") }
        switch f.due {
        case "overdue": add("due", "r.due < \(bind: today)::text::date")
        case "due": add("due", "r.due <= \(bind: today)::text::date")
        case "week": add("due", "r.due BETWEEN \(bind: today)::text::date AND \(bind: today)::text::date + 6")
        case "month": add("due", "r.due BETWEEN \(bind: today)::text::date AND \(bind: today)::text::date + 30")
        case "none": add("due", "r.due IS NULL")
        default: break
        }
        return out
    }

    /// Fixed list, never input.
    private static func stateCondition(_ state: String) -> String {
        switch state {
        case "inbox": return "r.folder_id IS NULL"
        case "review": return "r.review"
        case "duplicate": return "r.duplicate"
        case "overdue": return "r.overdue"
        case "unreadable": return "r.status = 'quarantine'"
        default: return "r.kind_conflict IS NOT NULL"
        }
    }

    private static func overdue(_ today: String) -> SQLQueryString { "COALESCE(x.due_date < \(bind: today)::text::date, false)" }
    private static let duplicate = """
        EXISTS (SELECT 1 FROM dms_duplicates p JOIN dms_documents o ON o.tenant_id = p.tenant_id AND o.id = CASE WHEN p.document_id = d.id THEN p.duplicate_of ELSE p.document_id END
          WHERE p.tenant_id = d.tenant_id AND d.id IN (p.document_id, p.duplicate_of) AND p.state = 'open' AND o.trashed_at IS NULL)
        """
    private static let correspondentJoin = """
        LEFT JOIN LATERAL (SELECT c.id, c.display_name FROM links l JOIN contacts c ON c.tenant_id = l.tenant_id AND c.id = l.to_id
          WHERE l.tenant_id = d.tenant_id AND l.from_type = 'dms.document' AND l.from_id = d.id AND l.to_type = 'contact' AND l.kind = 'correspondent' AND l.removed_at IS NULL
          ORDER BY l.created_at, l.id LIMIT 1) co ON true
        """

    private static func match(_ f: DMSTableFilter, tenant: UUID) -> SQLQueryString? {
        guard !f.q.isEmpty else { return nil }
        var p = DMSSearch.Params(tenant: tenant, q: f.q, page: HubPageRequest(limit: 1, cursor: nil))
        p.fuzzy = true
        let tsq: SQLQueryString = "(websearch_to_tsquery('dms_german', \(bind: f.q)) || websearch_to_tsquery('dms_english', \(bind: f.q)))"
        return "(d.search_tsv @@ \(tsq) OR (\(bind: p.trigramActive)::boolean AND \(bind: f.q)::text <% d.trgm_src))"
    }

    /// The table of one request: rows of the folder (or inbox, automatic folder, subfolder), the set filters, value lists.
    private static func query(_ r: DMSTableRequest, tenant: UUID, user: UUID, on s: any SQLDatabase) async throws -> (table: TableQuery, today: String) {
        let today: String
        if let t = r.today { today = t }
        else {
            guard let row = try await s.raw("SELECT current_date::text AS d").first() else { throw Abort(.internalServerError) }
            today = try row.decode(column: "d", as: String.self)
        }
        var automatic: DMSTableFilter?
        var grouping: (expression: String, key: String)?
        if let id = r.auto {
            let folder = try await DMSAutoFolders.load(id, tenant: tenant, user: user, on: s)
            automatic = try DMSTableFilter(folder.filter, strict: false)
            if let group = r.group {
                guard let by = folder.group_by else { throw DMSError.invalid("group", "not_allowed") }
                guard let key = DMSAutoFolders.normalized(group, by: by) else { throw DMSError.invalid("group") }
                grouping = (DMSAutoFolders.expression(by), key)
            }
        } else if r.group != nil { throw DMSError.invalid("group", "not_allowed") }

        let f = r.filter
        let tsq: SQLQueryString = "(websearch_to_tsquery('dms_german', \(bind: f.q)) || websearch_to_tsquery('dms_english', \(bind: f.q)))"
        let own = match(f, tenant: tenant), stored = automatic.flatMap { match($0, tenant: tenant) }
        var rows: SQLQueryString = """
            SELECT d.id, lower(d.title) AS s_title, d.title, d.rev, lower(co.display_name) AS s_sender, upper(co.id::text) AS corr_key, co.id AS corr_id, co.display_name AS corr_name,
              COALESCE(d.doc_date, x.extracted_date) AS ddate, to_char(COALESCE(d.doc_date, x.extracted_date), 'YYYY') AS year, d.created_at AS received,
              x.amount, x.currency, x.due_date AS due, lower(fo.name) AS s_folder, d.folder_id, d.source, d.asn, lower(x.reference) AS s_ref, d.status, d.kind_conflict,
              d.document_type_id AS type_id, \(unsafeRaw: DMSKinds.effective) AS eff_kind,
              COALESCE(upper(d.document_type_id::text), 'kind:' || x.kind) AS kind_key, COALESCE(t.name, 'kind:' || x.kind) AS kind_label, lower(COALESCE(t.name, x.kind)) AS s_kind,
              ARRAY(SELECT g.tag_id FROM dms_document_tags g WHERE g.tenant_id = d.tenant_id AND g.document_id = d.id) AS tags,
              EXISTS (SELECT 1 FROM dms_suggestions g WHERE g.tenant_id = d.tenant_id AND g.document_id = d.id AND g.state = 'open') AS review,
              \(unsafeRaw: duplicate) AS duplicate,
              \(overdue(today)) AS overdue
            """
        if let own { rows += ", \(own) AS m0, (CASE WHEN d.search_tsv @@ \(tsq) THEN 1 + ts_rank_cd('{0.1, 0.2, 0.4, 1.0}', d.search_tsv, \(tsq), 32) ELSE word_similarity(\(bind: f.q)::text, d.trgm_src) END)::float8 AS score" }
        else { rows += ", 0::float8 AS score" }
        if let stored { rows += ", \(stored) AS m1" }
        if let grouping { rows += ", (\(unsafeRaw: grouping.expression)) AS grp" }
        rows += """
             FROM dms_documents d \(unsafeRaw: DMSDocuments.extractionJoin)
            LEFT JOIN dms_document_types t ON t.tenant_id = d.tenant_id AND t.id = d.document_type_id
            LEFT JOIN dms_folders fo ON fo.tenant_id = d.tenant_id AND fo.id = d.folder_id
            \(unsafeRaw: correspondentJoin)
            WHERE d.tenant_id = \(bind: tenant) AND d.trashed_at \(unsafeRaw: (f.trashed || automatic?.trashed == true) ? "IS NOT NULL" : "IS NULL")
            """
        for folder in [f.folder, automatic?.folder].compactMap({ $0 }) { rows += folder.condition }

        var filters = conditions(f, match: own == nil ? nil : "m0", today: today, faceted: true)
        if let automatic { filters += conditions(automatic, match: stored == nil ? nil : "m1", today: today, faceted: false) }
        if let grouping {
            filters.append(TableQuery.Filter(nil, grouping.key == DMSAutoFolders.none ? "r.grp IS NULL" : "r.grp = \(bind: grouping.key)"))
        }
        let facets = [TableQuery.Facet("kind", value: "kind_key", label: "kind_label"), TableQuery.Facet("correspondent", value: "corr_key", label: "corr_name"),
                        TableQuery.Facet("source", value: "source"), TableQuery.Facet("year", value: "year"), TableQuery.Facet("currency", value: "currency")]
        let table = TableQuery(rows: rows, filters: filters, sorts: sorts, defaultSort: own == nil ? ("date", true) : ("relevance", true), tiebreak: "received DESC, id", facets: facets)
        return (table, today)
    }

    private static func extras(page: TableQuery.Page, tenant: UUID, facets: Bool, groups: Bool, table: TableQuery) -> [TableQuery.Extra] {
        var out: [TableQuery.Extra] = [TableQuery.Extra("all") { _ in "(SELECT count(*) FROM base)" }]
        out.append(TableQuery.Extra("sums") { condition in
            """
            (SELECT coalesce(json_agg(json_build_object('currency', currency, 'sum', s::text, 'count', n) ORDER BY currency NULLS LAST), '[]'::json)
              FROM (SELECT currency, sum(amount) AS s, count(*) AS n FROM base WHERE \(unsafeRaw: condition) AND amount IS NOT NULL GROUP BY currency) a)
            """
        })
        let key = page.sort ?? table.defaultSort.key
        if groups, key == "date" || key == "received" {
            let column = key == "date" ? "ddate" : "received"
            let direction = (page.descending ?? (page.sort == nil ? table.defaultSort.descending : false)) ? "DESC" : "ASC"
            out.append(TableQuery.Extra("groups") { condition in
                """
                (SELECT coalesce(json_agg(json_build_object('key', k, 'count', n, 'sums', sums) ORDER BY k \(unsafeRaw: direction) NULLS LAST), '[]'::json)
                  FROM (SELECT k, sum(n)::bigint AS n, coalesce(json_agg(json_build_object('currency', currency, 'sum', s::text, 'count', c) ORDER BY currency NULLS LAST) FILTER (WHERE c > 0), '[]'::json) AS sums
                        FROM (SELECT to_char(\(unsafeRaw: column), 'YYYY-MM') AS k, currency, count(*) AS n, sum(amount) AS s, count(amount) AS c FROM base WHERE \(unsafeRaw: condition) GROUP BY 1, 2) a
                        GROUP BY k) b)
                """
            })
        }
        guard facets else { return out }
        out.append(TableQuery.Extra("tag_values", facet: "tag") { condition in
            """
            (SELECT coalesce(json_agg(json_build_object('value', upper(t.id::text), 'label', t.name, 'count', a.c) ORDER BY lower(t.name), t.id), '[]'::json)
              FROM (SELECT unnest(tags) AS tag_id, count(*) AS c FROM base WHERE \(unsafeRaw: condition) GROUP BY 1) a
              JOIN dms_tags t ON t.tenant_id = \(bind: tenant) AND t.id = a.tag_id)
            """
        })
        out.append(TableQuery.Extra("state_values", facet: "state") { condition in
            let values = DMSTableFilter.states.map { "SELECT '\($0)' AS value, count(*) AS count FROM base r WHERE (\(condition)) AND (\(stateCondition($0)))" }
            return "(SELECT coalesce(json_agg(v) FILTER (WHERE v.count > 0), '[]'::json) FROM (\(unsafeRaw: values.joined(separator: " UNION ALL "))) v)"
        })
        return out
    }

    /// One document as the list shows it (alias `r` = dms_documents).
    private static func item(_ q: String, today: String) -> SQLQueryString {
        var s: SQLQueryString = """
            jsonb_build_object('id', upper(r.id::text), 'title', r.title, 'rev', r.rev, 'status', r.status, 'received_at', r.created_at,
              'kind_id', upper(r.document_type_id::text), 'folder_id', upper(r.folder_id::text), 'source', r.source, 'asn', r.asn,
              'tag_ids', ARRAY(SELECT upper(g.tag_id::text) FROM dms_document_tags g WHERE g.tenant_id = r.tenant_id AND g.document_id = r.id ORDER BY 1),
              'has_thumbnail', EXISTS (SELECT 1 FROM dms_document_files f WHERE f.tenant_id = r.tenant_id AND f.document_id = r.id AND f.role = 'thumbnail'),
              'open_suggestions', (SELECT count(*) FROM dms_suggestions g WHERE g.tenant_id = r.tenant_id AND g.document_id = r.id AND g.state = 'open'),
              'duplicate', (SELECT \(unsafeRaw: duplicate) FROM (SELECT r.id, r.tenant_id) d)
            ) || (SELECT jsonb_build_object('date', COALESCE(r.doc_date, x.extracted_date), 'amount', x.amount::text, 'currency', x.currency, 'due_date', x.due_date,
              'reference', x.reference, 'overdue', \(overdue(today)),
              'kind_uncertain', r.document_type_id IS NULL AND COALESCE(NOT x.kind_certain, false), 'detected_kind', r.kind_conflict,
              'kind', COALESCE((SELECT CASE WHEN ot.counts_as = 'invoice' AND x.kind = 'credit_note' THEN x.kind ELSE ot.counts_as END FROM dms_document_types ot
                 WHERE ot.tenant_id = r.tenant_id AND ot.id = r.document_type_id), x.kind),
              'correspondent_id', upper(co.id::text), 'correspondent', co.display_name)
              FROM (SELECT r.id, r.tenant_id) d \(unsafeRaw: DMSDocuments.extractionJoin) \(unsafeRaw: correspondentJoin))
            """
        if !q.isEmpty {
            let tsq: SQLQueryString = "(websearch_to_tsquery('dms_german', \(bind: q)) || websearch_to_tsquery('dms_english', \(bind: q)))"
            let options = "StartSel=\(DMSSearch.startMark), StopSel=\(DMSSearch.endMark), MaxFragments=1, MaxWords=20, MinWords=8"
            s += """
                 || jsonb_build_object('snippet', (SELECT ts_headline((CASE t.lang WHEN 'en' THEN 'dms_english' ELSE 'dms_german' END)::regconfig, left(t.text, 100000), \(tsq), \(bind: options)::text)
                      FROM dms_document_texts t WHERE t.document_id = r.id AND t.tenant_id = r.tenant_id ORDER BY t.version DESC LIMIT 1))
                """
        }
        return s
    }

    /// The answer as JSON text: `items`, `total`, `all`, `has_more`, `next_offset`, `sums` and, on request, `facets`, `tag_values`, `state_values`, `groups`.
    static func list(_ r: DMSTableRequest, page: TableQuery.Page, groups: Bool, tenant: UUID, user: UUID, on db: any Database) async throws -> String {
        try await db.transaction { tx in
            let s = try sql(tx)
            try await DMSSearch.prepareFuzzy(on: s)
            var (table, today) = try await query(r, tenant: tenant, user: user, on: s)
            table.extras = extras(page: page, tenant: tenant, facets: page.facets, groups: groups, table: table)
            return try await table.json(page: page, item: item(r.filter.q, today: today), table: "dms_documents", on: s)
        }
    }

    /// Every hit as a target of a bulk change: "select all" remembers the filter and means all of them.
    static func selection(_ r: DMSTableRequest, tenant: UUID, user: UUID, on db: any Database) async throws -> [DMSSelectionItem] {
        try await db.transaction { tx in
            let s = try sql(tx)
            try await DMSSearch.prepareFuzzy(on: s)
            let table = try await query(r, tenant: tenant, user: user, on: s).table
            return try await table.hits(select: "h.id, h.rev, h.title", sort: "date", descending: true, on: s).map {
                DMSSelectionItem(id: try $0.decode(column: "id", as: UUID.self), rev: Int(try $0.decode(column: "rev", as: Int32.self)), title: try $0.decode(column: "title", as: String.self))
            }
        }
    }
}

extension Request {
    /// The filter keys of the table from the query string.
    func dmsTableRequest() throws -> DMSTableRequest {
        var values: [String: String] = [:]
        for key in DMSTableRequest.keys {
            let all = queryValues(key)
            if !all.isEmpty { values[key] = all.joined(separator: ",") }
        }
        return try DMSTableRequest(values)
    }
}
