import Vapor
import Fluent
import SQLKit
import HubCore

// Card E6DED770: the inbox = documents without folder, one bundled and reasoned proposal per document. Reading only; nothing here changes data.
// Learning is computed at read time, so what was just filed applies to the documents still waiting.

struct DMSProposal: Content, Sendable {
    struct Folder: Content, Sendable { let id: UUID; let path: String; let reason: String; let source: String }
    struct Reference: Content, Sendable { let id: UUID; let name: String; let reason: String }
    struct Day: Content, Sendable { let value: String; let reason: String }
    var folder: Folder?
    var type: Reference?
    var correspondent: Reference?
    var date: Day?
}

struct DMSInboxQuestion: Content, Sendable {
    struct Choice: Content, Sendable { let value: String; let label: String }
    let field: String
    let text: String
    let choices: [Choice]
}

struct DMSInboxDuplicate: Content, Sendable { let document_id: UUID; let title: String; let reason: String }
struct DMSInboxError: Content, Sendable { let code: String; let text: String; let action: String }

struct DMSInboxItem: Content, Sendable {
    let id: UUID
    let title: String
    let rev: Int
    let received_at: String
    let new: Bool
    let group: String
    let doc_date: String?
    let document_type_id: UUID?
    let correspondent_id: UUID?
    let proposal: DMSProposal
    let other_folders: [DMSProposal.Folder]
    let questions: [DMSInboxQuestion]
    let duplicate: DMSInboxDuplicate?
    let error: DMSInboxError?
}

struct DMSInboxStack: Content, Sendable {
    struct Member: Content, Sendable { let id: UUID; let rev: Int }
    let correspondent_id: UUID
    let name: String
    let count: Int
    let documents: [Member]
    let folder: DMSProposal.Folder?
}

struct DMSInboxSource: Content, Sendable { let id: UUID; let name: String; let kind: String; let since: String?; let reason: String }

struct DMSInboxOut: Content, Sendable {
    let total: Int
    let groups: [String: Int]
    let items: [DMSInboxItem]
    let next_cursor: String?
    let stacks: [DMSInboxStack]
    /// Only for people who may see mailboxes and scan folders.
    let sources: [DMSInboxSource]?
}

enum DMSInbox {
    static let groupOrder = ["ready", "check", "no_folder", "reading", "unreadable"]

    struct Suggestion { let id: UUID; let kind: String; let value: [String: String]; let source: String; let reason: String; let rule: UUID?; let confidence: Double }

    struct Doc {
        let id: UUID
        let title: String
        let rev: Int
        let received: Date
        let receivedText: String
        let date: String?
        let type: UUID?
        let correspondent: UUID?
        let tags: Set<UUID>
        let isNew: Bool
        let ingestState: String?
        let errorCode: String?
        let jobState: String?
        let factDates: [String]
        let extractedDate: String?
        let kindUncertain: Bool
    }

    /// Everything the proposals are made of, loaded once per request.
    struct Context {
        var docs: [Doc] = []
        var suggestions: [UUID: [Suggestion]] = [:]
        var tree = DMSFolders.Tree([])
        var contacts: [UUID: String] = [:]
        var types: [UUID: String] = [:]
        var rules: [RuleDefinition] = []
        var latest: [UUID: UUID] = [:]
        var bySender: [UUID: [UUID: Int]] = [:]
        var byType: [UUID: [UUID: Int]] = [:]
        var mappings: [(kind: String, source: UUID, folder: UUID)] = []
        var duplicates: [UUID: DMSInboxDuplicate] = [:]
    }

    private static func strings(_ text: String) -> [String: String] { (try? JSONDecoder().decode([String: String].self, from: Data(text.utf8))) ?? [:] }

