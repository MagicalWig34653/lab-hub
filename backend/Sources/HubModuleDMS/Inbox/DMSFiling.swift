import Vapor
import Fluent
import SQLKit
import HubCore

// Card E6DED770: filing documents into folders (filed = reviewed), the history of it and taking it back.
// Only people file: there is no MCP tool for it, an assistant can only propose.

struct DMSFileResult: Content, Sendable {
    let id: UUID
    let status: String
    let rev: Int?
    let code: String?
}

struct DMSFileOutcome: Content, Sendable {
    let filing_id: UUID?
    let filed: Int
    let results: [DMSFileResult]
    let rule_id: UUID?
}

struct DMSFilingOut: Content, Sendable {
    struct Item: Content, Sendable { let document_id: UUID; let title: String; let folder_id: UUID; let folder_path: String? }
    let id: UUID
    let created_at: String
    let created_by: UUID?
    let by_rule: Bool
    let rule_id: UUID?
    /// The common folder; missing when the documents went to different ones.
    let folder_id: UUID?
    let folder_path: String?
    let documents: Int
    let items: [Item]
    let undone_at: String?
}

struct DMSUndoOut: Content, Sendable {
    struct Skipped: Content, Sendable { let document_id: UUID; let code: String }
    let restored: Int
    let skipped: [Skipped]
}

enum DMSFiling {
    static let maxDocuments = 1000
    private static let fields = ["folder_id", "document_type_id", "correspondent_id", "doc_date"]
    private static let decidedKinds = ["folder_id": "folder", "document_type_id": "type", "correspondent_id": "correspondent", "doc_date": "date"]

    struct Target: Sendable {
        let id: UUID
        let rev: Int
        /// Field → value; missing = not sent, `.some(nil)` = empty on purpose.
        var values: [String: String?]
    }

    static func parse(_ body: [String: DMSJSON]) throws -> (targets: [Target], useProposals: Bool, remember: Bool) {
        if let key = Set(body.keys).subtracting(["documents", "folder_id", "use_proposals", "remember"]).sorted().first { throw DMSError.invalid(key, "unknown_field") }
        func flag(_ key: String) throws -> Bool {
            guard let value = body[key] else { return false }
            guard case .bool(let b) = value else { throw DMSError.invalid(key) }
            return b
        }
        func value(_ raw: DMSJSON, _ field: String) throws -> String? {
            switch raw {
            case .null: return nil
            case .string(let v):
                if field == "doc_date" { return try DMSError.date(v, field) }
                guard let id = UUID(uuidString: v) else { throw DMSError.invalid(field) }
                return id.uuidString.lowercased()
            default: throw DMSError.invalid(field)
            }
        }
        guard case .array(let list)? = body["documents"], !list.isEmpty else { throw DMSError.invalid("documents", "required") }
        guard list.count <= maxDocuments else { throw DMSError.invalid("documents", "too_many") }
        let common = try body["folder_id"].map { try value($0, "folder_id") } ?? nil
        var seen = Set<UUID>()
        let targets = try list.map { raw -> Target in
            guard case .object(let o) = raw, case .string(let idText)? = o["id"], let id = UUID(uuidString: idText), case .int(let rev)? = o["rev"] else { throw DMSError.invalid("documents") }
            if let key = Set(o.keys).subtracting(fields + ["id", "rev"]).sorted().first { throw DMSError.invalid(key, "unknown_field") }
            guard seen.insert(id).inserted else { throw DMSError.invalid("documents", "duplicate") }
            var values: [String: String?] = [:]
            for field in fields { if let v = o[field] { values.updateValue(try value(v, field), forKey: field) } }
            if values["folder_id"] == nil, let common { values.updateValue(common, forKey: "folder_id") }
            return Target(id: id, rev: rev, values: values)
        }
        return (targets, try flag("use_proposals"), try flag("remember"))
    }

    private static func current(_ id: UUID, tenant: UUID, on s: any SQLDatabase) async throws -> (rev: Int, trashed: Bool, values: [String: String])? {
        guard let r = try await s.raw("""
            SELECT d.rev, d.trashed_at, d.folder_id, d.document_type_id, d.doc_date::text AS doc_date,
              (SELECT l.to_id FROM links l WHERE l.tenant_id = d.tenant_id AND l.from_type = 'dms.document' AND l.from_id = d.id AND l.to_type = 'contact'
                 AND l.kind = 'correspondent' AND l.removed_at IS NULL ORDER BY l.created_at, l.id LIMIT 1) AS correspondent_id
            FROM dms_documents d WHERE d.tenant_id = \(bind: tenant) AND d.id = \(bind: id) FOR UPDATE
            """).first() else { return nil }
        var values: [String: String] = [:]
        for key in ["folder_id", "document_type_id", "correspondent_id"] { values[key] = try r.decode(column: key, as: UUID?.self)?.uuidString.lowercased() }
        values["doc_date"] = try r.decode(column: "doc_date", as: String?.self)
        return (Int(try r.decode(column: "rev", as: Int32.self)), try r.decode(column: "trashed_at", as: Date?.self) != nil, values)
    }

