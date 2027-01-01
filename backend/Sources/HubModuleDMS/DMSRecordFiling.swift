import Vapor
import Fluent
import SQLKit
import HubCore

// Card 87B0610A: files finished records of other modules (`document_filings` of the core) as documents, e.g. every finished invoice as an outgoing invoice.
// Runs as an idle step of the worker. Filing right away and catching up after the module was switched on are the same step: whatever waits is filed.
// The state is in the database, each record has its own transaction, and `SKIP LOCKED` keeps several workers apart.

/// Migration `dms_054_record_filing` (expand-only): the source `record`, whose documents may be `archived` without an archive number.
struct CreateDMSRecordFiling: AsyncMigration {
    let name = "dms_054_record_filing"

    private static func checks(sources: String, archived: String) -> [String] {
        ["ALTER TABLE dms_documents DROP CONSTRAINT dms_documents_source_check, DROP CONSTRAINT dms_documents_archived_check",
         "ALTER TABLE dms_documents ADD CONSTRAINT dms_documents_source_check CHECK (source IN (\(sources)))",
         "ALTER TABLE dms_documents ADD CONSTRAINT dms_documents_archived_check CHECK (status <> 'archived' OR asn IS NOT NULL OR source IN (\(archived)))"]
    }
    private static let oldSources = "'upload', 'mail', 'folder', 'share', 'import', 'api', 'unknown'"

    func prepare(on db: any Database) async throws {
        try await run(db, Self.checks(sources: Self.oldSources + ", 'record'", archived: "'import', 'record'") + [
            // Never into the trash, also against an older instance that still runs during an update. `DMSDocuments.trash` answers people before this is reached.
            """
            CREATE OR REPLACE FUNCTION dms_keep_filed_document() RETURNS trigger LANGUAGE plpgsql AS $$
            BEGIN
              IF EXISTS (SELECT 1 FROM document_filings f WHERE f.tenant_id = NEW.tenant_id AND f.document_id = NEW.id) THEN
                RAISE EXCEPTION 'a filed record stays' USING ERRCODE = '23000';
              END IF;
              RETURN NEW;
            END $$
            """,
            """
            CREATE TRIGGER dms_keep_filed_document BEFORE UPDATE OF trashed_at ON dms_documents FOR EACH ROW
              WHEN (OLD.trashed_at IS NULL AND NEW.trashed_at IS NOT NULL) EXECUTE FUNCTION dms_keep_filed_document()
            """])
    }

    func revert(on db: any Database) async throws {
        try await run(db, ["DROP TRIGGER dms_keep_filed_document ON dms_documents", "DROP FUNCTION dms_keep_filed_document()",
            "UPDATE dms_documents SET status = CASE WHEN status = 'archived' AND asn IS NULL THEN 'needs_review' ELSE status END, source = 'unknown' WHERE source = 'record'"]
            + Self.checks(sources: Self.oldSources, archived: "'import'"))
    }
}

/// Migration `dms_056_filing_kind`: credit notes filed before their kind was announced were stored as an invoice. Their fixed title says what they are;
/// the kind itself reaches `document_filings` later, with the migration of the module that announces them.
struct CorrectDMSFilingKind: AsyncMigration {
    let name = "dms_056_filing_kind"

    func prepare(on db: any Database) async throws {
        try await run(db, ["""
            UPDATE dms_extractions x SET kind = 'credit_note', updated_at = now() FROM document_filings f JOIN dms_documents d ON d.id = f.document_id AND d.tenant_id = f.tenant_id
            WHERE x.document_id = d.id AND x.tenant_id = d.tenant_id AND d.source = 'record' AND x.kind = 'invoice' AND f.title LIKE 'Gutschrift %'
            """])
    }

    func revert(on db: any Database) async throws {}
}

/// The record a document was filed for. Its module decides who may open it.
struct DMSFiledRecordOut: Content, Sendable, Equatable {
    let type: String
    let id: UUID
}

enum DMSRecordFiling {
    static let batch = 20
    static let linkKind = "attachment"