    static func load(tenant: UUID, user: UUID, only: [UUID]? = nil, on s: any SQLDatabase) async throws -> Context {
        var c = Context()
        c.docs = try await s.raw("""
            SELECT d.id, d.title, d.rev, d.received_at, d.received_at::text AS received_text, d.doc_date::text AS doc_date, d.document_type_id,
              (SELECT l.to_id FROM links l WHERE l.tenant_id = d.tenant_id AND l.from_type = 'dms.document' AND l.from_id = d.id AND l.to_type = 'contact'
                 AND l.kind = 'correspondent' AND l.removed_at IS NULL ORDER BY l.created_at, l.id LIMIT 1) AS correspondent_id,
              COALESCE((SELECT array_agg(t.tag_id) FROM dms_document_tags t WHERE t.tenant_id = d.tenant_id AND t.document_id = d.id), ARRAY[]::uuid[]) AS tag_ids,
              NOT EXISTS (SELECT 1 FROM dms_document_seen v WHERE v.user_id = \(bind: user) AND v.document_id = d.id) AS is_new,
              i.state AS ingest_state, i.error_code, (SELECT j.state FROM jobs j WHERE j.id = i.job_id) AS job_state,
              COALESCE((SELECT array_agg(DISTINCT f->>'value') FROM jsonb_array_elements(x.facts) f WHERE f->>'type' = 'date'), ARRAY[]::text[]) AS fact_dates,
              x.extracted_date::text AS extracted_date, COALESCE(x.kind <> 'other' AND NOT x.kind_certain, false) AS kind_uncertain
            FROM dms_documents d
            LEFT JOIN LATERAL (SELECT g.state, g.error_code, g.job_id FROM dms_ingest_items g WHERE g.tenant_id = d.tenant_id AND g.document_id = d.id
              ORDER BY g.created_at DESC, g.id DESC LIMIT 1) i ON true
            LEFT JOIN dms_extractions x ON x.tenant_id = d.tenant_id AND x.document_id = d.id
            WHERE d.tenant_id = \(bind: tenant) AND d.trashed_at IS NULL AND d.folder_id IS NULL
              AND (\(bind: only == nil) OR d.id = ANY(\(bind: only ?? [])::uuid[]))
            ORDER BY d.received_at DESC, d.id DESC
            """).all().map { r in
            Doc(id: try r.decode(column: "id", as: UUID.self), title: try r.decode(column: "title", as: String.self), rev: Int(try r.decode(column: "rev", as: Int32.self)),
                received: try r.decode(column: "received_at", as: Date.self), receivedText: try r.decode(column: "received_text", as: String.self),
                date: try r.decode(column: "doc_date", as: String?.self), type: try r.decode(column: "document_type_id", as: UUID?.self),
                correspondent: try r.decode(column: "correspondent_id", as: UUID?.self), tags: Set(try r.decode(column: "tag_ids", as: [UUID].self)),
                isNew: try r.decode(column: "is_new", as: Bool.self), ingestState: try r.decode(column: "ingest_state", as: String?.self),
                errorCode: try r.decode(column: "error_code", as: String?.self), jobState: try r.decode(column: "job_state", as: String?.self),
                factDates: try r.decode(column: "fact_dates", as: [String].self).sorted(), extractedDate: try r.decode(column: "extracted_date", as: String?.self),
                kindUncertain: try r.decode(column: "kind_uncertain", as: Bool.self))
        }
        let ids = c.docs.map(\.id)
        c.tree = try await DMSFolders.tree(tenant: tenant, on: s)
        c.rules = try await DMSRules.active(tenant: tenant, on: s)
        for r in try await s.raw("""
            SELECT id, document_id, kind, value::text AS value, source, reason, rule_id, confidence::float8 AS confidence FROM dms_suggestions
            WHERE tenant_id = \(bind: tenant) AND state = 'open' AND document_id = ANY(\(bind: ids)::uuid[]) ORDER BY confidence DESC, created_at, id
            """).all() {
            c.suggestions[try r.decode(column: "document_id", as: UUID.self), default: []].append(
                Suggestion(id: try r.decode(column: "id", as: UUID.self), kind: try r.decode(column: "kind", as: String.self), value: strings(try r.decode(column: "value", as: String.self)),
                           source: try r.decode(column: "source", as: String.self), reason: try r.decode(column: "reason", as: String.self),
                           rule: try r.decode(column: "rule_id", as: UUID?.self), confidence: try r.decode(column: "confidence", as: Double.self)))
        }
        // learned: where documents of a sender or a type were filed; the latest filing of a sender wins over the habit
        for r in try await s.raw("""
            SELECT l.to_id AS sender, d.folder_id, count(*)::bigint AS n FROM dms_documents d
            JOIN links l ON l.tenant_id = d.tenant_id AND l.from_type = 'dms.document' AND l.from_id = d.id AND l.to_type = 'contact' AND l.kind = 'correspondent' AND l.removed_at IS NULL
            WHERE d.tenant_id = \(bind: tenant) AND d.trashed_at IS NULL AND d.folder_id IS NOT NULL GROUP BY l.to_id, d.folder_id
            """).all() {
            c.bySender[try r.decode(column: "sender", as: UUID.self), default: [:]][try r.decode(column: "folder_id", as: UUID.self)] = Int(try r.decode(column: "n", as: Int64.self))
        }
        for r in try await s.raw("""
            SELECT DISTINCT ON (l.to_id) l.to_id AS sender, d.folder_id FROM dms_filings g
            JOIN dms_filing_items i ON i.tenant_id = g.tenant_id AND i.filing_id = g.id
            JOIN dms_documents d ON d.tenant_id = i.tenant_id AND d.id = i.document_id AND d.folder_id = i.folder_id AND d.trashed_at IS NULL
            JOIN links l ON l.tenant_id = d.tenant_id AND l.from_type = 'dms.document' AND l.from_id = d.id AND l.to_type = 'contact' AND l.kind = 'correspondent' AND l.removed_at IS NULL
            WHERE g.tenant_id = \(bind: tenant) AND g.undone_at IS NULL AND g.created_by IS NOT NULL ORDER BY l.to_id, g.created_at DESC, g.id DESC
            """).all() {
            c.latest[try r.decode(column: "sender", as: UUID.self)] = try r.decode(column: "folder_id", as: UUID.self)
        }
        for r in try await s.raw("""
            SELECT document_type_id, folder_id, count(*)::bigint AS n FROM dms_documents
            WHERE tenant_id = \(bind: tenant) AND trashed_at IS NULL AND folder_id IS NOT NULL AND document_type_id IS NOT NULL GROUP BY document_type_id, folder_id
            """).all() {
            c.byType[try r.decode(column: "document_type_id", as: UUID.self), default: [:]][try r.decode(column: "folder_id", as: UUID.self)] = Int(try r.decode(column: "n", as: Int64.self))
        }
        c.mappings = try await s.raw("""
            SELECT CASE WHEN correspondent_id IS NOT NULL THEN 'correspondent' WHEN document_type_id IS NOT NULL THEN 'type' WHEN tag_id IS NOT NULL THEN 'tag' END AS kind,
              COALESCE(correspondent_id, document_type_id, tag_id) AS source, folder_id FROM dms_folder_mappings
            WHERE tenant_id = \(bind: tenant) AND COALESCE(correspondent_id, document_type_id, tag_id) IS NOT NULL ORDER BY position
            """).all().map { (try $0.decode(column: "kind", as: String.self), try $0.decode(column: "source", as: UUID.self), try $0.decode(column: "folder_id", as: UUID.self)) }

        var senders = Set(c.docs.compactMap(\.correspondent))
        for list in c.suggestions.values { for g in list where g.kind == "correspondent" { if let id = g.value["contact_id"].flatMap(UUID.init(uuidString:)) { senders.insert(id) } } }
        c.contacts = Dictionary(try await s.raw("SELECT id, display_name FROM contacts WHERE tenant_id = \(bind: tenant) AND id = ANY(\(bind: Array(senders))::uuid[]) AND deleted_at IS NULL AND merged_into IS NULL").all()
            .map { (try $0.decode(column: "id", as: UUID.self), try $0.decode(column: "display_name", as: String.self)) }) { a, _ in a }
        c.types = Dictionary(try await s.raw("SELECT id, name FROM dms_document_types WHERE tenant_id = \(bind: tenant)").all()
            .map { (try $0.decode(column: "id", as: UUID.self), try $0.decode(column: "name", as: String.self)) }) { a, _ in a }

        // "maybe twice": what the classification found, and the same file uploaded again
        for r in try await s.raw("""
            SELECT DISTINCT ON (p.document_id) p.document_id, p.duplicate_of, o.title, p.method FROM (
              SELECT document_id, duplicate_of, method FROM dms_duplicates WHERE tenant_id = \(bind: tenant) AND state = 'open' AND document_id = ANY(\(bind: ids)::uuid[])
              UNION ALL
              SELECT a.document_id, b.document_id, 'sha256' FROM dms_document_files a
              JOIN dms_document_files b ON b.tenant_id = a.tenant_id AND b.role = 'original' AND b.sha256 = a.sha256 AND b.document_id <> a.document_id
              JOIN dms_documents na ON na.id = a.document_id JOIN dms_documents nb ON nb.id = b.document_id AND (nb.created_at, nb.id) < (na.created_at, na.id)
              WHERE a.tenant_id = \(bind: tenant) AND a.role = 'original' AND a.document_id = ANY(\(bind: ids)::uuid[])
                AND NOT EXISTS (SELECT 1 FROM dms_duplicates x WHERE x.tenant_id = a.tenant_id AND x.document_id = a.document_id AND x.duplicate_of = b.document_id AND x.state <> 'open')
            ) p JOIN dms_documents o ON o.tenant_id = \(bind: tenant) AND o.id = p.duplicate_of AND o.trashed_at IS NULL
            ORDER BY p.document_id, p.method
            """).all() {
            let method = try r.decode(column: "method", as: String.self)
            let reason = method == "sha256" ? "Dieselbe Datei liegt schon vor." : method == "text_hash" ? "Der Text ist wortgleich." : "Der Inhalt ist sehr ähnlich."
            c.duplicates[try r.decode(column: "document_id", as: UUID.self)] = DMSInboxDuplicate(document_id: try r.decode(column: "duplicate_of", as: UUID.self),
                                                                                              title: try r.decode(column: "title", as: String.self), reason: reason)
        }
        return c
    }

