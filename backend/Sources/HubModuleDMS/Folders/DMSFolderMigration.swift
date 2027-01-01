import Fluent
import HubCore

/// Card 02AB965A: folders. Expand-only; no view and no document changes: every document starts without a folder (inbox), every saved view keeps name and filter.
/// - `dms_folders`: the tree of a company. `dms_documents.folder_id`: the one folder of a document. Both references carry the tenant, so the database refuses a folder of another company.
/// - `dms_saved_views.group_by`: a saved view is an automatic folder, `group_by` its subfolders. Still one person's own.
/// - `dms_folder_mappings`: which tag, type, storage path or correspondent belongs into which folder; `position` is the order that decides.
/// - `dms_folder_runs`, `dms_folder_run_items`: what a run filed and which tags it removed, so that it can be taken back.
struct CreateDMSFolders: AsyncMigration {
    let name = "dms_055_folders"

    private static let suggestionKinds = ["correspondent", "type", "tag", "date", "title", "path", "amount", "note"]
    private static let feedKinds = ["document", "type", "tag_group", "tag", "storage_path", "custom_field"]
    private static func kindCheck(_ table: String, _ kinds: [String]) -> [String] {
        ["ALTER TABLE \(table) DROP CONSTRAINT IF EXISTS \(table)_kind_check",
         "ALTER TABLE \(table) ADD CONSTRAINT \(table)_kind_check CHECK (kind IN (\(kinds.map { "'\($0)'" }.joined(separator: ", "))))"]
    }