    /// Writes the given fields (`nil` = empty) and bumps the revision.
    private static func write(_ id: UUID, _ values: [String: String?], tenant: UUID, actor: UUID, requestID: String, db: any Database, s: any SQLDatabase) async throws {
        func sent(_ key: String) -> Bool { values[key] != nil }
        func text(_ key: String) -> String? { values[key] ?? nil }
        try await s.raw("""
            UPDATE dms_documents SET
              folder_id = CASE WHEN \(bind: sent("folder_id")) THEN \(bind: text("folder_id"))::text::uuid ELSE folder_id END,
              document_type_id = CASE WHEN \(bind: sent("document_type_id")) THEN \(bind: text("document_type_id"))::text::uuid ELSE document_type_id END,
              doc_date = CASE WHEN \(bind: sent("doc_date")) THEN \(bind: text("doc_date"))::text::date ELSE doc_date END,
              rev = rev + 1, updated_at = now()
            WHERE tenant_id = \(bind: tenant) AND id = \(bind: id)
            """).run()
        if sent("correspondent_id") {
            try await DMSDocuments.setCorrespondent(id, to: text("correspondent_id").flatMap(UUID.init(uuidString:)), tenant: tenant, actor: actor, requestID: requestID, db: db, s: s)
        }
        try await DMSImportStatus.settle(id, tenant: tenant, on: s)
    }

    /// Adds one document to a filing.
    static func record(_ filing: UUID, document: UUID, folder: String, before: [String: String], after: [String: String], decided: [UUID], tenant: UUID, on s: any SQLDatabase) async throws {
        let encode: (any Encodable) throws -> String = { String(decoding: try JSONEncoder().encode($0), as: UTF8.self) }
        try await s.raw("""
            INSERT INTO dms_filing_items (tenant_id, filing_id, document_id, folder_id, before, after, decided)
            VALUES (\(bind: tenant), \(bind: filing), \(bind: document), \(bind: folder)::text::uuid, \(bind: try encode(before))::text::jsonb, \(bind: try encode(after))::text::jsonb,
                    \(bind: try encode(decided.map { $0.uuidString }))::text::jsonb)
            ON CONFLICT DO NOTHING
            """).run()
    }

    static func open(tenant: UUID, actor: UUID?, rule: UUID?, on s: any SQLDatabase) async throws -> UUID {
        try await s.raw("INSERT INTO dms_filings (tenant_id, created_by, rule_id) VALUES (\(bind: tenant), \(bind: actor), \(bind: rule)) RETURNING id")
            .first()!.decode(column: "id", as: UUID.self)
    }

    /// The open single-valued suggestions of a filed document: the matching one is accepted, the others are rejected.
    private static func decide(_ document: UUID, after: [String: String], tenant: UUID, actor: UUID, on s: any SQLDatabase) async throws -> [UUID] {
        var decided: [UUID] = []
        for field in fields {
            guard let kind = decidedKinds[field], let value = after[field] else { continue }
            decided += try await s.raw("""
                UPDATE dms_suggestions SET state = CASE WHEN lower(value_key) = \(bind: value) THEN 'accepted' ELSE 'rejected' END, decided_by = \(bind: actor), decided_at = now()
                WHERE tenant_id = \(bind: tenant) AND document_id = \(bind: document) AND kind = \(bind: kind) AND state = 'open' RETURNING id
                """).all().map { try $0.decode(column: "id", as: UUID.self) }
        }
        return decided
    }

