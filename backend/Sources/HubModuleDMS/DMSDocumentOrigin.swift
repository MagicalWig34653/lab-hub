import Vapor
import Fluent
import SQLKit
import HubCore

// Card E48E431C: where a document came from (`origin` in the detail view and in MCP `dms_get_document`), and what an import has to catch up on.
// Only stored values are returned; whatever was never stored is simply missing.

/// Migration `dms_052_document_origin` (expand-only):
/// - subject and date of a mail at the ingest item; existing mails take them from the head lines their stored text already starts with,
/// - an imported document may be filed (`archived`) without an archive number,
/// - `follow_up_*` at the import items: existing imports get thumbnail and extraction once, from the worker (`DMSImportFollowUp`).
struct CreateDMSDocumentOrigin: AsyncMigration {
    let name = "dms_052_document_origin"

    private static func replaceStatusCheck(_ condition: String) -> [String] {
        ["""
         DO $$ DECLARE c text; BEGIN
           FOR c IN SELECT conname FROM pg_constraint WHERE conrelid = 'dms_documents'::regclass AND contype = 'c'
             AND pg_get_constraintdef(oid) LIKE '%archived%' AND pg_get_constraintdef(oid) LIKE '%asn IS NOT NULL%'
           LOOP EXECUTE format('ALTER TABLE dms_documents DROP CONSTRAINT %I', c); END LOOP;
         END $$
         """,
         "ALTER TABLE dms_documents ADD CONSTRAINT dms_documents_archived_check CHECK (\(condition))"]
    }

    func prepare(on db: any Database) async throws {
        try await run(db, [
            """
            ALTER TABLE dms_ingest_items ADD COLUMN mail_subject text CHECK (mail_subject IS NULL OR char_length(mail_subject) <= 500),
              ADD COLUMN mail_date text CHECK (mail_date IS NULL OR char_length(mail_date) <= 100)
            """,
            // The mail's own document carries "Betreff: ", "Von: ", "Datum: " as its first lines; its attachments share the message id in `origin_ref`.
            """
            UPDATE dms_ingest_items i SET mail_subject = left(m.subject, 500), mail_date = left(m.sent, 100) FROM (
              SELECT DISTINCT ON (g.tenant_id, g.origin_ref) g.tenant_id, g.origin_ref,
                substring(t.text from '^Betreff: ([^\\n]*)') AS subject, substring(t.text from '^(?:Betreff: [^\\n]*\\n)?(?:Von: [^\\n]*\\n)?Datum: ([^\\n]*)') AS sent
              FROM dms_ingest_items g JOIN dms_document_texts t ON t.document_id = g.document_id AND t.tenant_id = g.tenant_id AND t.engine = 'mail'
              WHERE g.source = 'mail' AND g.origin_ref IS NOT NULL ORDER BY g.tenant_id, g.origin_ref, t.version) m
            WHERE i.tenant_id = m.tenant_id AND i.source = 'mail' AND regexp_replace(i.origin_ref, '#([0-9]+|body)$', '') = m.origin_ref
            """] + Self.replaceStatusCheck("status <> 'archived' OR asn IS NOT NULL OR source = 'import'") + [
            """
            ALTER TABLE dms_import_items ADD COLUMN follow_up_state text NOT NULL DEFAULT 'pending' CHECK (follow_up_state IN ('pending', 'done', 'failed')),
              ADD COLUMN follow_up_attempts smallint NOT NULL DEFAULT 0
            """,
            "CREATE INDEX dms_import_items_follow_up ON dms_import_items (follow_up_attempts, created_at) WHERE kind = 'document' AND follow_up_state = 'pending'"])
    }

    func revert(on db: any Database) async throws {
        try await run(db, [
            "DROP INDEX dms_import_items_follow_up",
            "ALTER TABLE dms_import_items DROP COLUMN follow_up_attempts, DROP COLUMN follow_up_state",
            "UPDATE dms_documents SET status = 'needs_review' WHERE status = 'archived' AND asn IS NULL"]
            + Self.replaceStatusCheck("status <> 'archived' OR asn IS NOT NULL")
            + ["ALTER TABLE dms_ingest_items DROP COLUMN mail_date, DROP COLUMN mail_subject"])
    }
}

struct DMSOriginOut: Content, Sendable, Equatable {
    /// Same values as `source`.
    let kind: String
    /// When the document arrived in LAB hub.
    let at: String
    /// Display name of the person who uploaded or imported it; missing for mail and folder, which run without a person.
    var by: String?
    var file_name: String?
    /// Document number in Paperless.
    var paperless_id: Int64?
    var mail_from: String?
    var mail_subject: String?
    /// Date header of the mail, exactly as received.
    var mail_date: String?
}

enum DMSDocumentOrigin {
    static func load(_ document: UUID, tenant: UUID, on s: any SQLDatabase) async throws -> DMSOriginOut? {
        guard let r = try await s.raw("""
            SELECT d.source, COALESCE(i.created_at, d.created_at) AS at, u.display_name, i.origin_ref, i.sender, i.mail_subject, i.mail_date,
              (SELECT f.original_name FROM dms_document_files f WHERE f.document_id = d.id AND f.role = 'original') AS file_name
            FROM dms_documents d LEFT JOIN users u ON u.id = d.created_by
            LEFT JOIN LATERAL (SELECT * FROM dms_ingest_items g WHERE g.tenant_id = d.tenant_id AND g.document_id = d.id ORDER BY g.created_at, g.id LIMIT 1) i ON true
            WHERE d.tenant_id = \(bind: tenant) AND d.id = \(bind: document)
            """).first() else { return nil }
        let kind = DMSDocumentSource(rawValue: try r.decode(column: "source", as: String.self)) ?? .unknown
        var out = DMSOriginOut(kind: kind.rawValue, at: iso(try r.decode(column: "at", as: Date.self)))
        if kind != .unknown { out.file_name = try r.decode(column: "file_name", as: String?.self) }
        switch kind {
        case .mail:
            out.mail_from = try r.decode(column: "sender", as: String?.self)
            out.mail_subject = try r.decode(column: "mail_subject", as: String?.self)
            out.mail_date = try r.decode(column: "mail_date", as: String?.self)
        case .folder, .record, .unknown: break
        case .import, .upload, .share, .api:
            out.by = try r.decode(column: "display_name", as: String?.self)
            if kind == .import, let ref = try r.decode(column: "origin_ref", as: String?.self), ref.hasPrefix("paperless:") { out.paperless_id = Int64(ref.dropFirst("paperless:".count)) }
        }
        return out
    }
}

