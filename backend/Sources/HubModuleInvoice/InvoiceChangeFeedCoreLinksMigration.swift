import Fluent
import HubCore

// WP-R4c-Rest (b): Das Änderungs-Log führt auch die generischen Verknüpfungen des Kerns (Tabelle `links`, `kind` core_link). Modulmigration, `schema_version` unverändert,
// Expand-only (ein neuer Wert, ein Trigger), Revert vorhanden.
//
// Regeln wie in `invoice_037_change_feed_kinds`: Folgenummer erst beim COMMIT (aufgeschobener Constraint-Trigger), je Mandant über die Zählerzeile serialisiert, je Objekt nur der
// neueste Eintrag, die Revision zählt die ändernden Transaktionen. Der Kern entfernt Verknüpfungen nie hart, sondern setzt `removed_at` (umkehrbar): entfernt = Löschmarker (`delete`),
// Rückgängig = wieder `upsert` mit höherer Revision. Ein hartes Löschen (falls je eingeführt) ergäbe ebenfalls einen Löschmarker.
struct CreateInvoiceChangeFeedCoreLinks: AsyncMigration {
    let name = "invoice_039_change_feed_core_links"

    func prepare(on db: any Database) async throws {
        try await run(db, [
            "ALTER TABLE invoice_changes DROP CONSTRAINT invoice_changes_kind_check",
            "ALTER TABLE invoice_changes ADD CONSTRAINT invoice_changes_kind_check CHECK (kind IN ('document', 'contact', 'payment', 'link', 'core_link'))",
            """
            CREATE OR REPLACE FUNCTION invoice_record_core_link_change() RETURNS trigger LANGUAGE plpgsql AS $$
            BEGIN
              IF TG_OP = 'DELETE' THEN PERFORM invoice_log_object_change(OLD.tenant_id, 'core_link', OLD.id, 'delete');
              ELSE PERFORM invoice_log_object_change(NEW.tenant_id, 'core_link', NEW.id, CASE WHEN NEW.removed_at IS NULL THEN 'upsert' ELSE 'delete' END); END IF;
              RETURN NULL;
            END $$
            """,
            "CREATE CONSTRAINT TRIGGER invoice_feed_core_links AFTER INSERT OR UPDATE OR DELETE ON links DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION invoice_record_core_link_change()",
            // Bestand: je Mandant im Anschluss an die vorhandenen Folgenummern, nach Anlegezeit; entfernte Verknüpfungen als Löschmarker.
            """
            INSERT INTO invoice_changes (tenant_id, seq, kind, object_id, rev, op)
              SELECT n.tenant_id, coalesce(c.last_seq, 0) + n.rn, 'core_link', n.id, 1, n.op
              FROM (SELECT l.tenant_id, l.id, CASE WHEN l.removed_at IS NULL THEN 'upsert' ELSE 'delete' END AS op,
                           row_number() OVER (PARTITION BY l.tenant_id ORDER BY l.created_at, l.id) AS rn
                    FROM links l WHERE l.tenant_id IN (SELECT id FROM tenants)) n
              LEFT JOIN invoice_change_counters c ON c.tenant_id = n.tenant_id
            """,
            """
            INSERT INTO invoice_change_counters AS c (tenant_id, last_seq)
              SELECT tenant_id, max(seq) FROM invoice_changes GROUP BY tenant_id
              ON CONFLICT (tenant_id) DO UPDATE SET last_seq = greatest(c.last_seq, EXCLUDED.last_seq)
            """
        ])
    }

    func revert(on db: any Database) async throws {
        try await run(db, [
            "DROP TRIGGER IF EXISTS invoice_feed_core_links ON links",
            "DROP FUNCTION IF EXISTS invoice_record_core_link_change()",
            "DELETE FROM invoice_changes WHERE kind = 'core_link'",
            "ALTER TABLE invoice_changes DROP CONSTRAINT invoice_changes_kind_check",
            "ALTER TABLE invoice_changes ADD CONSTRAINT invoice_changes_kind_check CHECK (kind IN ('document', 'contact', 'payment', 'link'))"
        ])
    }
}
