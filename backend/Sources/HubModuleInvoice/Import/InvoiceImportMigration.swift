import Fluent
import HubCore

// WP-R4b: staging and provenance of the invoice import. Module migration: `schema_version` stays unchanged (module state lives in `_fluent_migrations`).
struct CreateInvoiceImport: AsyncMigration {
    let name = "invoice_035_sync_import"

    func prepare(on db: any Database) async throws {
        try await run(db, [
            """
            CREATE TABLE invoice_sync_runs (
              id uuid PRIMARY KEY DEFAULT gen_random_uuid(), tenant_id uuid NOT NULL REFERENCES tenants (id),
              snapshot_id uuid NOT NULL, manifest_sha256 text NOT NULL,
              manifest text, report text, receipt text,
              expires_at timestamptz NOT NULL DEFAULT (now() + interval '24 hours'),
              UNIQUE (tenant_id, snapshot_id), UNIQUE (tenant_id, id))
            """,
            "CREATE INDEX invoice_sync_runs_expiry ON invoice_sync_runs (expires_at) WHERE manifest IS NOT NULL",
            """
            CREATE TABLE invoice_sync_blobs (
              tenant_id uuid NOT NULL, run_id uuid NOT NULL, sha256 text NOT NULL, data bytea NOT NULL,
              PRIMARY KEY (tenant_id, run_id, sha256),
              FOREIGN KEY (tenant_id, run_id) REFERENCES invoice_sync_runs (tenant_id, id) ON DELETE CASCADE)
            """,
            """
            CREATE TABLE invoice_sync_series (
              tenant_id uuid NOT NULL, source_id uuid NOT NULL, series_id uuid NOT NULL,
              PRIMARY KEY (tenant_id, source_id), UNIQUE (tenant_id, series_id),
              FOREIGN KEY (tenant_id, series_id) REFERENCES invoice_series (tenant_id, id))
            """,
            """
            CREATE TABLE invoice_sync_documents (
              tenant_id uuid NOT NULL REFERENCES tenants (id), origin_ref text NOT NULL,
              document_id uuid, fingerprint text NOT NULL, historical boolean NOT NULL,
              PRIMARY KEY (tenant_id, origin_ref), UNIQUE (tenant_id, document_id),
              FOREIGN KEY (tenant_id, document_id) REFERENCES invoice_documents (tenant_id, id) ON DELETE SET NULL (document_id))
            """,
            "CREATE UNIQUE INDEX files_tenant_id_id ON files (tenant_id, id)",
            """
            CREATE TABLE invoice_sync_attachments (
              tenant_id uuid NOT NULL, document_id uuid NOT NULL, position integer NOT NULL,
              file_id uuid NOT NULL, role text NOT NULL CHECK (role IN ('attachment', 'final_pdf')),
              filename text NOT NULL, media_type text NOT NULL,
              PRIMARY KEY (tenant_id, document_id, position),
              FOREIGN KEY (tenant_id, document_id) REFERENCES invoice_documents (tenant_id, id) ON DELETE CASCADE,
              FOREIGN KEY (tenant_id, file_id) REFERENCES files (tenant_id, id))
            """,
            "CREATE UNIQUE INDEX invoice_sync_original_pdf ON invoice_sync_attachments (tenant_id, document_id) WHERE role = 'final_pdf'"
        ])
    }

    func revert(on db: any Database) async throws {
        try await run(db, [
            """
            DO $$ BEGIN
              IF EXISTS (SELECT 1 FROM invoice_sync_runs WHERE receipt IS NOT NULL) THEN
                RAISE EXCEPTION 'Cannot remove invoice import provenance after a committed transfer';
              END IF;
            END $$;
            """,
            "DROP TABLE invoice_sync_attachments",
            "DROP INDEX files_tenant_id_id",
            "DROP TABLE invoice_sync_documents",
            "DROP TABLE invoice_sync_series",
            "DROP TABLE invoice_sync_blobs",
            "DROP TABLE invoice_sync_runs"
        ])
    }
}
