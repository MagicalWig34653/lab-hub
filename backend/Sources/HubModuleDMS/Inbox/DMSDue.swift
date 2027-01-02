import Vapor
import Fluent
import SQLKit
import HubCore

// Card E6DED770: due dates that can be ticked off, and "seen" per person.

struct DMSDueItem: Content, Sendable {
    let id: UUID
    let title: String
    let folder_id: UUID?
    let due_date: String
    let amount: String?
    let currency: String?
    let overdue: Bool
    let done_at: String?
}

enum DMSDue {
    /// Open (or ticked off) due dates, soonest first. A contract end is not a payment date (as in the counters).
    static func list(tenant: UUID, done: Bool, page: HubPageRequest, on db: any Database) async throws -> HubPage<DMSDueItem> {
        let s = try sql(db)
        let cur = page.cursor
        let items = try await s.raw("""
            SELECT d.id, d.title, d.folder_id, x.due_date::text AS due, x.amount::text AS amount, x.currency, x.due_date < current_date AS overdue, d.done_at
            FROM dms_documents d JOIN dms_extractions x ON x.tenant_id = d.tenant_id AND x.document_id = d.id
            WHERE d.tenant_id = \(bind: tenant) AND d.trashed_at IS NULL AND x.kind <> 'contract' AND x.due_date IS NOT NULL AND (d.done_at IS NOT NULL) = \(bind: done)
              AND (\(bind: cur?.createdAt)::text IS NULL OR (x.due_date, d.id) > (\(bind: cur?.createdAt)::date, \(bind: cur?.id)::uuid))
            ORDER BY x.due_date, d.id LIMIT \(bind: page.limit + 1)
            """).all().map {
            DMSDueItem(id: try $0.decode(column: "id", as: UUID.self), title: try $0.decode(column: "title", as: String.self), folder_id: try $0.decode(column: "folder_id", as: UUID?.self),
                       due_date: try $0.decode(column: "due", as: String.self), amount: try $0.decode(column: "amount", as: String?.self),
                       currency: try $0.decode(column: "currency", as: String?.self), overdue: try $0.decode(column: "overdue", as: Bool.self),
                       done_at: try $0.decode(column: "done_at", as: Date?.self).map(iso))
        }
        return HubPage(fetched: items, limit: page.limit, cursorOf: { PageCursor(createdAt: $0.due_date, id: $0.id) }, total: nil)
    }

    static func setDone(_ id: UUID, done: Bool, tenant: UUID, actor: UUID, requestID: String, on db: any Database) async throws -> DMSDocumentOut {
        try await dmsTransaction(db) { _, s in
            guard let row = try await s.raw("SELECT trashed_at FROM dms_documents WHERE tenant_id = \(bind: tenant) AND id = \(bind: id) FOR UPDATE").first() else { throw DMSError.notFound }
            if try row.decode(column: "trashed_at", as: Date?.self) != nil { throw DMSError.trashed }
            try await s.raw("""
                UPDATE dms_documents SET done_at = CASE WHEN \(bind: done) THEN COALESCE(done_at, now()) END,
                  done_by = CASE WHEN \(bind: done) THEN COALESCE(done_by, \(bind: actor)) END, rev = rev + 1, updated_at = now()
                WHERE tenant_id = \(bind: tenant) AND id = \(bind: id)
                """).run()
            try await AuditLog.record(AuditEvent(action: "dms.document.done", actor: actor, tenant: tenant, subjectType: "dms.document", subjectID: id.uuidString,
                                                 meta: ["done": .number(done ? 1 : 0)], requestID: requestID), on: s)
            guard let out = try await DMSDocuments.load(id, tenant: tenant, on: s) else { throw DMSError.notFound }
            return out
        }
    }

    /// Marks documents as seen by this person; unknown and foreign ids are ignored.
    static func seen(_ ids: [UUID], tenant: UUID, user: UUID, on s: any SQLDatabase) async throws -> Int {
        guard ids.count <= 500 else { throw DMSError.invalid("ids", "too_many") }
        return try await s.raw("""
            INSERT INTO dms_document_seen (tenant_id, user_id, document_id)
            SELECT tenant_id, \(bind: user), id FROM dms_documents WHERE tenant_id = \(bind: tenant) AND id = ANY(\(bind: ids)::uuid[])
            ON CONFLICT (user_id, document_id) DO UPDATE SET seen_at = dms_document_seen.seen_at RETURNING document_id
            """).all().count
    }
}
