import Vapor
import Fluent
import SQLKit
import HubCore

// Card C7552498: "Art" (detected, `dms_extractions.kind`) and "Dokumenttyp" (own list, `dms_document_types`) are one field. A document stores its kind as a row of
// the own list (`document_type_id`, also called `kind_id`); every row counts as one built-in kind (`counts_as`). Without a choice the detected kind shows.
// Expand only: both old values stay where they were, so the previous release keeps working after a rollback (removal not before the release after next).

struct CreateDMSKinds: AsyncMigration {
    let name = "dms_059_kinds"
    private static let kinds = "'invoice', 'credit_note', 'receipt', 'contract', 'letter', 'bank_statement', 'insurance', 'tax_notice', 'reminder', 'other'"

    func prepare(on db: any Database) async throws {
        try await run(db, [
            "ALTER TABLE dms_document_types ADD COLUMN counts_as text CHECK (counts_as IN (\(Self.kinds)))",
            // The detected kind that disagreed with the chosen one at the update; the chosen one wins. NULL = nothing to look at.
            "ALTER TABLE dms_documents ADD COLUMN kind_conflict text",
            """
            CREATE OR REPLACE FUNCTION dms_kind_of_name(n text) RETURNS text LANGUAGE sql IMMUTABLE AS $$
              SELECT CASE
                WHEN lower(n) IN ('invoice', 'rechnung', 'eingangsrechnung', 'ausgangsrechnung', 'rechnungen') THEN 'invoice'
                WHEN lower(n) IN ('credit_note', 'credit note', 'gutschrift', 'gutschriften') THEN 'credit_note'
                WHEN lower(n) IN ('receipt', 'quittung', 'kassenbon', 'beleg', 'belege') THEN 'receipt'
                WHEN lower(n) IN ('contract', 'vertrag', 'verträge') THEN 'contract'
                WHEN lower(n) IN ('letter', 'brief', 'briefe', 'behoerdenbrief', 'behördenbrief') THEN 'letter'
                WHEN lower(n) IN ('bank_statement', 'bank statement', 'kontoauszug', 'kontoauszüge') THEN 'bank_statement'
                WHEN lower(n) IN ('insurance', 'versicherung') THEN 'insurance'
                WHEN lower(n) IN ('tax_notice', 'tax notice', 'steuerbescheid', 'finanzamt') THEN 'tax_notice'
                WHEN lower(n) IN ('reminder', 'mahnung', 'zahlungserinnerung') THEN 'reminder'
                WHEN lower(n) IN ('other', 'sonstiges') THEN 'other'
              END
            $$
            """,
            // Existing own kinds: by name or code, else what most of their documents were detected as, else "other".
            """
            UPDATE dms_document_types t SET counts_as = COALESCE(dms_kind_of_name(t.name), dms_kind_of_name(t.code),
              (SELECT x.kind FROM dms_documents d JOIN dms_extractions x ON x.tenant_id = d.tenant_id AND x.document_id = d.id
               WHERE d.tenant_id = t.tenant_id AND d.document_type_id = t.id AND x.kind_certain AND x.kind IN (\(Self.kinds)) AND x.kind <> 'other'
               GROUP BY x.kind
               HAVING count(*) * 2 > (SELECT count(*) FROM dms_documents d2 JOIN dms_extractions x2 ON x2.tenant_id = d2.tenant_id AND x2.document_id = d2.id
                                      WHERE d2.tenant_id = t.tenant_id AND d2.document_type_id = t.id AND x2.kind_certain)),
              'other')
            """,
            """
            UPDATE dms_documents d SET kind_conflict = x.kind FROM dms_document_types t, dms_extractions x
            WHERE t.tenant_id = d.tenant_id AND t.id = d.document_type_id AND x.tenant_id = d.tenant_id AND x.document_id = d.id
              AND x.kind_certain AND x.kind <> 'other' AND x.kind <> t.counts_as
              AND NOT (x.kind = 'credit_note' AND t.counts_as = 'invoice')
            """,
            // New rows from the import, filed records or the previous release after a rollback.
            """
            CREATE OR REPLACE FUNCTION dms_default_counts_as() RETURNS trigger LANGUAGE plpgsql AS $$
            BEGIN
              NEW.counts_as := COALESCE(NEW.counts_as, dms_kind_of_name(NEW.name), dms_kind_of_name(NEW.code), 'other');
              RETURN NEW;
            END $$
            """,
            "CREATE TRIGGER dms_document_types_counts_as BEFORE INSERT ON dms_document_types FOR EACH ROW EXECUTE FUNCTION dms_default_counts_as()",
            """
            CREATE OR REPLACE FUNCTION dms_clear_kind_conflict() RETURNS trigger LANGUAGE plpgsql AS $$
            BEGIN
              NEW.kind_conflict := NULL;
              RETURN NEW;
            END $$
            """,
            """
            CREATE TRIGGER dms_documents_kind_conflict BEFORE UPDATE ON dms_documents FOR EACH ROW
            WHEN (OLD.document_type_id IS DISTINCT FROM NEW.document_type_id) EXECUTE FUNCTION dms_clear_kind_conflict()
            """,
            // An own kind that now counts as the detected one no longer contradicts it.
            """
            CREATE OR REPLACE FUNCTION dms_resolve_kind_conflicts() RETURNS trigger LANGUAGE plpgsql AS $$
            BEGIN
              UPDATE dms_documents SET kind_conflict = NULL WHERE tenant_id = NEW.tenant_id AND document_type_id = NEW.id AND kind_conflict = NEW.counts_as;
              RETURN NULL;
            END $$
            """,
            "CREATE TRIGGER dms_document_types_kind_conflicts AFTER UPDATE OF counts_as ON dms_document_types FOR EACH ROW EXECUTE FUNCTION dms_resolve_kind_conflicts()"])
    }

