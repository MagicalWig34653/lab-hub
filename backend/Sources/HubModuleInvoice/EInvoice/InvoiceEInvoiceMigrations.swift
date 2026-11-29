import Fluent
import SQLKit
import HubCore

// WP-R5 E-Rechnung zu finalen Belegen. Modul-Migration, Expand-only (eine neue Spalte ohne Pflicht, eine neue Tabelle).
//  `buyer_reference`: Käuferreferenz bzw. Leitweg-ID (BT-10), Teil des Beleginhalts.
//  `invoice_einvoices`: je finalem Beleg und Profil höchstens eine Zeile, entstanden im Render-Job zusammen mit dem PDF. Sie hält entweder die
//  gespeicherte XML-Datei (mit Prüfsumme) oder die Gründe, warum es keine gibt. Nie geändert, nie gelöscht; die Datei bleibt wie das PDF (F-37).

/// F-40 (d), Entscheidung 29.11.2026: Einstellung je Mandant, die das Finalisieren ablehnt, wenn keine E-Rechnung entstehen kann. Standard aus.
struct CreateInvoiceEInvoicePolicy: AsyncMigration {
    let name = "invoice_034_einvoice_policy"

    func prepare(on db: any Database) async throws {
        try await run(db, ["ALTER TABLE invoice_settings ADD COLUMN require_einvoice boolean NOT NULL DEFAULT false"])
    }

    func revert(on db: any Database) async throws {
        try await run(db, ["ALTER TABLE invoice_settings DROP COLUMN require_einvoice"])
    }
}

struct CreateInvoiceEInvoice: AsyncMigration {
    let name = "invoice_033_einvoice"

    func prepare(on db: any Database) async throws {
        try await run(db, [
            "ALTER TABLE invoice_documents ADD COLUMN buyer_reference text CHECK (buyer_reference IS NULL OR char_length(buyer_reference) <= 200)",
            """
            CREATE TABLE invoice_einvoices (tenant_id uuid NOT NULL, document_id uuid NOT NULL, profile text NOT NULL CHECK (profile IN ('en16931', 'xrechnung')),
              file_id uuid REFERENCES files (id) ON DELETE RESTRICT, xml_sha256 text CHECK (xml_sha256 ~ '^[0-9a-f]{64}$'),
              issues jsonb NOT NULL CHECK (jsonb_typeof(issues) = 'array'), generator_version integer NOT NULL CHECK (generator_version >= 1),
              created_at timestamptz NOT NULL DEFAULT now(),
              PRIMARY KEY (document_id, profile), FOREIGN KEY (tenant_id, document_id) REFERENCES invoice_documents (tenant_id, id) ON DELETE RESTRICT,
              CHECK ((file_id IS NULL) = (xml_sha256 IS NULL)), CHECK ((file_id IS NULL) = (jsonb_array_length(issues) > 0)))
            """,
            "CREATE INDEX invoice_einvoices_file ON invoice_einvoices (file_id) WHERE file_id IS NOT NULL",
            """
            CREATE OR REPLACE FUNCTION invoice_einvoices_guard() RETURNS trigger LANGUAGE plpgsql AS $$
            BEGIN
              IF TG_OP <> 'INSERT' THEN RAISE EXCEPTION 'e-invoice is immutable' USING ERRCODE = '23000'; END IF;
              IF NOT EXISTS (SELECT 1 FROM invoice_documents d WHERE d.id = NEW.document_id AND d.tenant_id = NEW.tenant_id AND d.status = 'final'
                             AND d.kind IN ('invoice', 'credit_note')) THEN
                RAISE EXCEPTION 'e-invoice needs a final invoice or credit note' USING ERRCODE = '23000';
              END IF;
              IF NEW.file_id IS NOT NULL AND NOT EXISTS (SELECT 1 FROM files f WHERE f.id = NEW.file_id AND f.tenant_id = NEW.tenant_id AND f.sha256 = NEW.xml_sha256) THEN
                RAISE EXCEPTION 'e-invoice needs a file of the same tenant with the same checksum' USING ERRCODE = '23503';
              END IF;
              RETURN NEW;
            END $$
            """,
            "CREATE TRIGGER invoice_einvoices_guard BEFORE INSERT OR UPDATE OR DELETE ON invoice_einvoices FOR EACH ROW EXECUTE FUNCTION invoice_einvoices_guard()",
            """
            CREATE OR REPLACE FUNCTION invoice_einvoices_no_truncate() RETURNS trigger LANGUAGE plpgsql AS $$
            BEGIN RAISE EXCEPTION 'e-invoices are never truncated' USING ERRCODE = '23000'; END $$
            """,
            "CREATE TRIGGER invoice_einvoices_no_truncate BEFORE TRUNCATE ON invoice_einvoices FOR EACH STATEMENT EXECUTE FUNCTION invoice_einvoices_no_truncate()"])
    }

    func revert(on db: any Database) async throws {
        try await run(db, [
            "DROP TABLE invoice_einvoices",
            "DROP FUNCTION invoice_einvoices_no_truncate()", "DROP FUNCTION invoice_einvoices_guard()",
            "ALTER TABLE invoice_documents DROP COLUMN buyer_reference"])
    }
}
