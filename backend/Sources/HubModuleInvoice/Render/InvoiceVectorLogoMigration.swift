import Fluent
import HubCore

// Card E17CDF68: SVG and PDF logos. Expand-only:
//  - `invoice_layout_assets`: two more types; `print_svg` is the checked SVG that is printed and shown, the uploaded file stays for the export.
//  - `invoice_logo_checks`: a file on its way through the worker, gone with the answer. One left behind by a stopped instance expires after five minutes and goes with the next preview or check.
struct CreateInvoiceVectorLogos: AsyncMigration {
    let name = "invoice_060_vector_logos"

    func prepare(on db: any Database) async throws {
        try await run(db, [
            // NOT VALID: after a revert, vector logos in use are still there without `print_svg`; uploading the file again fills it
            """
            ALTER TABLE invoice_layout_assets ADD COLUMN print_svg text CHECK (octet_length(print_svg) <= 4194304),
              DROP CONSTRAINT invoice_layout_assets_content_type_check,
              ADD CONSTRAINT invoice_layout_assets_content_type_check CHECK (content_type IN ('image/png', 'image/jpeg', 'image/svg+xml', 'application/pdf')),
              ADD CONSTRAINT invoice_layout_assets_print_svg CHECK ((content_type IN ('image/svg+xml', 'application/pdf')) = (print_svg IS NOT NULL)) NOT VALID
            """,
            """
            CREATE TABLE invoice_logo_checks (id uuid PRIMARY KEY, tenant_id uuid NOT NULL REFERENCES tenants (id) ON DELETE CASCADE,
              content_type text NOT NULL CHECK (content_type IN ('image/svg+xml', 'application/pdf')), input bytea NOT NULL CHECK (octet_length(input) <= 4194304),
              result text, svg text, width double precision, height double precision, created_at timestamptz NOT NULL DEFAULT now(), expires_at timestamptz NOT NULL)
            """,
            "CREATE INDEX invoice_logo_checks_tenant ON invoice_logo_checks (tenant_id, expires_at)"])
    }

    func revert(on db: any Database) async throws {
        try await run(db, [
            "DROP TABLE invoice_logo_checks",
            """
            ALTER TABLE invoice_layout_assets DROP CONSTRAINT invoice_layout_assets_print_svg, DROP COLUMN print_svg, DROP CONSTRAINT invoice_layout_assets_content_type_check,
              ADD CONSTRAINT invoice_layout_assets_content_type_check CHECK (content_type IN ('image/png', 'image/jpeg')) NOT VALID
            """])
    }
}