    static func file(_ body: [String: DMSJSON], tenant: UUID, actor: UUID, mayRule: Bool, requestID: String, on db: any Database) async throws -> DMSFileOutcome {
        var (targets, useProposals, remember) = try parse(body)
        if remember && !mayRule { throw HubError(.forbidden, "forbidden") }
        if useProposals {
            let context = try await DMSInbox.load(tenant: tenant, user: actor, only: targets.map(\.id), on: try sql(db))
            let proposals = Dictionary(uniqueKeysWithValues: context.docs.map { ($0.id, DMSInbox.item($0, context).proposal) })
            targets = targets.map { t in
                var t = t
                guard let p = proposals[t.id] else { return t }
                let proposed = ["folder_id": p.folder?.id.uuidString.lowercased(), "document_type_id": p.type?.id.uuidString.lowercased(),
                                "correspondent_id": p.correspondent?.id.uuidString.lowercased(), "doc_date": p.date?.value]
                for (field, value) in proposed { if let value, t.values[field] == nil { t.values.updateValue(value, forKey: field) } }
                return t
            }
        }
        let wanted = targets
        let remembering = remember
        return try await dmsTransaction(db) { tx, s in
            // folders before documents, the same order as deleting a folder
            func ids(_ field: String) -> [UUID] { Set(wanted.compactMap { ($0.values[field] ?? nil).flatMap(UUID.init(uuidString:)) }).sorted { $0.uuidString < $1.uuidString } }
            for folder in ids("folder_id") { try await DMSFolders.requireTarget(folder, tenant: tenant, on: s) }
            for type in ids("document_type_id") { try await DMSDocuments.requireRef("dms_document_types", type, tenant: tenant, field: "document_type_id", on: s) }

            let filing = try await open(tenant: tenant, actor: actor, rule: nil, on: s)
            var results: [DMSFileResult] = [], senders = Set<String?>(), folders = Set<String>(), filed = 0
            for target in wanted.sorted(by: { $0.id.uuidString < $1.id.uuidString }) {
                func refused(_ status: String, _ code: String? = nil, rev: Int? = nil) { results.append(DMSFileResult(id: target.id, status: status, rev: rev, code: code)) }
                guard let doc = try await current(target.id, tenant: tenant, on: s) else { refused("not_found"); continue }
                if doc.trashed { refused("trashed"); continue }
                if doc.rev != target.rev { refused("conflict", rev: doc.rev); continue }
                guard let folder = (target.values["folder_id"] ?? nil) ?? (target.values["folder_id"] == nil ? doc.values["folder_id"] : nil) else { refused("invalid", "folder_required"); continue }
                var changes = target.values.filter { doc.values[$0.key] != $0.value }
                changes.updateValue(folder, forKey: "folder_id")
                var before: [String: String] = [:], after: [String: String] = [:]
                for (field, value) in changes { before[field] = doc.values[field] ?? ""; after[field] = value ?? "" }
                try await write(target.id, changes, tenant: tenant, actor: actor, requestID: requestID, db: tx, s: s)
                let final = (target.values["correspondent_id"] ?? nil) ?? (target.values["correspondent_id"] == nil ? doc.values["correspondent_id"] : nil)
                var confirmed = after.filter { !$0.value.isEmpty }
                confirmed["folder_id"] = folder
                if let final { confirmed["correspondent_id"] = final }
                let decided = try await decide(target.id, after: confirmed, tenant: tenant, actor: actor, on: s)
                try await record(filing, document: target.id, folder: folder, before: before, after: after, decided: decided, tenant: tenant, on: s)
                try await DMSImportStatus.settle(target.id, tenant: tenant, on: s)
                senders.insert(final); folders.insert(folder); filed += 1
                results.append(DMSFileResult(id: target.id, status: "filed", rev: doc.rev + 1, code: nil))
            }
            var rule: UUID?
            if remembering && filed > 0 {
                guard senders.count == 1, let sender = senders.first ?? nil, folders.count == 1, let folder = folders.first,
                      let senderID = UUID(uuidString: sender), let folderID = UUID(uuidString: folder) else { throw DMSError.invalid("remember", "needs_one_sender_and_folder") }
                rule = try await rememberRule(sender: senderID, folder: folderID, tenant: tenant, actor: actor, requestID: requestID, db: tx, s: s)
            }
            if filed == 0 {
                try await s.raw("DELETE FROM dms_filings WHERE tenant_id = \(bind: tenant) AND id = \(bind: filing)").run()
            } else {
                try await AuditLog.record(AuditEvent(action: "dms.filing.created", actor: actor, tenant: tenant, subjectType: "dms.filing", subjectID: filing.uuidString,
                                                     meta: ["documents": .number(Int64(filed))], requestID: requestID), on: s)
            }
            // in the order of the request
            let byID = Dictionary(uniqueKeysWithValues: results.map { ($0.id, $0) })
            return DMSFileOutcome(filing_id: filed == 0 ? nil : filing, filed: filed, results: wanted.compactMap { byID[$0.id] }, rule_id: rule)
        }
    }