    // MARK: One document

    static func readError(_ d: Doc) -> DMSInboxError? {
        let code: String
        if d.ingestState == "failed_permanent" { code = d.errorCode ?? "ocr_failed" }
        else if d.ingestState == "ocr_queued" && d.jobState == "failed_permanent" { code = "lease_expired" }
        else { return nil }
        let (text, action): (String, String)
        switch code {
        case "pdf_encrypted": (text, action) = ("Die PDF ist mit einem Passwort geschützt. Mit dem Passwort kann sie gelesen werden.", "password")
        case "input_invalid": (text, action) = ("Die Datei ist beschädigt oder kein lesbares Dokument. Du kannst sie von Hand ablegen.", "file_manually")
        case "too_many_pages": (text, action) = ("Das Dokument hat zu viele Seiten zum automatischen Lesen. Du kannst es von Hand ablegen.", "file_manually")
        case "original_missing": (text, action) = ("Die Originaldatei fehlt im Speicher. Lade sie bitte neu hoch.", "file_manually")
        case "storage_quota_exceeded": (text, action) = ("Der Speicher ist voll. Nach dem Freigeben von Platz noch einmal lesen.", "retry")
        case "ocr_timeout": (text, action) = ("Das Lesen hat zu lange gedauert. Du kannst es noch einmal versuchen.", "retry")
        default: (text, action) = ("Beim Lesen ist ein Fehler aufgetreten. Du kannst es noch einmal versuchen.", "retry")
        }
        return DMSInboxError(code: code, text: text, action: action)
    }

