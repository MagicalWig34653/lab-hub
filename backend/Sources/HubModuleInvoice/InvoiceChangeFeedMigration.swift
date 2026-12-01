import Fluent
import HubCore

// WP-R4c (Teil 1): Änderungs-Feed der Belege. Modulmigration: `schema_version` bleibt unverändert (Stand in `_fluent_migrations`). Expand-only.
// Das Log hält je Objekt nur den neuesten Eintrag (Verdichtung): ein Leser mit altem Cursor sieht jedes geänderte Objekt einmal mit der aktuellen Revision.
// Die Folgenummer `seq` wird erst beim COMMIT vergeben (aufgeschobener Constraint-Trigger) und je Mandant über eine Zählerzeile serialisiert. Die Zeile bleibt
// bis zum Ende der Transaktion gesperrt, deshalb ist die Reihenfolge der Folgenummern die Reihenfolge der Sichtbarkeit: kein Leser sieht `seq` n+1 ohne `seq` n.
// Da die Zählerzeile als Letztes gesperrt wird, entsteht kein Sperrzyklus mit Beleg- oder Mandantensperren.
struct CreateInvoiceChangeFeed: AsyncMigration {
    let name = "invoice_036_change_feed"

    func prepare(on db: any Database) async throws {
        try await run(db, [
            "CREATE TABLE invoice_change_counters (tenant_id uuid PRIMARY KEY REFERENCES tenants (id), last_seq bigint NOT NULL)",
            """
            CREATE TABLE invoice_changes (
              tenant_id uuid NOT NULL REFERENCES tenants (id), seq bigint NOT NULL,
              kind text NOT NULL CHECK (kind IN ('document')), object_id uuid NOT NULL,
              rev integer NOT NULL, op text NOT NULL CHECK (op IN ('upsert', 'delete')),
              changed_at timestamptz NOT NULL DEFAULT now(),
              PRIMARY KEY (tenant_id, seq), UNIQUE (tenant_id, kind, object_id))
            """,
            """
            CREATE OR REPLACE FUNCTION invoice_record_change() RETURNS trigger LANGUAGE plpgsql AS $$
            DECLARE t uuid; o uuid; r integer; k text; n bigint;
            BEGIN
              IF TG_OP = 'DELETE' THEN t := OLD.tenant_id; o := OLD.id; r := OLD.rev; k := 'delete';
              ELSE t := NEW.tenant_id; o := NEW.id; r := NEW.rev; k := 'upsert'; END IF;
              INSERT INTO invoice_change_counters AS c (tenant_id, last_seq) VALUES (t, 1)
                ON CONFLICT (tenant_id) DO UPDATE SET last_seq = c.last_seq + 1 RETURNING c.last_seq INTO n;
              INSERT INTO invoice_changes (tenant_id, seq, kind, object_id, rev, op) VALUES (t, n, 'document', o, r, k)
                ON CONFLICT (tenant_id, kind, object_id) DO UPDATE SET seq = EXCLUDED.seq, rev = EXCLUDED.rev, op = EXCLUDED.op, changed_at = now();
              RETURN NULL;
            END $$
            """,
            """
            CREATE CONSTRAINT TRIGGER invoice_documents_change AFTER INSERT OR UPDATE OR DELETE ON invoice_documents
              DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION invoice_record_change()
            """,
            // Bestand zum Zeitpunkt der Migration: ein Leser ohne Cursor bekommt damit den Gesamtstand.
            """
            INSERT INTO invoice_changes (tenant_id, seq, kind, object_id, rev, op)
              SELECT tenant_id, row_number() OVER (PARTITION BY tenant_id ORDER BY created_at, id), 'document', id, rev, 'upsert' FROM invoice_documents
            """,
            "INSERT INTO invoice_change_counters (tenant_id, last_seq) SELECT tenant_id, count(*) FROM invoice_documents GROUP BY tenant_id"
        ])
    }

    func revert(on db: any Database) async throws {
        try await run(db, [
            "DROP TRIGGER invoice_documents_change ON invoice_documents",
            "DROP FUNCTION invoice_record_change()",
            "DROP TABLE invoice_changes",
            "DROP TABLE invoice_change_counters"
        ])
    }
}
