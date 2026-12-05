import Fluent
import HubCore

// WP-AB2: Die Schreiber des Rechnungs-Feeds nehmen beim COMMIT zuerst die gemeinsame Advisory-Sperre `hub.commit:<Mandant>` (Begründung in `dms_046_change_feed`):
// Kontakte und Verknüpfungen schreiben in beide Feeds, ohne gemeinsame Sperre könnten sich zwei Transaktionen an den Zählerzeilen verklemmen.
// Nur Funktionskörper, keine Tabellenänderung; Revert stellt die Fassungen aus `invoice_036`/`037` her.
struct CreateInvoiceChangeFeedLock: AsyncMigration {
    let name = "invoice_047_change_feed_lock"

    func prepare(on db: any Database) async throws { try await run(db, Self.functions(locked: true)) }
    func revert(on db: any Database) async throws { try await run(db, Self.functions(locked: false)) }

    private static func functions(locked: Bool) -> [String] {
        let lock = locked ? "PERFORM pg_advisory_xact_lock(hashtextextended('hub.commit:' || t::text, 0));" : ""
        return [
            """
            CREATE OR REPLACE FUNCTION invoice_record_change() RETURNS trigger LANGUAGE plpgsql AS $$
            DECLARE t uuid; o uuid; r integer; k text; n bigint;
            BEGIN
              IF TG_OP = 'DELETE' THEN t := OLD.tenant_id; o := OLD.id; r := OLD.rev; k := 'delete';
              ELSE t := NEW.tenant_id; o := NEW.id; r := NEW.rev; k := 'upsert'; END IF;
              \(lock)
              INSERT INTO invoice_change_counters AS c (tenant_id, last_seq) VALUES (t, 1)
                ON CONFLICT (tenant_id) DO UPDATE SET last_seq = c.last_seq + 1 RETURNING c.last_seq INTO n;
              INSERT INTO invoice_changes (tenant_id, seq, kind, object_id, rev, op) VALUES (t, n, 'document', o, r, k)
                ON CONFLICT (tenant_id, kind, object_id) DO UPDATE SET seq = EXCLUDED.seq, rev = EXCLUDED.rev, op = EXCLUDED.op, changed_at = now();
              RETURN NULL;
            END $$
            """,
            """
            CREATE OR REPLACE FUNCTION invoice_log_object_change(t uuid, k text, o uuid, p text) RETURNS void LANGUAGE plpgsql AS $$
            DECLARE n bigint;
            BEGIN
              IF NOT EXISTS (SELECT 1 FROM tenants WHERE id = t) THEN RETURN; END IF;
              \(lock)
              UPDATE invoice_changes SET op = p, changed_at = now() WHERE tenant_id = t AND kind = k AND object_id = o AND tx = txid_current();
              IF FOUND THEN RETURN; END IF;
              INSERT INTO invoice_change_counters AS c (tenant_id, last_seq) VALUES (t, 1)
                ON CONFLICT (tenant_id) DO UPDATE SET last_seq = c.last_seq + 1 RETURNING c.last_seq INTO n;
              INSERT INTO invoice_changes AS x (tenant_id, seq, kind, object_id, rev, op, tx) VALUES (t, n, k, o, 1, p, txid_current())
                ON CONFLICT (tenant_id, kind, object_id) DO UPDATE SET seq = EXCLUDED.seq, rev = x.rev + 1, op = EXCLUDED.op, changed_at = now(), tx = EXCLUDED.tx;
            END $$
            """
        ]
    }
}