    private static func id(_ g: Suggestion, _ key: String) -> UUID? { g.value[key].flatMap(UUID.init(uuidString:)) }

    static func senderOf(_ d: Doc, _ c: Context) -> UUID? {
        d.correspondent ?? c.suggestions[d.id, default: []].lazy.filter { $0.kind == "correspondent" }.compactMap { id($0, "contact_id") }.first { c.contacts[$0] != nil }
    }

    private static func explain(_ g: Suggestion, _ c: Context, fallback: String) -> String {
        switch g.source {
        case "rule": return "Deine Regel „\(c.rules.first { $0.id == g.rule }?.name ?? "ohne Namen")“ passt."
        case "ai": return "Assistent: \(g.reason)"
        case "contact_match": return "Der Absender steht auf dem Dokument."
        default: return fallback
        }
    }

    private static func ranked(_ counts: [UUID: Int], _ tree: DMSFolders.Tree) -> [(UUID, Int)] {
        counts.sorted { ($0.value, tree.path($1.key)) > ($1.value, tree.path($0.key)) }.map { ($0.key, $0.value) }
    }

    /// Best first: rule, learned by sender, assistant, automatic folder assignment, habit of the document type.
    static func folders(_ d: Doc, _ c: Context) -> [DMSProposal.Folder] {
        var out: [DMSProposal.Folder] = []
        func add(_ folder: UUID, _ source: String, _ reason: String) {
            guard c.tree.depth(folder) > 0, !out.contains(where: { $0.id == folder }) else { return }
            out.append(DMSProposal.Folder(id: folder, path: c.tree.path(folder), reason: reason, source: source))
        }
        let open = c.suggestions[d.id, default: []].filter { $0.kind == "folder" }
        let sender = senderOf(d, c), name = sender.flatMap { c.contacts[$0] }
        for g in open where g.source == "rule" { if let f = id(g, "folder_id") { add(f, "rule", explain(g, c, fallback: g.reason)) } }
        if let sender {
            for rule in c.rules where rule.conditions.conditions.count == 1 && rule.conditions.conditions[0].type == "correspondent_is"
                && rule.conditions.conditions[0].value.flatMap(UUID.init(uuidString:)) == sender {
                if let f = rule.actions.folder_id { add(f, "rule", "Deine Regel „\(rule.name)“ passt zu diesem Absender.") }
            }
        }
        if let sender, let name {
            let counts = c.bySender[sender] ?? [:]
            if let f = c.latest[sender] { add(f, "learned", "Von \(name) wurde zuletzt nach „\(c.tree.path(f))“ abgelegt (\(counts[f] ?? 1) Dokumente dort).") }
            for (f, n) in ranked(counts, c.tree) { add(f, "learned", "Von \(name) liegen \(n) Dokumente in „\(c.tree.path(f))“.") }
        }
        for g in open where g.source != "rule" { if let f = id(g, "folder_id") { add(f, g.source, explain(g, c, fallback: g.reason)) } }
        for m in c.mappings {
            if m.kind == "correspondent", m.source == sender, let name { add(m.folder, "mapping", "Für \(name) ist dieser Ordner hinterlegt.") }
            if m.kind == "type", m.source == d.type, let t = c.types[m.source] { add(m.folder, "mapping", "Für die Dokumentart \(t) ist dieser Ordner hinterlegt.") }
            if m.kind == "tag", d.tags.contains(m.source) { add(m.folder, "mapping", "Für ein Schlagwort dieses Dokuments ist dieser Ordner hinterlegt.") }
        }
        let type = d.type ?? c.suggestions[d.id, default: []].lazy.filter { $0.kind == "type" }.compactMap { id($0, "document_type_id") }.first
        if let type, let t = c.types[type] {
            for (f, _) in ranked(c.byType[type] ?? [:], c.tree) { add(f, "learned", "\(t) liegt meistens in „\(c.tree.path(f))“.") }
        }
        return out
    }

