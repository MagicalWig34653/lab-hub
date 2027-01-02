import Fluent
import HubCore

/// Card 2197CF55: where a customer or an article came from, so that taking over the same file again creates nothing twice.
/// `record_id` points to `contacts` or `invoice_items`. A row stays when its record is deleted: what was deleted here is not taken over again.
struct CreateInvoiceTakeover: AsyncMigration {
    let name = "invoice_053_takeover"

    func prepare(on db: any Database) async throws {
        try await run(db, ["""
            CREATE TABLE invoice_takeover_origins (tenant_id uuid NOT NULL REFERENCES tenants (id), kind text NOT NULL CHECK (kind IN ('customer', 'item')),
              origin_ref text NOT NULL CHECK (char_length(origin_ref) BETWEEN 1 AND 200), record_id uuid NOT NULL, created_at timestamptz NOT NULL DEFAULT now(),
              PRIMARY KEY (tenant_id, kind, origin_ref))
            """,
            "CREATE INDEX invoice_takeover_origins_record ON invoice_takeover_origins (tenant_id, kind, record_id)"])
    }

    func revert(on db: any Database) async throws { try await run(db, ["DROP TABLE invoice_takeover_origins"]) }
}
