import Fluent
import HubCore

// Card 1EC875E5: a logo of one's own on the standard layout. Expand-only:
//  - `invoice_layouts.is_standard`: the one row per tenant that holds the versions of its standard layout. It is no entry of the list of layouts.
//  - `invoice_previews`: the preview of the standard layout without a logo has no layout version.
struct CreateInvoiceStandardLogo: AsyncMigration {
    let name = "invoice_058_standard_logo"

    private static func source(_ layoutPreview: String) -> String {
        """
        ALTER TABLE invoice_previews DROP CONSTRAINT invoice_previews_source, ADD CONSTRAINT invoice_previews_source CHECK (
          (document_id IS NOT NULL AND report_filename IS NULL) OR
          (document_id IS NULL AND layout_version_id IS NULL AND report_filename IS NOT NULL AND report_filename ~ '^(euer|ust)-[0-9-]{21}$') OR
          (\(layoutPreview)))
        """
    }

    func prepare(on db: any Database) async throws {
        try await run(db, [
            "ALTER TABLE invoice_layouts ADD COLUMN is_standard boolean NOT NULL DEFAULT false",
            "CREATE UNIQUE INDEX invoice_layouts_standard ON invoice_layouts (tenant_id) WHERE is_standard",
            Self.source("document_id IS NULL AND report_filename IS NULL")])
    }

    func revert(on db: any Database) async throws {
        try await run(db, [
            "DELETE FROM jobs WHERE id IN (SELECT job_id FROM invoice_previews WHERE document_id IS NULL AND report_filename IS NULL AND layout_version_id IS NULL)",
            "DELETE FROM invoice_previews WHERE document_id IS NULL AND report_filename IS NULL AND layout_version_id IS NULL",
            Self.source("document_id IS NULL AND report_filename IS NULL AND layout_version_id IS NOT NULL"),
            // Finished invoices keep their version; the older code must not list the row as a layout of its own
            "UPDATE invoice_layouts SET archived_at = now() WHERE is_standard",
            "DROP INDEX invoice_layouts_standard",
            "ALTER TABLE invoice_layouts DROP COLUMN is_standard"])
    }
}
