import Fluent
import SQLKit
import HubCore

// Positional layouts from `.taxlayout` files. Expand-only:
//  - `invoice_layouts.archived_at`: a deleted layout leaves the lists; its versions stay, because finished documents keep theirs.
//  - `invoice_layout_fonts`: fonts a tenant uploaded (bytes in the object store, never in an image). Foreign key without CASCADE, as for logos.
//  - `invoice_layout_assets`: letterhead logos come in print resolution, so the limits grow.
//  - `invoice_settings`: second sender line, mobile and fax number.
//  - `invoice_previews`: a preview may belong to a layout (invented data) instead of a document or a report.

struct CreateInvoicePositionalLayouts: AsyncMigration {
    let name = "invoice_052_positional_layouts"

    private static let oldSource = """
        (document_id IS NOT NULL AND report_filename IS NULL) OR
        (document_id IS NULL AND layout_version_id IS NULL AND report_filename IS NOT NULL AND report_filename ~ '^(euer|ust)-[0-9-]{21}$')
        """

    func prepare(on db: any Database) async throws {
        try await run(db, [
            "ALTER TABLE invoice_layouts ADD COLUMN archived_at timestamptz",
            """
            CREATE TABLE invoice_layout_fonts (id uuid PRIMARY KEY DEFAULT gen_random_uuid(), tenant_id uuid NOT NULL REFERENCES tenants (id),
              sha256 text NOT NULL CHECK (sha256 ~ '^[0-9a-f]{64}$'), file_id uuid NOT NULL REFERENCES files (id) ON DELETE RESTRICT,
              label text NOT NULL CHECK (char_length(label) BETWEEN 1 AND 100), content_type text NOT NULL CHECK (content_type IN ('font/ttf', 'font/otf')),
              size_bytes bigint NOT NULL CHECK (size_bytes BETWEEN 1 AND 5242880), created_at timestamptz NOT NULL DEFAULT now(), UNIQUE (tenant_id, sha256))
            """,
            """
            ALTER TABLE invoice_layout_assets DROP CONSTRAINT invoice_layout_assets_width_check, DROP CONSTRAINT invoice_layout_assets_height_check,
              DROP CONSTRAINT invoice_layout_assets_size_bytes_check,
              ADD CONSTRAINT invoice_layout_assets_width_check CHECK (width BETWEEN 1 AND 6000), ADD CONSTRAINT invoice_layout_assets_height_check CHECK (height BETWEEN 1 AND 6000),
              ADD CONSTRAINT invoice_layout_assets_size_bytes_check CHECK (size_bytes BETWEEN 1 AND 4194304)
            """,
            """
            ALTER TABLE invoice_settings ADD COLUMN sender_addition text CHECK (char_length(sender_addition) <= 200),
              ADD COLUMN mobile text CHECK (char_length(mobile) <= 50), ADD COLUMN fax text CHECK (char_length(fax) <= 50)
            """,
            """
            ALTER TABLE invoice_previews DROP CONSTRAINT invoice_previews_source, ADD CONSTRAINT invoice_previews_source CHECK (
              \(Self.oldSource) OR (document_id IS NULL AND report_filename IS NULL AND layout_version_id IS NOT NULL))
            """])
    }

    func revert(on db: any Database) async throws {
        // Logos above the old limits stay (NOT VALID): a layout or a finished document may use them.
        try await run(db, [
            "DELETE FROM jobs WHERE id IN (SELECT job_id FROM invoice_previews WHERE document_id IS NULL AND report_filename IS NULL)",
            "DELETE FROM invoice_previews WHERE document_id IS NULL AND report_filename IS NULL",
            "ALTER TABLE invoice_previews DROP CONSTRAINT invoice_previews_source, ADD CONSTRAINT invoice_previews_source CHECK (\(Self.oldSource))",
            "ALTER TABLE invoice_settings DROP COLUMN sender_addition, DROP COLUMN mobile, DROP COLUMN fax",
            """
            ALTER TABLE invoice_layout_assets DROP CONSTRAINT invoice_layout_assets_width_check, DROP CONSTRAINT invoice_layout_assets_height_check,
              DROP CONSTRAINT invoice_layout_assets_size_bytes_check,
              ADD CONSTRAINT invoice_layout_assets_width_check CHECK (width BETWEEN 1 AND 2000) NOT VALID,
              ADD CONSTRAINT invoice_layout_assets_height_check CHECK (height BETWEEN 1 AND 2000) NOT VALID,
              ADD CONSTRAINT invoice_layout_assets_size_bytes_check CHECK (size_bytes BETWEEN 1 AND 524288) NOT VALID
            """,
            "DROP TABLE invoice_layout_fonts",
            "ALTER TABLE invoice_layouts DROP COLUMN archived_at"])
    }
}
