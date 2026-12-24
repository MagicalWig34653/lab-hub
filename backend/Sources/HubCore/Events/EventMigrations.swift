import Fluent

// WP-K7: outbox, webhook endpoints and their deliveries. Expand-only (new tables); `schema_version` stays unchanged (like 020-028).
struct CreateEventsAndWebhooks: AsyncMigration {
    let name = "029_events_webhooks"
    func prepare(on db: any Database) async throws {
        try await run(db, [
            """
            CREATE TABLE events (id uuid PRIMARY KEY DEFAULT gen_random_uuid(), tenant_id uuid NOT NULL REFERENCES tenants (id),
              type text NOT NULL, version integer NOT NULL, payload jsonb NOT NULL, occurred_at timestamptz NOT NULL DEFAULT now(),
              source_module text NOT NULL, dedup_key text, UNIQUE (tenant_id, type, dedup_key))
            """,
            """
            CREATE TABLE webhook_endpoints (id uuid PRIMARY KEY, tenant_id uuid NOT NULL REFERENCES tenants (id),
              url text NOT NULL, secret_enc text NOT NULL, event_types text[] NOT NULL CHECK (cardinality(event_types) >= 1),
              created_by uuid NOT NULL REFERENCES users (id), created_at timestamptz NOT NULL DEFAULT now())
            """,
            "CREATE INDEX webhook_endpoints_tenant ON webhook_endpoints (tenant_id, created_at)",
            """
            CREATE TABLE event_deliveries (id uuid PRIMARY KEY DEFAULT gen_random_uuid(), tenant_id uuid NOT NULL,
              event_id uuid NOT NULL REFERENCES events (id) ON DELETE CASCADE,
              endpoint_id uuid NOT NULL REFERENCES webhook_endpoints (id) ON DELETE CASCADE,
              state text NOT NULL DEFAULT 'pending' CHECK (state IN ('pending', 'delivered', 'failed')),
              job_id uuid NOT NULL, attempts integer NOT NULL DEFAULT 0, last_status integer, last_error text,
              next_attempt_at timestamptz DEFAULT now(), delivered_at timestamptz, created_at timestamptz NOT NULL DEFAULT now(),
              UNIQUE (event_id, endpoint_id))
            """,
            "CREATE INDEX event_deliveries_endpoint ON event_deliveries (endpoint_id, created_at)",
            "CREATE INDEX event_deliveries_pending ON event_deliveries (job_id) WHERE state = 'pending'"])
    }
    func revert(on db: any Database) async throws {
        try await run(db, ["DROP TABLE event_deliveries", "DROP TABLE webhook_endpoints", "DROP TABLE events"])
    }
}
