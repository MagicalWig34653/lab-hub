import Fluent
import HubCore

// WP-AB2: Änderungs-Log des DMS. Modulmigration (`schema_version` unverändert), Expand-only, Revert vorhanden.
// Regeln wie beim Rechnungs-Feed (`invoice_036`/`037`): je Objekt nur der neueste Eintrag; die Folgenummer entsteht erst beim COMMIT (aufgeschobene Constraint-Trigger)
// und ist je Mandant über die Zählerzeile serialisiert, die Nummernreihenfolge ist also die Reihenfolge der Sichtbarkeit; die Revision zählt die ändernden Transaktionen.
// Suchtrigger (`meta_text`) ändern das Dokument auch bei umbenanntem Tag, Typ oder Korrespondenten; es erscheint dann erneut.
//
// Sperrreihenfolge: Beim COMMIT sperren mehrere aufgeschobene Trigger je Mandant eigene Zeilen (DMS-Zähler, DMS-Audit-Kette, Rechnungs-Zähler), in der Reihenfolge der
// Schreibbefehle. Damit zwei Transaktionen sich dabei nicht verklemmen, nimmt jeder davon zuerst dieselbe Advisory-Sperre `hub.commit:<Mandant>`.
struct CreateDMSChangeFeed: AsyncMigration {
    let name = "dms_046_change_feed"

    private static let masters = [("type", "dms_document_types"), ("tag_group", "dms_tag_groups"), ("tag", "dms_tags"),
                                  ("storage_path", "dms_storage_paths"), ("custom_field", "dms_custom_fields")]
    private static let children = ["dms_document_tags", "dms_document_fields", "dms_document_files", "dms_extractions", "dms_suggestions"]

    func prepare(on db: any Database) async throws {
        var statements = [
            "CREATE TABLE dms_change_counters (tenant_id uuid PRIMARY KEY REFERENCES tenants (id), last_seq bigint NOT NULL, purged_seq bigint NOT NULL DEFAULT 0)",
            """
            CREATE TABLE dms_changes (
              tenant_id uuid NOT NULL REFERENCES tenants (id), seq bigint NOT NULL,
              kind text NOT NULL CHECK (kind IN ('document', 'type', 'tag_group', 'tag', 'storage_path', 'custom_field')), object_id uuid NOT NULL,
              rev integer NOT NULL, op text NOT NULL CHECK (op IN ('upsert', 'delete')),
              changed_at timestamptz NOT NULL DEFAULT now(), tx bigint,
              PRIMARY KEY (tenant_id, seq), UNIQUE (tenant_id, kind, object_id))
            """,
            """
            CREATE OR REPLACE FUNCTION dms_log_change(t uuid, k text, o uuid, p text) RETURNS void LANGUAGE plpgsql AS $$
            DECLARE n bigint;
            BEGIN
              IF NOT EXISTS (SELECT 1 FROM tenants WHERE id = t) THEN RETURN; END IF;
              PERFORM pg_advisory_xact_lock(hashtextextended('hub.commit:' || t::text, 0));
              UPDATE dms_changes SET op = p, changed_at = now() WHERE tenant_id = t AND kind = k AND object_id = o AND tx = txid_current();
              IF FOUND THEN RETURN; END IF;
              INSERT INTO dms_change_counters AS c (tenant_id, last_seq) VALUES (t, 1)
                ON CONFLICT (tenant_id) DO UPDATE SET last_seq = c.last_seq + 1 RETURNING c.last_seq INTO n;
              INSERT INTO dms_changes AS x (tenant_id, seq, kind, object_id, rev, op, tx) VALUES (t, n, k, o, 1, p, txid_current())
                ON CONFLICT (tenant_id, kind, object_id) DO UPDATE SET seq = EXCLUDED.seq, rev = x.rev + 1, op = EXCLUDED.op, changed_at = now(), tx = EXCLUDED.tx;
            END $$
            """,
            // Stand zum COMMIT: gibt es das Dokument noch, ist es ein Upsert, sonst ein Löschmarker (Kinderzeilen verschwinden auch beim endgültigen Löschen).
            """
            CREATE OR REPLACE FUNCTION dms_record_document_change() RETURNS trigger LANGUAGE plpgsql AS $$
            DECLARE r jsonb; o uuid; t uuid;
            BEGIN
              IF TG_OP = 'DELETE' THEN r := to_jsonb(OLD); ELSE r := to_jsonb(NEW); END IF;
              t := (r->>'tenant_id')::uuid;
              o := (r->>(CASE WHEN TG_TABLE_NAME = 'dms_documents' THEN 'id' ELSE 'document_id' END))::uuid;
              PERFORM dms_log_change(t, 'document', o, CASE WHEN EXISTS (SELECT 1 FROM dms_documents WHERE tenant_id = t AND id = o) THEN 'upsert' ELSE 'delete' END);
              RETURN NULL;
            END $$
            """,
            """
            CREATE OR REPLACE FUNCTION dms_record_master_change() RETURNS trigger LANGUAGE plpgsql AS $$
            BEGIN
              IF TG_OP = 'DELETE' THEN PERFORM dms_log_change(OLD.tenant_id, TG_ARGV[0], OLD.id, 'delete');
              ELSE PERFORM dms_log_change(NEW.tenant_id, TG_ARGV[0], NEW.id, 'upsert'); END IF;
              RETURN NULL;
            END $$
            """,
            Self.auditChain(lock: "PERFORM pg_advisory_xact_lock(hashtextextended('hub.commit:' || NEW.tenant_id::text, 0));")
        ]
        // `dms_documents.body_tsv` u. ä. ändern sich über Trigger; auch dann erscheint das Dokument erneut.
        for table in ["dms_documents"] + Self.children {
            statements.append("CREATE CONSTRAINT TRIGGER dms_feed AFTER INSERT OR UPDATE OR DELETE ON \(table) DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION dms_record_document_change()")
        }
        for (kind, table) in Self.masters {
            statements.append("CREATE CONSTRAINT TRIGGER dms_feed AFTER INSERT OR UPDATE OR DELETE ON \(table) DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION dms_record_master_change('\(kind)')")
        }
        // Bestand: Stammdaten zuerst, dann Dokumente, je Mandant nach Anlegezeit.
        let sources = (Self.masters + [("document", "dms_documents")]).enumerated()
            .map { "SELECT \($0.offset) AS ord, tenant_id, '\($0.element.0)' AS k, id, created_at FROM \($0.element.1)" }.joined(separator: " UNION ALL ")
        statements.append("""
            INSERT INTO dms_changes (tenant_id, seq, kind, object_id, rev, op)
              SELECT tenant_id, row_number() OVER (PARTITION BY tenant_id ORDER BY ord, created_at, id), k, id, 1, 'upsert' FROM (\(sources)) s
              WHERE tenant_id IN (SELECT id FROM tenants)
            """)
        statements.append("INSERT INTO dms_change_counters (tenant_id, last_seq) SELECT tenant_id, max(seq) FROM dms_changes GROUP BY tenant_id")
        try await run(db, statements)
    }