    static func proposal(_ d: Doc, _ c: Context, folder: DMSProposal.Folder?) -> DMSProposal {
        let open = c.suggestions[d.id, default: []]
        var p = DMSProposal(folder: folder)
        if d.type == nil, let (g, t) = open.lazy.filter({ $0.kind == "type" }).compactMap({ g in id(g, "document_type_id").map { (g, $0) } }).first, let name = c.types[t] {
            p.type = .init(id: t, name: name, reason: explain(g, c, fallback: "Aus dem Text erkannt."))
        }
        if d.correspondent == nil, let (g, k) = open.lazy.filter({ $0.kind == "correspondent" }).compactMap({ g in id(g, "contact_id").map { (g, $0) } }).first, let name = c.contacts[k] {
            p.correspondent = .init(id: k, name: name, reason: explain(g, c, fallback: "Der Absender steht auf dem Dokument."))
        }
        if d.date == nil {
            if let g = open.first(where: { $0.kind == "date" }), let value = g.value["doc_date"] { p.date = .init(value: value, reason: explain(g, c, fallback: "Belegdatum aus dem Text.")) }
            else if let value = d.extractedDate { p.date = .init(value: value, reason: "Belegdatum aus dem Text.") }
        }
        return p
    }

    private static func german(_ iso: String) -> String {
        let parts = iso.split(separator: "-")
        return parts.count == 3 ? "\(parts[2]).\(parts[1]).\(parts[0])" : iso
    }