    /// Code and first name of the document type per category. The code finds the type again after somebody renamed it.
    private static let types = ["outgoing_invoice": "Ausgangsrechnung"]

    static func run(limits: DMSSourceLimits, on s: any SQLDatabase, logger: Logger = Logger(label: "dms.filing")) async throws {
        guard let db = s as? any Database else { throw ConfigError(description: "database_unavailable") }
        for _ in 0..<batch {
            try Task.checkCancellation()
            guard try await next(limits: limits, on: db, logger: logger) else { return }
        }
    }

    /// The record the document was filed for; `nil` for every other document.
    static func record(of document: UUID, tenant: UUID, on s: any SQLDatabase) async throws -> DMSFiledRecordOut? {
        guard let r = try await s.raw("SELECT record_type, record_id FROM document_filings WHERE tenant_id = \(bind: tenant) AND document_id = \(bind: document) ORDER BY created_at, id LIMIT 1").first()
        else { return nil }
        return DMSFiledRecordOut(type: try r.decode(column: "record_type", as: String.self), id: try r.decode(column: "record_id", as: UUID.self))
    }

    /// What is known about a filed document, in the form of a recognition result. Nothing is guessed from the text, so nothing can be read wrongly.
    /// An amount beyond the twelve digits docs can keep is left out.
    /// No due date: whether an own invoice is overdue is known where payments are kept; here it would stay overdue forever.
    static func facts(of document: UUID, tenant: UUID, on s: any SQLDatabase) async throws -> ExtractionResult? {
        guard let r = try await s.raw("""
            SELECT f.kind, f.reference, CASE WHEN abs(f.amount) < 1e12 THEN f.amount END::text AS amount, f.currency, f.doc_date::text AS doc_date FROM document_filings f JOIN dms_documents d ON d.id = f.document_id AND d.tenant_id = f.tenant_id
            WHERE f.tenant_id = \(bind: tenant) AND f.document_id = \(bind: document) AND d.source = \(bind: DMSDocumentSource.record.rawValue) ORDER BY f.created_at, f.id LIMIT 1
            """).first() else { return nil }
        let known = "Aus dem Beleg übernommen"
        let kind = try r.decode(column: "kind", as: String?.self).flatMap(DocumentKind.init(rawValue:)) ?? .invoice
        var facts: [ExtractedFact] = []
        for (type, column) in [(FactType.invoiceNumber, "reference"), (.date, "doc_date"), (.amountGross, "amount")] {
            guard let value = try r.decode(column: column, as: String?.self) else { continue }
            let currency = type == .amountGross ? try r.decode(column: "currency", as: String?.self) : nil
            facts.append(ExtractedFact(type, value: value, currency: currency, confidence: 1, reason: known, source: nil))
        }
        return ExtractionResult(kind: kind, kindScore: 1, kindCertain: true, reasons: [known], scores: [], facts: facts)
    }

    private struct Filing: Sendable {
        let id: UUID, tenant: UUID, recordType: String, recordID: UUID, category: String, title: String, docDate: String?, contact: UUID?, file: UUID
    }

