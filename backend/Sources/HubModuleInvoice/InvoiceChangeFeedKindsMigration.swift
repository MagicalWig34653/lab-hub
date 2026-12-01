import Fluent
import HubCore

// WP-R4c (Teil 2): Das Änderungs-Log führt außer Belegen auch Kontakte, Zahlungen und Beleg-Verknüpfungen (`kind` contact, payment, link). Modulmigration:
// `schema_version` bleibt unverändert. Expand-only (neue Werte, zwei neue Spalten), Revert vorhanden.
//
// Regeln (gleich zu Teil 1): Folgenummer erst beim COMMIT (aufgeschobene Constraint-Trigger), je Mandant über die Zählerzeile serialisiert; je Objekt nur der neueste Eintrag.
// Kontakte, Zahlungen und Verknüpfungen haben keine eigene Revisionsspalte. Ihre Revision zählt die Transaktionen, die das Objekt geändert haben (Start bei 1). Mehrere Zeilenänderungen
// derselben Transaktion (Kontakt samt Unterlisten, Zahlung samt Zuordnungen) ergeben genau einen Eintrag und eine Revision: `tx` merkt die Transaktion des letzten Eintrags.
// Kontakte werden nie hart gelöscht; „gelöscht“ (deleted_at) ergibt den Löschmarker. Zahlungen und Zuordnungen werden nie gelöscht; Storno und Zuordnung ändern die Zahlung (Upsert).
// `purged_seq` je Mandant ist die höchste Folgenummer eines entfernten Löschmarkers: Cursor davor sind abgelaufen (410).
struct CreateInvoiceChangeFeedKinds: AsyncMigration {
    let name = "invoice_037_change_feed_kinds"