    static func questions(_ d: Doc, _ c: Context, proposal p: DMSProposal) -> [DMSInboxQuestion] {
        var out: [DMSInboxQuestion] = []
        let open = c.suggestions[d.id, default: []]
        if d.date == nil, d.factDates.count > 1 {
            let count = d.factDates.count == 2 ? "zwei" : "mehrere"
            out.append(.init(field: "doc_date", text: "Auf dem Papier stehen \(count) Daten. Welches gilt?", choices: d.factDates.prefix(4).map { .init(value: $0, label: german($0)) }))
        }
        if d.kindUncertain, let t = p.type {
            out.append(.init(field: "document_type_id", text: "Ist das wirklich die Dokumentart „\(t.name)“?", choices: [.init(value: t.id.uuidString.lowercased(), label: t.name)]))
        }
        let senders = open.filter { $0.kind == "correspondent" }.compactMap { id($0, "contact_id") }.filter { c.contacts[$0] != nil }
        if d.correspondent == nil, Set(senders).count > 1 {
            out.append(.init(field: "correspondent_id", text: "Wer ist der Absender?", choices: Set(senders).map { .init(value: $0.uuidString.lowercased(), label: c.contacts[$0] ?? "") }
                .sorted { $0.label < $1.label }))
        }
        let ruled = Set(open.filter { $0.kind == "folder" && $0.source == "rule" }.compactMap { id($0, "folder_id") }.filter { c.tree.depth($0) > 0 })
        if ruled.count > 1 {
            out.append(.init(field: "folder_id", text: "Zwei Regeln nennen verschiedene Ordner. Welcher gilt?",
                             choices: ruled.map { .init(value: $0.uuidString.lowercased(), label: c.tree.path($0)) }.sorted { $0.label < $1.label }))
        }
        return out
    }

    static func item(_ d: Doc, _ c: Context) -> DMSInboxItem {
        let candidates = folders(d, c), error = readError(d)
        let reading = error == nil && d.ingestState != nil && d.ingestState != "done"
        let p = proposal(d, c, folder: candidates.first)
        let q = reading ? [] : questions(d, c, proposal: p)
        let group = error != nil ? "unreadable" : reading ? "reading" : candidates.isEmpty ? "no_folder" : q.isEmpty ? "ready" : "check"
        return DMSInboxItem(id: d.id, title: d.title, rev: d.rev, received_at: iso(d.received), new: d.isNew, group: group, doc_date: d.date, document_type_id: d.type,
                            correspondent_id: d.correspondent, proposal: p, other_folders: Array(candidates.dropFirst().prefix(3)), questions: q,
                            duplicate: c.duplicates[d.id], error: error)
    }

    // MARK: The list