    func revert(on db: any Database) async throws {
        let tables = ["dms_documents"] + Self.children + Self.masters.map(\.1)
        try await run(db, tables.map { "DROP TRIGGER IF EXISTS dms_feed ON \($0)" } + [
            Self.auditChain(lock: ""),
            "DROP FUNCTION IF EXISTS dms_record_document_change()", "DROP FUNCTION IF EXISTS dms_record_master_change()",
            "DROP FUNCTION IF EXISTS dms_log_change(uuid, text, uuid, text)", "DROP TABLE dms_changes", "DROP TABLE dms_change_counters"])
    }

    /// `dms_audit_chain_append` aus `dms_021_revision`, hier mit der gemeinsamen Sperre davor.
    private static func auditChain(lock: String) -> String {
        """
        CREATE OR REPLACE FUNCTION dms_audit_chain_append() RETURNS trigger LANGUAGE plpgsql AS $$
        DECLARE h record; nh text;
        BEGIN
          IF NEW.tenant_id IS NULL OR NEW.action NOT LIKE 'dms.%' THEN RETURN NULL; END IF;
          \(lock)
          INSERT INTO dms_audit_heads (tenant_id, seq, hash) VALUES (NEW.tenant_id, 0, repeat('0', 64)) ON CONFLICT DO NOTHING;
          SELECT seq, hash INTO h FROM dms_audit_heads WHERE tenant_id = NEW.tenant_id FOR UPDATE;
          nh := dms_audit_hash(h.hash, NEW.id, NEW.at, NEW.action, NEW.actor_user_id, NEW.tenant_id, NEW.subject_type, NEW.subject_id, NEW.meta, NEW.request_id);
          INSERT INTO dms_audit_chain (tenant_id, seq, audit_id, prev_hash, hash) VALUES (NEW.tenant_id, h.seq + 1, NEW.id, h.hash, nh);
          UPDATE dms_audit_heads SET seq = h.seq + 1, hash = nh WHERE tenant_id = NEW.tenant_id;
          RETURN NULL;
        END $$
        """
    }
}