    /// "Always like this": one automatic rule per sender; asking again moves its folder.
    private static func rememberRule(sender: UUID, folder: UUID, tenant: UUID, actor: UUID, requestID: String, db: any Database, s: any SQLDatabase) async throws -> UUID {
        func input(_ body: [String: DMSJSON]) throws -> RuleInput { try JSONDecoder().decode(RuleInput.self, from: try JSONEncoder().encode(body)) }
        let existing = try await DMSRules.active(tenant: tenant, on: s).first {
            $0.conditions.conditions.count == 1 && $0.conditions.conditions[0].type == "correspondent_is"
                && $0.conditions.conditions[0].value.flatMap(UUID.init(uuidString:)) == sender && $0.actions.folder_id != nil
        }
        if let existing {
            var actions = existing.actions
            actions.folder_id = folder
            var body = try JSONDecoder().decode([String: DMSJSON].self, from: try JSONEncoder().encode(["actions": actions]))
            body["mode"] = .string("auto")
            _ = try await DMSRules.update(existing.id, tenant: tenant, actor: actor, requestID: requestID, body: try input(body), on: db)
            return existing.id
        }
        let name = try await s.raw("SELECT display_name FROM contacts WHERE tenant_id = \(bind: tenant) AND id = \(bind: sender)").first()?.decode(column: "display_name", as: String.self) ?? "Absender"
        var title = String("Von \(name)".prefix(90)), n = 1
        while try await s.raw("SELECT 1 AS x FROM dms_rules WHERE tenant_id = \(bind: tenant) AND deleted_at IS NULL AND lower(name) = lower(\(bind: title))").first() != nil {
            n += 1
            title = String("Von \(name)".prefix(90)) + " (\(n))"
        }
        let body: [String: DMSJSON] = [
            "name": .string(title), "mode": .string("auto"),
            "conditions": .object(["conditions": .array([.object(["type": .string("correspondent_is"), "value": .string(sender.uuidString.lowercased())])])]),
            "actions": .object(["folder_id": .string(folder.uuidString.lowercased())])]
        return try await DMSRules.create(tenant: tenant, actor: actor, requestID: requestID, body: try input(body), on: db).id
    }

    // MARK: History

    static func history(tenant: UUID, page: HubPageRequest, on db: any Database) async throws -> HubPage<DMSFilingOut> {
        let s = try sql(db)
        let cur = page.cursor
        let rows = try await s.raw("""
            SELECT id, created_at, created_at::text AS created_text, created_by, rule_id, undone_at FROM dms_filings
            WHERE tenant_id = \(bind: tenant) AND (\(bind: cur?.createdAt)::text IS NULL OR (created_at, id) < (\(bind: cur?.createdAt)::timestamptz, \(bind: cur?.id)::uuid))
            ORDER BY created_at DESC, id DESC LIMIT \(bind: page.limit + 1)
            """).all()
        let tree = try await DMSFolders.tree(tenant: tenant, on: s)
        var items: [UUID: [DMSFilingOut.Item]] = [:]
        let ids = try rows.map { try $0.decode(column: "id", as: UUID.self) }
        for r in try await s.raw("""
            SELECT i.filing_id, i.document_id, i.folder_id, d.title FROM dms_filing_items i JOIN dms_documents d ON d.tenant_id = i.tenant_id AND d.id = i.document_id
            WHERE i.tenant_id = \(bind: tenant) AND i.filing_id = ANY(\(bind: ids)::uuid[]) ORDER BY d.title, d.id
            """).all() {
            let folder = try r.decode(column: "folder_id", as: UUID.self)
            items[try r.decode(column: "filing_id", as: UUID.self), default: []].append(DMSFilingOut.Item(
                document_id: try r.decode(column: "document_id", as: UUID.self), title: try r.decode(column: "title", as: String.self), folder_id: folder,
                folder_path: tree.depth(folder) > 0 ? tree.path(folder) : nil))
        }
        var created: [UUID: String] = [:]
        let out = try rows.map { r -> DMSFilingOut in
            let id = try r.decode(column: "id", as: UUID.self), by = try r.decode(column: "created_by", as: UUID?.self)
            created[id] = try r.decode(column: "created_text", as: String.self)
            let list = items[id] ?? []
            let common = Set(list.map(\.folder_id)).count == 1 ? list.first : nil
            return DMSFilingOut(id: id, created_at: iso(try r.decode(column: "created_at", as: Date.self)), created_by: by, by_rule: by == nil,
                                rule_id: try r.decode(column: "rule_id", as: UUID?.self), folder_id: common?.folder_id, folder_path: common?.folder_path, documents: list.count,
                                items: list, undone_at: try r.decode(column: "undone_at", as: Date?.self).map(iso))
        }
        return HubPage(fetched: out, limit: page.limit, cursorOf: { PageCursor(createdAt: created[$0.id] ?? "", id: $0.id) }, total: nil)
    }