    /// `false` = nothing left to do.
    private static func next(limits: DMSSourceLimits, on db: any Database, logger: Logger) async throws -> Bool {
        let claimed = UnsafeSendableBox<UUID?>(nil)
        do {
            return try await dmsTransaction(db) { tx, t in
                guard let r = try await t.raw("""
                    SELECT f.id, f.tenant_id, f.record_type, f.record_id, f.category, f.title, f.doc_date::text AS doc_date, f.contact_id, f.file_id
                    FROM document_filings f JOIN tenant_modules m ON m.tenant_id = f.tenant_id AND m.module_key = 'dms' AND m.enabled
                    WHERE f.document_id IS NULL AND f.next_attempt_at <= now()
                      AND NOT EXISTS (SELECT 1 FROM installation_modules i WHERE i.module_key = 'dms' AND NOT i.enabled)
                    ORDER BY f.next_attempt_at, f.id LIMIT 1 FOR UPDATE OF f SKIP LOCKED
                    """).first() else { return false }
                let filing = Filing(id: try r.decode(column: "id", as: UUID.self), tenant: try r.decode(column: "tenant_id", as: UUID.self),
                                    recordType: try r.decode(column: "record_type", as: String.self), recordID: try r.decode(column: "record_id", as: UUID.self),
                                    category: try r.decode(column: "category", as: String.self), title: try r.decode(column: "title", as: String.self),
                                    docDate: try r.decode(column: "doc_date", as: String?.self), contact: try r.decode(column: "contact_id", as: UUID?.self),
                                    file: try r.decode(column: "file_id", as: UUID.self))
                claimed.value = filing.id
                let (document, created) = try await file(filing, limits: limits, db: tx, s: t)
                try await t.raw("UPDATE document_filings SET document_id = \(bind: document), filed_at = now(), attempts = attempts + 1 WHERE id = \(bind: filing.id)").run()
                if created { try await DMSExtraction.run(document: document, tenant: filing.tenant, text: "", on: tx) }
                return true
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            guard let id = claimed.value else { throw error }
            logger.warning("filing a record failed", metadata: ["filing": "\(id)", "error": "\(type(of: error))"])
            // Never given up: a finished record belongs into the archive. The pause grows up to a day.
            try await sql(db).raw("""
                UPDATE document_filings SET attempts = attempts + 1, next_attempt_at = now() + least(interval '1 day', interval '1 minute' * power(2, least(attempts, 12)))
                WHERE id = \(bind: id) AND document_id IS NULL
                """).run()
            return true
        }
    }

    private static func file(_ f: Filing, limits: DMSSourceLimits, db: any Database, s: any SQLDatabase) async throws -> (document: UUID, created: Bool) {
        let requestID = "filing-\(f.id.uuidString.lowercased())"
        guard let file = try await FileRecordService(s).stored(f.file, tenant: f.tenant) else { throw DMSError.notFound }
        let type = try await documentType(f.category, tenant: f.tenant, requestID: requestID, on: s)
        // The lock of every upload of the same bytes: a copy somebody uploads at this moment is either found here or finds this document.
        try await DMSUpload.lockBlob(tenant: f.tenant, sha256: file.object.key.sha256, on: s)
        let document: UUID, created: Bool
        if let existing = try await s.raw("""
            SELECT d.id FROM dms_documents d JOIN dms_document_files x ON x.document_id = d.id AND x.tenant_id = d.tenant_id AND x.role = 'original'
            WHERE d.tenant_id = \(bind: f.tenant) AND x.sha256 = \(bind: file.object.key.sha256) AND d.trashed_at IS NULL ORDER BY d.created_at, d.id LIMIT 1 FOR UPDATE OF d
            """).first() {
            document = try existing.decode(column: "id", as: UUID.self); created = false
            try await s.raw("""
                UPDATE dms_documents SET document_type_id = COALESCE(document_type_id, \(bind: type)), doc_date = COALESCE(doc_date, \(bind: f.docDate)::text::date), rev = rev + 1, updated_at = now()
                WHERE tenant_id = \(bind: f.tenant) AND id = \(bind: document)
                """).run()
        } else {
            document = try await create(f, file: file, type: type, limits: limits, requestID: requestID, db: db, s: s); created = true
        }
        try await setCustomer(document, filing: f, requestID: requestID, db: db, s: s)
        // Somebody may have linked an uploaded copy by hand already: that link becomes the reference.
        let linked = try await s.raw("""
            UPDATE links SET source = 'rule' WHERE tenant_id = \(bind: f.tenant) AND from_type = \(bind: f.recordType) AND from_id = \(bind: f.recordID)
              AND to_type = 'dms.document' AND to_id = \(bind: document) AND kind = \(bind: linkKind) AND removed_at IS NULL RETURNING id
            """).first() != nil
        if !linked {
            _ = try await LinkService.create(tenant: f.tenant, actor: nil, body: LinkBody(from_type: f.recordType, from_id: f.recordID, to_type: "dms.document", to_id: document, kind: linkKind, source: "rule"),
                                             requestID: requestID, on: db)
        }
        try await AuditLog.record(AuditEvent(action: "dms.document.filed", tenant: f.tenant, subjectType: "dms.document", subjectID: document.uuidString,
                                             meta: ["category": .safe(f.category)], requestID: requestID), on: s)
        return (document, created)
    }

    /// Who, what and when are known from the record, so there is nothing to recognise or to review: the text is only read for the search.
    private static func create(_ f: Filing, file: StoredFileRecord, type: UUID, limits: DMSSourceLimits, requestID: String, db: any Database, s: any SQLDatabase) async throws -> UUID {
        let ocr = try await limits.resolved(tenant: f.tenant, on: s).ocrEnabled
        let out = try await DMSDocuments.create(tenant: f.tenant, actor: nil, requestID: requestID, doc: .init(
            title: f.title, docDate: f.docDate, typeID: type, originalName: f.title.replacingOccurrences(of: "/", with: "-") + ".pdf", archive: false, kind: .pdf,
            stored: file.object, backend: file.backend, quotaBytes: .max, ocrPriority: ocr ? DMSOCR.priorityBulk : nil, ingestSource: .api, documentSource: .record), on: db)
        try await s.raw("UPDATE dms_documents SET status = 'archived' WHERE tenant_id = \(bind: f.tenant) AND id = \(bind: out.id)").run()
        if !ocr, let item = out.ingest_item_id {
            for state in [DMSIngest.State.ocrQueued, .ocrDone, .classified, .done] { try await DMSIngest.advance(item, tenant: f.tenant, to: state, on: s) }
            try await DMSThumbnail.enqueue(document: out.id, tenant: f.tenant, on: s)
        }
        return out.id
    }

    /// The customer as correspondent, unless somebody set one already. A customer that no longer exists is left out.
    private static func setCustomer(_ document: UUID, filing f: Filing, requestID: String, db: any Database, s: any SQLDatabase) async throws {
        guard let announced = f.contact else { return }
        let contact = try await ContactService.mergeTarget(of: announced, tenant: f.tenant, on: s)
        guard try await ContactService.exists(contact, tenant: f.tenant, on: s) else { return }
        let links = try await LinkService.list(tenant: f.tenant, type: "dms.document", id: document, includeRemoved: false, on: db)
        guard !links.contains(where: { $0.to_type == "contact" && $0.kind == DMSDocuments.correspondentKind }) else { return }
        _ = try await LinkService.create(tenant: f.tenant, actor: nil, body: LinkBody(from_type: "dms.document", from_id: document, to_type: "contact", to_id: contact,
                                                                                     kind: DMSDocuments.correspondentKind, source: "rule"), requestID: requestID, on: db)
    }

    private static func documentType(_ category: String, tenant: UUID, requestID: String, on s: any SQLDatabase) async throws -> UUID {
        guard let name = types[category] else { throw DMSError.invalid("category") }
        func find() async throws -> UUID? {
            try await s.raw("""
                SELECT id FROM dms_document_types WHERE tenant_id = \(bind: tenant) AND (code = \(bind: category) OR lower(name) = lower(\(bind: name)))
                ORDER BY (code IS NOT NULL AND code = \(bind: category)) DESC LIMIT 1
                """).first()?.decode(column: "id", as: UUID.self)
        }
        if let id = try await find() {
            try await s.raw("UPDATE dms_document_types SET code = \(bind: category) WHERE tenant_id = \(bind: tenant) AND id = \(bind: id) AND code IS NULL").run()
            return id
        }
        if let row = try await s.raw("INSERT INTO dms_document_types (tenant_id, name, code) VALUES (\(bind: tenant), \(bind: name), \(bind: category)) ON CONFLICT DO NOTHING RETURNING id").first() {
            let id = try row.decode(column: "id", as: UUID.self)
            try await AuditLog.record(AuditEvent(action: "dms.type.created", tenant: tenant, subjectType: "dms.type", subjectID: id.uuidString, requestID: requestID), on: s)
            return id
        }
        // another worker created it a moment ago
        guard let id = try await find() else { throw DMSError.notFound }
        return id
    }
}
