import Fluent
import SQLKit
import HubCore

/// Card 87B0610A: announces every finished invoice and credit note in `document_filings` of the core, in the transaction that stores its PDF.
/// A trigger on `invoice_render_states` instead of a call in the job: every path that finishes a PDF is covered, also a worker of the previous version during an update.
/// Invoices that are finished already are announced once by the migration.
struct CreateInvoiceDocumentFiling: AsyncMigration {
    let name = "invoice_057_document_filing"

    /// `kind`: with the kind of the record (`invoice_059_filing_kind`).
    static func announce(kind: Bool) -> String { """
        INSERT INTO document_filings (tenant_id, record_type, record_id, category, title, doc_date, contact_id, reference, amount, currency, file_id\(kind ? ", kind" : ""))
        SELECT d.tenant_id, 'invoice.document', d.id, 'outgoing_invoice',
               left(CASE d.kind WHEN 'credit_note' THEN 'Gutschrift ' ELSE 'Rechnung ' END || COALESCE(d.number, ''), 300), d.issue_date, d.contact_id, left(d.number, 100), round(d.gross_total, 2), d.currency, r.file_id\(kind ? ", d.kind" : "")
        FROM invoice_render_states r JOIN invoice_documents d ON d.id = r.document_id AND d.tenant_id = r.tenant_id
        WHERE d.kind IN ('invoice', 'credit_note')
        """ }

    func prepare(on db: any Database) async throws {
        try await run(db, [
            """
            CREATE OR REPLACE FUNCTION invoice_announce_filing() RETURNS trigger LANGUAGE plpgsql AS $$
            BEGIN
              \(Self.announce(kind: false)) AND r.id = NEW.id ON CONFLICT (tenant_id, record_type, record_id) DO NOTHING;
              RETURN NULL;
            END $$
            """,
            "CREATE TRIGGER invoice_announce_filing AFTER INSERT ON invoice_render_states FOR EACH ROW EXECUTE FUNCTION invoice_announce_filing()",
            "\(Self.announce(kind: false)) ON CONFLICT (tenant_id, record_type, record_id) DO NOTHING"])
    }

    func revert(on db: any Database) async throws {
        try await run(db, ["DROP TRIGGER invoice_announce_filing ON invoice_render_states", "DROP FUNCTION invoice_announce_filing()"])
    }
}

/// Card 87B0610A: the announcement carries the kind, so a credit note is not shown as an invoice in the archive. Records announced before get it here.
/// Replaces the trigger function in place: an older instance that still runs during an update announces the kind, too.
struct CreateInvoiceFilingKind: AsyncMigration {
    let name = "invoice_059_filing_kind"

    private static func function(kind: Bool) -> String {
        """
        CREATE OR REPLACE FUNCTION invoice_announce_filing() RETURNS trigger LANGUAGE plpgsql AS $$
        BEGIN
          \(CreateInvoiceDocumentFiling.announce(kind: kind)) AND r.id = NEW.id ON CONFLICT (tenant_id, record_type, record_id) DO NOTHING;
          RETURN NULL;
        END $$
        """
    }

    func prepare(on db: any Database) async throws {
        try await run(db, [Self.function(kind: true),
            "UPDATE document_filings f SET kind = d.kind FROM invoice_documents d WHERE f.record_type = 'invoice.document' AND d.id = f.record_id AND d.tenant_id = f.tenant_id AND f.kind IS NULL"])
    }

    func revert(on db: any Database) async throws { try await run(db, [Self.function(kind: false)]) }
}