/// Imported documents come from an archive somebody already kept in order: they need a review only while a suggestion is open.
/// A document with an archive number stays `archived`. `rev` stays: nobody changed the document. The caller holds the document's row lock or takes it here.
enum DMSImportStatus {
    static func settle(_ document: UUID, tenant: UUID, on s: any SQLDatabase) async throws {
        try await s.raw("""
            UPDATE dms_documents d SET status = n.status
            FROM (SELECT CASE WHEN EXISTS (SELECT 1 FROM dms_suggestions g WHERE g.tenant_id = \(bind: tenant) AND g.document_id = \(bind: document) AND g.state = 'open')
                              THEN 'needs_review' ELSE 'archived' END AS status) n
            WHERE d.tenant_id = \(bind: tenant) AND d.id = \(bind: document) AND d.source = 'import' AND d.asn IS NULL AND d.status <> n.status
            """).run()
    }
}

/// Documents imported before thumbnail and extraction were part of the import get both once. Runs as an idle step of the worker, a small batch at a time;
/// the state is in the database, each document has its own transaction, and `SKIP LOCKED` keeps several workers apart.
enum DMSImportFollowUp {
    static let batch = 20, maxAttempts = 3

    static func run(on s: any SQLDatabase, logger: Logger = Logger(label: "dms.import")) async throws {
        guard let db = s as? any Database else { throw ConfigError(description: "database_unavailable") }
        for _ in 0..<batch {
            try Task.checkCancellation()
            guard try await next(on: db, logger: logger) else { return }
        }
    }

    private struct Item: Sendable { let tenant: UUID, source: String, ext: Int64, document: UUID }

    /// `false` = nothing left to do.
    private static func next(on db: any Database, logger: Logger) async throws -> Bool {
        let claimed = UnsafeSendableBox<Item?>(nil)
        do {
            return try await dmsTransaction(db) { tx, t in
                guard let r = try await t.raw("""
                    SELECT m.tenant_id, m.source_key, m.ext_id, m.target_id FROM dms_import_items m
                    WHERE m.kind = 'document' AND m.follow_up_state = 'pending'
                      AND NOT EXISTS (SELECT 1 FROM dms_ingest_items i WHERE i.tenant_id = m.tenant_id AND i.document_id = m.target_id AND i.state NOT IN ('done', 'failed_permanent'))
                    ORDER BY m.follow_up_attempts, m.created_at LIMIT 1 FOR UPDATE OF m SKIP LOCKED
                    """).first() else { return false }
                let item = Item(tenant: try r.decode(column: "tenant_id", as: UUID.self), source: try r.decode(column: "source_key", as: String.self),
                                ext: try r.decode(column: "ext_id", as: Int64.self), document: try r.decode(column: "target_id", as: UUID.self))
                claimed.value = item
                try await complete(item.document, tenant: item.tenant, on: tx)
                try await mark(item, "'done'", on: t)
                return true
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            guard let item = claimed.value else { throw error }
            logger.warning("import follow-up failed", metadata: ["document": "\(item.document)", "error": "\(type(of: error))"])
            try await mark(item, "CASE WHEN follow_up_attempts + 1 >= \(maxAttempts) THEN 'failed' ELSE 'pending' END", on: try sql(db))
            return true
        }
    }

    private static func mark(_ i: Item, _ state: String, on s: any SQLDatabase) async throws {
        try await s.raw("""
            UPDATE dms_import_items SET follow_up_state = \(unsafeRaw: state), follow_up_attempts = follow_up_attempts + 1
            WHERE tenant_id = \(bind: i.tenant) AND source_key = \(bind: i.source) AND kind = 'document' AND ext_id = \(bind: i.ext)
            """).run()
    }

    private static func complete(_ document: UUID, tenant: UUID, on db: any Database) async throws {
        let s = try sql(db)
        guard let d = try await s.raw("""
            SELECT d.rev, EXISTS (SELECT 1 FROM dms_extractions x WHERE x.document_id = d.id) AS extracted,
              (SELECT t.text FROM dms_document_texts t WHERE t.document_id = d.id ORDER BY t.version DESC LIMIT 1) AS text
            FROM dms_documents d WHERE d.tenant_id = \(bind: tenant) AND d.id = \(bind: document) FOR UPDATE
            """).first() else { return }   // deleted for good since
        if try !d.decode(column: "extracted", as: Bool.self), let text = try d.decode(column: "text", as: String?.self) {
            try await DMSExtraction.run(document: document, tenant: tenant, text: text, on: db)
        }
        try await DMSThumbnail.enqueue(document: document, tenant: tenant, on: s)
        // Whatever somebody already worked on keeps the status that person sees.
        if try d.decode(column: "rev", as: Int32.self) == 1 { try await DMSImportStatus.settle(document, tenant: tenant, on: s) }
    }
}