    func revert(on db: any Database) async throws {
        try await run(db, [
            "DROP TRIGGER IF EXISTS dms_documents_kind_conflict ON dms_documents",
            "DROP TRIGGER IF EXISTS dms_document_types_kind_conflicts ON dms_document_types",
            "DROP FUNCTION IF EXISTS dms_resolve_kind_conflicts()",
            "DROP TRIGGER IF EXISTS dms_document_types_counts_as ON dms_document_types",
            "DROP FUNCTION IF EXISTS dms_clear_kind_conflict()", "DROP FUNCTION IF EXISTS dms_default_counts_as()", "DROP FUNCTION IF EXISTS dms_kind_of_name(text)",
            "ALTER TABLE dms_documents DROP COLUMN IF EXISTS kind_conflict",
            "ALTER TABLE dms_document_types DROP COLUMN IF EXISTS counts_as"])
    }
}

enum DMSKinds {
    /// The kind a document counts as (aliases `d` = dms_documents, `x` = dms_extractions): the chosen one, else the detected one.
    /// A credit note is filed with the invoices (card 87B0610A) and stays a credit note there.
    static let effective = "COALESCE((SELECT CASE WHEN ot.counts_as = 'invoice' AND x.kind = 'credit_note' THEN x.kind ELSE ot.counts_as END FROM dms_document_types ot WHERE ot.tenant_id = d.tenant_id AND ot.id = d.document_type_id), x.kind)"
    static let certain = "CASE WHEN d.document_type_id IS NOT NULL THEN true ELSE x.kind_certain END"

    /// `kind_id` is the new name of `document_type_id`; during the transition both are taken, never with two different values.
    static func merged(_ kindID: UUID?, _ typeID: UUID?) throws -> UUID? {
        if let kindID, let typeID, kindID != typeID { throw DMSError.invalid("kind_id", "conflicting") }
        return kindID ?? typeID
    }

    static func queryID(_ req: Request) throws -> UUID? {
        func read(_ name: String) throws -> UUID? {
            guard let raw: String = req.query[name] else { return nil }
            guard let id = UUID(uuidString: raw) else { throw DMSError.invalid(name) }
            return id
        }
        return try merged(try read("kind_id"), try read("document_type_id"))
    }

    /// Names (lowercased) under which an own kind is the built-in one; the first is used when it is created.
    private static let builtIn: [DocumentKind: [String]] = [
        .invoice: ["Rechnung", "invoice"], .creditNote: ["Gutschrift", "credit_note", "credit note"], .receipt: ["Beleg", "receipt", "quittung"], .contract: ["Vertrag", "contract"], .letter: ["Brief", "letter"],
        .bankStatement: ["Kontoauszug", "bank_statement", "bank statement"], .insurance: ["Versicherung", "insurance"],
        .taxNotice: ["Steuerbescheid", "tax_notice", "tax notice"], .reminder: ["Mahnung", "reminder"], .other: ["Sonstiges", "other"]]

    /// The row of a built-in kind, created on first use. Members may do this: they choose from a fixed list and cannot name anything.
    static func ensure(_ kind: DocumentKind, tenant: UUID, actor: UUID, requestID: String, on s: any SQLDatabase) async throws -> UUID {
        let names = builtIn[kind]!, lower = names.map { $0.lowercased() }
        func find() async throws -> UUID? {
            try await s.raw("""
                SELECT id FROM dms_document_types WHERE tenant_id = \(bind: tenant) AND (lower(name) = ANY(\(bind: lower)::text[]) OR code = \(bind: kind.rawValue))
                ORDER BY (lower(name) = ANY(\(bind: lower)::text[])) DESC, created_at, id LIMIT 1
                """).first()?.decode(column: "id", as: UUID.self)
        }
        if let id = try await find() { return id }
        if let row = try await s.raw("""
            INSERT INTO dms_document_types (tenant_id, name, code, counts_as) VALUES (\(bind: tenant), \(bind: names[0]), \(bind: kind.rawValue), \(bind: kind.rawValue))
            ON CONFLICT DO NOTHING RETURNING id
            """).first() {
            let id = try row.decode(column: "id", as: UUID.self)
            try await AuditLog.record(AuditEvent(action: "dms.type.created", actor: actor, tenant: tenant, subjectType: "dms.type", subjectID: id.uuidString, requestID: requestID), on: s)
            return id
        }
        guard let id = try await find() else { throw HubError(.conflict, "conflict") }
        return id
    }

    struct Conflicts: Content, Sendable { let count: Int }

    static func conflicts(tenant: UUID, on s: any SQLDatabase) async throws -> Conflicts {
        let n = try await s.raw("SELECT count(*)::bigint AS n FROM dms_documents WHERE tenant_id = \(bind: tenant) AND trashed_at IS NULL AND kind_conflict IS NOT NULL")
            .first()?.decode(column: "n", as: Int64.self) ?? 0
        return Conflicts(count: Int(n))
    }

    static func acknowledge(tenant: UUID, actor: UUID, requestID: String, on db: any Database) async throws {
        try await dmsTransaction(db) { _, s in
            let rows = try await s.raw("UPDATE dms_documents SET kind_conflict = NULL WHERE tenant_id = \(bind: tenant) AND kind_conflict IS NOT NULL RETURNING id").all()
            try await AuditLog.record(AuditEvent(action: "dms.kind_conflicts.acknowledged", actor: actor, tenant: tenant, subjectType: "dms.kind_conflicts",
                                                 subjectID: tenant.uuidString, meta: ["documents": .number(Int64(rows.count))], requestID: requestID), on: s)
        }
    }
}