    private static func sourceReason(_ code: String) -> String {
        if code.contains("auth") || code.contains("login") { return "Die Anmeldung wird abgelehnt. Bitte neu anmelden. Es geht nichts verloren." }
        return "Der Abruf schlägt fehl. Es geht nichts verloren: Beim nächsten erfolgreichen Lauf wird alles nachgeholt."
    }

    static func list(tenant: UUID, user: UUID, page: HubPageRequest, withSources: Bool, on db: any Database) async throws -> DMSInboxOut {
        let s = try sql(db)
        let c = try await load(tenant: tenant, user: user, on: s)
        // `c.docs` is newest first; the stable sort by group keeps that inside a group
        let all = c.docs.map { (doc: $0, item: item($0, c)) }.enumerated()
            .sorted { (groupOrder.firstIndex(of: $0.element.item.group) ?? 0, $0.offset) < (groupOrder.firstIndex(of: $1.element.item.group) ?? 0, $1.offset) }.map(\.element)

        // cursor: the position after the last document of the page, found again by id (or by group and time when it was filed meanwhile)
        func key(_ e: (doc: Doc, item: DMSInboxItem)) -> String { "\(groupOrder.firstIndex(of: e.item.group) ?? 0)|\(e.doc.receivedText)" }
        var start = 0
        if let cursor = page.cursor {
            if let i = all.firstIndex(where: { $0.doc.id == cursor.id && key($0) == cursor.createdAt }) { start = i + 1 }
            else {
                let parts = cursor.createdAt.split(separator: "|", maxSplits: 1).map(String.init)
                let rank = Int(parts.first ?? "") ?? 0, time = parts.count > 1 ? parts[1] : ""
                start = all.firstIndex { let r = groupOrder.firstIndex(of: $0.item.group) ?? 0; return r > rank || (r == rank && $0.doc.receivedText < time) } ?? all.count
            }
        }
        let rest = Array(all.dropFirst(start).prefix(page.limit + 1))
        let paged = HubPage(fetched: rest.map(\.item), limit: page.limit, cursorOf: { last in
            PageCursor(createdAt: rest.first { $0.doc.id == last.id }.map(key) ?? "", id: last.id)
        }, total: nil)

        var members: [UUID: [DMSInboxItem]] = [:]
        for e in all where e.item.group != "reading" && e.item.group != "unreadable" {
            if let sender = senderOf(e.doc, c), c.contacts[sender] != nil { members[sender, default: []].append(e.item) }
        }
        let stacks = members.filter { $0.value.count > 1 }.map { sender, list -> DMSInboxStack in
            let proposed = list.compactMap(\.proposal.folder)
            let counts = Dictionary(grouping: proposed, by: \.id)
            let common = counts.values.max { ($0.count, $1[0].path) < ($1.count, $0[0].path) }?.first
            return DMSInboxStack(correspondent_id: sender, name: c.contacts[sender] ?? "", count: list.count, documents: list.map { .init(id: $0.id, rev: $0.rev) }, folder: common)
        }.sorted { ($0.count, $1.name) > ($1.count, $0.name) }

        var sources: [DMSInboxSource]?
        if withSources {
            sources = try await s.raw("""
                SELECT id, name, kind, error_since, last_error FROM dms_sources WHERE tenant_id = \(bind: tenant) AND enabled AND last_status = 'error' ORDER BY error_since, id
                """).all().map {
                DMSInboxSource(id: try $0.decode(column: "id", as: UUID.self), name: try $0.decode(column: "name", as: String.self), kind: try $0.decode(column: "kind", as: String.self),
                               since: try $0.decode(column: "error_since", as: Date?.self).map(iso), reason: sourceReason(try $0.decode(column: "last_error", as: String.self)))
            }
        }
        var groups = Dictionary(uniqueKeysWithValues: groupOrder.map { ($0, 0) })
        for e in all { groups[e.item.group, default: 0] += 1 }
        return DMSInboxOut(total: all.count, groups: groups, items: paged.items, next_cursor: paged.next_cursor, stacks: stacks, sources: sources)
    }
}
