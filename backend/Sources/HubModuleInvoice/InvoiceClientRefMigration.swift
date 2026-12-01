import Fluent
import HubCore

// WP-R4c (Teil 2), AK-R4c-3: `client_ref` am Beleg. Die App vergibt sie für offline vorgemerkte Entwürfe; der Hub legt je Mandant und `client_ref` höchstens einen Beleg an.
// Eine Wiederholung der Anlage liefert den vorhandenen Beleg (auch nach dem Finalisieren). Modulmigration, `schema_version` unverändert, Expand-only.
struct CreateInvoiceClientRef: AsyncMigration {
    let name = "invoice_038_client_ref"

    func prepare(on db: any Database) async throws {
        try await run(db, [
            "ALTER TABLE invoice_documents ADD COLUMN client_ref text CHECK (client_ref IS NULL OR char_length(client_ref) BETWEEN 1 AND 100)",
            "CREATE UNIQUE INDEX invoice_documents_client_ref ON invoice_documents (tenant_id, client_ref) WHERE client_ref IS NOT NULL"
        ])
    }

    func revert(on db: any Database) async throws {
        try await run(db, [
            "DROP INDEX invoice_documents_client_ref",
            "ALTER TABLE invoice_documents DROP COLUMN client_ref"
        ])
    }
}
