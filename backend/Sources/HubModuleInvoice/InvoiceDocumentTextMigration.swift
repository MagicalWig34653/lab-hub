import Fluent
import HubCore

// Card 694E14F5: headings between the lines, a service date that names only the month, and an opening text the company suggests. Expand only: until the
// update has reached every instance, an older one prints a heading as a plain text line and a month as its last day.
struct CreateInvoiceDocumentTexts: AsyncMigration {
    let name = "invoice_055_document_texts"

    private static func lineChecks(_ textKinds: String) -> String {
        """
        ALTER TABLE invoice_lines DROP CONSTRAINT invoice_lines_kind_check, DROP CONSTRAINT invoice_lines_check,
          ADD CONSTRAINT invoice_lines_kind_check CHECK (kind IN ('item', \(textKinds))),
          ADD CONSTRAINT invoice_lines_check CHECK (kind IN (\(textKinds)) OR (quantity IS NOT NULL AND unit_price IS NOT NULL AND tax_rate IS NOT NULL))
        """
    }

    func prepare(on db: any Database) async throws {
        try await run(db, [
            Self.lineChecks("'text', 'heading'"),
            "ALTER TABLE invoice_documents ADD COLUMN delivery_period text NOT NULL DEFAULT 'day' CHECK (delivery_period IN ('day', 'month'))",
            "ALTER TABLE invoice_settings ADD COLUMN header_text text CHECK (header_text IS NULL OR char_length(header_text) <= 2000)"
        ])
    }

    func revert(on db: any Database) async throws {
        try await run(db, [
            "ALTER TABLE invoice_settings DROP COLUMN header_text",
            "ALTER TABLE invoice_documents DROP COLUMN delivery_period",
            // Finished documents are guarded against changes; going back is the one case where their headings become text lines
            "ALTER TABLE invoice_lines DISABLE TRIGGER invoice_lines_guard",
            "UPDATE invoice_lines SET kind = 'text' WHERE kind = 'heading'",
            "ALTER TABLE invoice_lines ENABLE TRIGGER invoice_lines_guard",
            Self.lineChecks("'text'")
        ])
    }
}