    func prepare(on db: any Database) async throws {
        try await run(db, [
            "ALTER TABLE invoice_changes DROP CONSTRAINT invoice_changes_kind_check",
            "ALTER TABLE invoice_changes ADD CONSTRAINT invoice_changes_kind_check CHECK (kind IN ('document', 'contact', 'payment', 'link'))",
            "ALTER TABLE invoice_changes ADD COLUMN tx bigint",
            "ALTER TABLE invoice_change_counters ADD COLUMN purged_seq bigint NOT NULL DEFAULT 0",
            // Gemeinsamer Schreiber: legt je Objekt und Transaktion genau einen Eintrag an.
            """
            CREATE OR REPLACE FUNCTION invoice_log_object_change(t uuid, k text, o uuid, p text) RETURNS void LANGUAGE plpgsql AS $$
            DECLARE n bigint;
            BEGIN
              IF NOT EXISTS (SELECT 1 FROM tenants WHERE id = t) THEN RETURN; END IF;
              UPDATE invoice_changes SET op = p, changed_at = now() WHERE tenant_id = t AND kind = k AND object_id = o AND tx = txid_current();
              IF FOUND THEN RETURN; END IF;
              INSERT INTO invoice_change_counters AS c (tenant_id, last_seq) VALUES (t, 1)
                ON CONFLICT (tenant_id) DO UPDATE SET last_seq = c.last_seq + 1 RETURNING c.last_seq INTO n;
              INSERT INTO invoice_changes AS x (tenant_id, seq, kind, object_id, rev, op, tx) VALUES (t, n, k, o, 1, p, txid_current())
                ON CONFLICT (tenant_id, kind, object_id) DO UPDATE SET seq = EXCLUDED.seq, rev = x.rev + 1, op = EXCLUDED.op, changed_at = now(), tx = EXCLUDED.tx;
            END $$
            """,
            """
            CREATE OR REPLACE FUNCTION invoice_record_contact_change() RETURNS trigger LANGUAGE plpgsql AS $$
            DECLARE t uuid; c uuid; gone boolean;
            BEGIN
              IF TG_TABLE_NAME = 'contacts' THEN
                IF TG_OP = 'DELETE' THEN t := OLD.tenant_id; c := OLD.id; ELSE t := NEW.tenant_id; c := NEW.id; END IF;
              ELSE
                IF TG_OP = 'DELETE' THEN t := OLD.tenant_id; c := OLD.contact_id; ELSE t := NEW.tenant_id; c := NEW.contact_id; END IF;
              END IF;
              -- Stand zum Commit: gelöscht oder nicht mehr vorhanden = Löschmarker.
              SELECT deleted_at IS NOT NULL INTO gone FROM contacts WHERE id = c;
              PERFORM invoice_log_object_change(t, 'contact', c, CASE WHEN coalesce(gone, true) THEN 'delete' ELSE 'upsert' END);
              RETURN NULL;
            END $$
            """,
            """
            CREATE OR REPLACE FUNCTION invoice_record_payment_change() RETURNS trigger LANGUAGE plpgsql AS $$
            BEGIN
              IF TG_TABLE_NAME = 'invoice_payments' THEN PERFORM invoice_log_object_change(NEW.tenant_id, 'payment', NEW.id, 'upsert');
              ELSE PERFORM invoice_log_object_change(NEW.tenant_id, 'payment', NEW.payment_id, 'upsert'); END IF;
              RETURN NULL;
            END $$
            """,
            """
            CREATE OR REPLACE FUNCTION invoice_record_link_change() RETURNS trigger LANGUAGE plpgsql AS $$
            BEGIN
              IF TG_OP = 'DELETE' THEN PERFORM invoice_log_object_change(OLD.tenant_id, 'link', OLD.id, 'delete');
              ELSE PERFORM invoice_log_object_change(NEW.tenant_id, 'link', NEW.id, 'upsert'); END IF;
              RETURN NULL;
            END $$
            """,
            "CREATE CONSTRAINT TRIGGER invoice_feed_contacts AFTER INSERT OR UPDATE ON contacts DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION invoice_record_contact_change()",
            "CREATE CONSTRAINT TRIGGER invoice_feed_contact_addresses AFTER INSERT OR UPDATE OR DELETE ON contact_addresses DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION invoice_record_contact_change()",
            "CREATE CONSTRAINT TRIGGER invoice_feed_contact_emails AFTER INSERT OR UPDATE OR DELETE ON contact_emails DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION invoice_record_contact_change()",
            "CREATE CONSTRAINT TRIGGER invoice_feed_contact_banks AFTER INSERT OR UPDATE OR DELETE ON contact_bank_accounts DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION invoice_record_contact_change()",
            "CREATE CONSTRAINT TRIGGER invoice_feed_contact_aliases AFTER INSERT OR UPDATE OR DELETE ON contact_aliases DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION invoice_record_contact_change()",
            "CREATE CONSTRAINT TRIGGER invoice_feed_payments AFTER INSERT OR UPDATE ON invoice_payments DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION invoice_record_payment_change()",
            "CREATE CONSTRAINT TRIGGER invoice_feed_allocations AFTER INSERT OR UPDATE ON invoice_payment_allocations DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION invoice_record_payment_change()",
            "CREATE CONSTRAINT TRIGGER invoice_feed_links AFTER INSERT OR DELETE ON invoice_document_links DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION invoice_record_link_change()",
            // Bestand: je Mandant im Anschluss an die vorhandenen Folgenummern, nach Anlegezeit.
            """
            INSERT INTO invoice_changes (tenant_id, seq, kind, object_id, rev, op)
              SELECT n.tenant_id, coalesce(c.last_seq, 0) + n.rn, n.k, n.id, 1, n.op
              FROM (SELECT s.*, row_number() OVER (PARTITION BY s.tenant_id ORDER BY s.created_at, s.id) AS rn FROM (
                      SELECT tenant_id, 'contact' AS k, id, CASE WHEN deleted_at IS NULL THEN 'upsert' ELSE 'delete' END AS op, created_at FROM contacts
                      UNION ALL SELECT tenant_id, 'payment', id, 'upsert', created_at FROM invoice_payments
                      UNION ALL SELECT tenant_id, 'link', id, 'upsert', created_at FROM invoice_document_links) s
                    WHERE s.tenant_id IN (SELECT id FROM tenants)) n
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
            "DROP TRIGGER IF EXISTS invoice_feed_contacts ON contacts",
            "DROP TRIGGER IF EXISTS invoice_feed_contact_addresses ON contact_addresses",
            "DROP TRIGGER IF EXISTS invoice_feed_contact_emails ON contact_emails",
            "DROP TRIGGER IF EXISTS invoice_feed_contact_banks ON contact_bank_accounts",
            "DROP TRIGGER IF EXISTS invoice_feed_contact_aliases ON contact_aliases",
            "DROP TRIGGER IF EXISTS invoice_feed_payments ON invoice_payments",
            "DROP TRIGGER IF EXISTS invoice_feed_allocations ON invoice_payment_allocations",
            "DROP TRIGGER IF EXISTS invoice_feed_links ON invoice_document_links",
            "DROP FUNCTION IF EXISTS invoice_record_link_change()",
            "DROP FUNCTION IF EXISTS invoice_record_payment_change()",
            "DROP FUNCTION IF EXISTS invoice_record_contact_change()",
            "DROP FUNCTION IF EXISTS invoice_log_object_change(uuid, text, uuid, text)",
            "DELETE FROM invoice_changes WHERE kind <> 'document'",
            "ALTER TABLE invoice_changes DROP CONSTRAINT invoice_changes_kind_check",
            "ALTER TABLE invoice_changes ADD CONSTRAINT invoice_changes_kind_check CHECK (kind IN ('document'))",
            "ALTER TABLE invoice_changes DROP COLUMN tx",
            "ALTER TABLE invoice_change_counters DROP COLUMN purged_seq"
        ])
    }
}
