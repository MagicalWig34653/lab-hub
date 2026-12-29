import Fluent
import HubCore

// Card 87A186A3: the first number of a series belongs to the series and holds for every new period (year, month), not only for the period the
// series was created in. Series created with a first number before this change get it back from the audit entry of that time. Expand only.
struct CreateInvoiceSeriesStart: AsyncMigration {
    let name = "invoice_054_series_start"

    func prepare(on db: any Database) async throws {
        try await run(db, [
            "ALTER TABLE invoice_series ADD COLUMN start_number bigint NOT NULL DEFAULT 1 CHECK (start_number BETWEEN 1 AND 999999999999)",
            """
            UPDATE invoice_series s SET start_number = (a.meta->>'new')::bigint + 1
            FROM audit_log a WHERE a.action = 'counter.raised' AND a.meta->>'reason' = 'series_start' AND a.tenant_id = s.tenant_id
              AND (a.subject_id = 'invoice:' || s.id::text OR a.subject_id LIKE 'invoice:' || s.id::text || '-%')
            """
        ])
    }

    func revert(on db: any Database) async throws {
        try await run(db, ["ALTER TABLE invoice_series DROP COLUMN start_number"])
    }
}