    func prepare(on db: any Database) async throws {
        try await run(db, [
            """
            CREATE TABLE dms_folders (id uuid PRIMARY KEY DEFAULT gen_random_uuid(), tenant_id uuid NOT NULL, parent_id uuid,
              name text NOT NULL CHECK (char_length(name) BETWEEN 1 AND 100), created_by uuid,
              created_at timestamptz NOT NULL DEFAULT now(), updated_at timestamptz NOT NULL DEFAULT now(), UNIQUE (tenant_id, id),
              FOREIGN KEY (tenant_id, parent_id) REFERENCES dms_folders (tenant_id, id))
            """,
            "CREATE UNIQUE INDEX dms_folders_name ON dms_folders (tenant_id, COALESCE(parent_id, '00000000-0000-0000-0000-000000000000'::uuid), lower(name))",
            "CREATE INDEX dms_folders_parent ON dms_folders (tenant_id, parent_id)",
            // No circles, whoever writes: changes of a company's tree are serialised, then the way up must not meet the folder itself.
            """
            CREATE OR REPLACE FUNCTION dms_folders_guard() RETURNS trigger LANGUAGE plpgsql AS $$
            DECLARE up uuid := NEW.parent_id;
            BEGIN
              IF up IS NULL THEN RETURN NEW; END IF;
              PERFORM pg_advisory_xact_lock(hashtextextended('dms.folders:' || NEW.tenant_id::text, 0));
              WHILE up IS NOT NULL LOOP
                IF up = NEW.id THEN RAISE EXCEPTION 'dms_folder_cycle' USING ERRCODE = 'integrity_constraint_violation'; END IF;
                SELECT parent_id INTO up FROM dms_folders WHERE tenant_id = NEW.tenant_id AND id = up;
              END LOOP;
              RETURN NEW;
            END $$
            """,
            "CREATE TRIGGER dms_folders_guard BEFORE INSERT OR UPDATE OF parent_id ON dms_folders FOR EACH ROW EXECUTE FUNCTION dms_folders_guard()",
            "ALTER TABLE dms_documents ADD COLUMN folder_id uuid, ADD CONSTRAINT dms_documents_folder_fk FOREIGN KEY (tenant_id, folder_id) REFERENCES dms_folders (tenant_id, id)",
            "CREATE INDEX dms_documents_folder ON dms_documents (tenant_id, folder_id)",
            "ALTER TABLE dms_saved_views ADD COLUMN group_by text CHECK (group_by IN ('year', 'month', 'correspondent', 'type', 'kind'))",
            """
            CREATE TABLE dms_folder_mappings (tenant_id uuid NOT NULL, position integer NOT NULL,
              tag_id uuid, document_type_id uuid, storage_path_id uuid, correspondent_id uuid, folder_id uuid NOT NULL,
              PRIMARY KEY (tenant_id, position), CHECK (num_nonnulls(tag_id, document_type_id, storage_path_id, correspondent_id) = 1),
              UNIQUE (tenant_id, tag_id), UNIQUE (tenant_id, document_type_id), UNIQUE (tenant_id, storage_path_id), UNIQUE (tenant_id, correspondent_id),
              FOREIGN KEY (tenant_id, tag_id) REFERENCES dms_tags (tenant_id, id) ON DELETE CASCADE,
              FOREIGN KEY (tenant_id, document_type_id) REFERENCES dms_document_types (tenant_id, id) ON DELETE CASCADE,
              FOREIGN KEY (tenant_id, storage_path_id) REFERENCES dms_storage_paths (tenant_id, id) ON DELETE CASCADE,
              FOREIGN KEY (correspondent_id) REFERENCES contacts (id) ON DELETE CASCADE,
              FOREIGN KEY (tenant_id, folder_id) REFERENCES dms_folders (tenant_id, id) ON DELETE CASCADE)
            """,
            """
            CREATE TABLE dms_folder_runs (id uuid PRIMARY KEY DEFAULT gen_random_uuid(), tenant_id uuid NOT NULL, documents integer NOT NULL DEFAULT 0,
              kept_documents integer, created_by uuid NOT NULL, created_at timestamptz NOT NULL DEFAULT now(), tags_removed_at timestamptz,
              undone_at timestamptz, undone_by uuid, UNIQUE (tenant_id, id))
            """,
            // `folder_id` and `tag_id` are history: the folder or the tag may be gone by now.
            """
            CREATE TABLE dms_folder_run_items (tenant_id uuid NOT NULL, run_id uuid NOT NULL, document_id uuid NOT NULL, folder_id uuid NOT NULL, tag_id uuid,
              tag_removed boolean NOT NULL DEFAULT false, tag_source text, tag_assigned_by uuid, tag_assigned_at timestamptz, PRIMARY KEY (run_id, document_id),
              FOREIGN KEY (tenant_id, run_id) REFERENCES dms_folder_runs (tenant_id, id) ON DELETE CASCADE,
              FOREIGN KEY (tenant_id, document_id) REFERENCES dms_documents (tenant_id, id))
            """,
            "CREATE INDEX dms_folder_run_items_document ON dms_folder_run_items (tenant_id, document_id)"]
            + Self.kindCheck("dms_suggestions", Self.suggestionKinds + ["folder"]) + Self.kindCheck("dms_changes", Self.feedKinds + ["folder"])
            + ["CREATE CONSTRAINT TRIGGER dms_feed AFTER INSERT OR UPDATE OR DELETE ON dms_folders DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION dms_record_master_change('folder')"])
    }

    /// The tree and every filing are lost, documents and views stay.
    func revert(on db: any Database) async throws {
        try await run(db, [
            "DROP TABLE dms_folder_run_items", "DROP TABLE dms_folder_runs", "DROP TABLE dms_folder_mappings",
            "ALTER TABLE dms_saved_views DROP COLUMN group_by",
            "ALTER TABLE dms_documents DROP COLUMN folder_id",
            "DROP TABLE dms_folders", "DROP FUNCTION dms_folders_guard()",
            "DELETE FROM dms_suggestions WHERE kind = 'folder'", "DELETE FROM dms_changes WHERE kind = 'folder'",
            "UPDATE dms_rules SET actions = actions - 'folder_id' WHERE actions ? 'folder_id'"]
            + Self.kindCheck("dms_suggestions", Self.suggestionKinds) + Self.kindCheck("dms_changes", Self.feedKinds))
    }
}