    /// Takes a filing back, also long after. A document changed since is left as it is and reported.
    static func undo(_ id: UUID, tenant: UUID, actor: UUID, requestID: String, on db: any Database) async throws -> DMSUndoOut {
        try await dmsTransaction(db) { tx, s in
            guard let filing = try await s.raw("SELECT undone_at FROM dms_filings WHERE tenant_id = \(bind: tenant) AND id = \(bind: id) FOR UPDATE").first() else { throw DMSError.notFound }
            if try filing.decode(column: "undone_at", as: Date?.self) != nil { throw HubError(.conflict, "filing_undone") }
            let rows = try await s.raw("""
                SELECT document_id, before::text AS before, after::text AS after, decided::text AS decided FROM dms_filing_items
                WHERE tenant_id = \(bind: tenant) AND filing_id = \(bind: id) ORDER BY document_id
                """).all()
            var restored = 0, skipped: [DMSUndoOut.Skipped] = []
            let tree = try await DMSFolders.tree(tenant: tenant, on: s)
            for r in rows {
                let document = try r.decode(column: "document_id", as: UUID.self)
                let decode = { (column: String) in Data(try r.decode(column: column, as: String.self).utf8) }
                let before = try JSONDecoder().decode([String: String].self, from: try decode("before"))
                let after = try JSONDecoder().decode([String: String].self, from: try decode("after"))
                let decided = try JSONDecoder().decode([String].self, from: try decode("decided")).compactMap(UUID.init(uuidString:))
                // the folder the document was in before may be gone; then it goes back to the inbox
                let old = before["folder_id"].flatMap(UUID.init(uuidString:))
                if let old, tree.depth(old) > 0 { try await DMSFolders.requireTarget(old, tenant: tenant, on: s) }
                guard let doc = try await current(document, tenant: tenant, on: s), !doc.trashed else { skipped.append(.init(document_id: document, code: "trashed")); continue }
                guard after.allSatisfy({ (doc.values[$0.key] ?? "") == $0.value }) else { skipped.append(.init(document_id: document, code: "changed_since")); continue }
                var values: [String: String?] = [:]
                for (field, value) in before { values.updateValue(value.isEmpty ? nil : value, forKey: field) }
                if let old, tree.depth(old) == 0 { values.updateValue(nil, forKey: "folder_id") }
                // the same for a type or sender deleted since
                if let type = before["document_type_id"].flatMap(UUID.init(uuidString:)),
                   try await s.raw("SELECT 1 AS x FROM dms_document_types WHERE tenant_id = \(bind: tenant) AND id = \(bind: type) FOR SHARE").first() == nil {
                    values.updateValue(nil, forKey: "document_type_id")
                }
                if let sender = before["correspondent_id"].flatMap(UUID.init(uuidString:)), !(try await ContactService.exists(sender, tenant: tenant, on: s)) {
                    values.updateValue(nil, forKey: "correspondent_id")
                }
                try await s.raw("""
                    UPDATE dms_suggestions SET state = 'open', applied_automatically = false, decided_by = NULL, decided_at = NULL
                    WHERE tenant_id = \(bind: tenant) AND id = ANY(\(bind: decided)::uuid[]) AND document_id = \(bind: document)
                    """).run()
                try await write(document, values, tenant: tenant, actor: actor, requestID: requestID, db: tx, s: s)
                restored += 1
            }
            try await s.raw("UPDATE dms_filings SET undone_at = now(), undone_by = \(bind: actor) WHERE tenant_id = \(bind: tenant) AND id = \(bind: id)").run()
            try await AuditLog.record(AuditEvent(action: "dms.filing.undone", actor: actor, tenant: tenant, subjectType: "dms.filing", subjectID: id.uuidString,
                                                 meta: ["documents": .number(Int64(restored)), "skipped": .number(Int64(skipped.count))], requestID: requestID), on: s)
            return DMSUndoOut(restored: restored, skipped: skipped)
        }
    }
}
