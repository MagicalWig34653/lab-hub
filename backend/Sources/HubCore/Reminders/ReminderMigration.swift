import Fluent

/// Card 46E0D83B: reminders and deadlines on a record of any module (`record_type`, `record_id`). The core knows no module.
/// `deadline_on` is the fixed deadline and `remind_on` the day to be reminded; no statement ever updates `deadline_on`.
/// A row with a `suggestion_key` is also the decision on that suggestion: taken over (`open`, `done`) or `dismissed`.
/// `proposed` rows are proposals of an assistant that wait for a person. Expand-only (one new table).
struct CreateReminders: AsyncMigration {
    let name = "036_reminders"

    func prepare(on db: any Database) async throws {
        try await run(db, [
            """
            CREATE TABLE reminders (id uuid PRIMARY KEY DEFAULT gen_random_uuid(), tenant_id uuid NOT NULL,
              record_type text NOT NULL CHECK (record_type ~ '^[a-z][a-z0-9_.]{0,63}$'), record_id uuid NOT NULL,
              status text NOT NULL CHECK (status IN ('proposed', 'open', 'done', 'dismissed')),
              kind text NOT NULL CHECK (kind IN ('reminder', 'payment', 'cancellation', 'objection', 'deadline')),
              title text NOT NULL CHECK (char_length(title) BETWEEN 1 AND 300),
              deadline_on date, remind_on date NOT NULL,
              suggestion_key text CHECK (char_length(suggestion_key) <= 100), evidence jsonb,
              created_by uuid, done_at timestamptz, done_by uuid,
              rev integer NOT NULL DEFAULT 1, created_at timestamptz NOT NULL DEFAULT now(), updated_at timestamptz NOT NULL DEFAULT now(),
              CHECK ((kind = 'reminder') = (deadline_on IS NULL)),
              UNIQUE (tenant_id, record_type, record_id, suggestion_key))
            """,
            "CREATE INDEX reminders_due ON reminders (tenant_id, status, (COALESCE(deadline_on, remind_on)), id)",
            "CREATE INDEX reminders_record ON reminders (tenant_id, record_type, record_id)"])
    }

    func revert(on db: any Database) async throws { try await run(db, ["DROP TABLE reminders"]) }
}
