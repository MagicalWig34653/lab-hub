import Fluent
import HubCore

/// Card 4251CA76 (WP-H3): the import report names contacts it took for possible duplicates; an erased contact loses that text.
/// The search text of its documents follows the new name through `dms_contacts_meta`.
struct CreateDMSContactErasure: AsyncMigration {
    let name = "dms_053_contact_erasure"

    func prepare(on db: any Database) async throws {
        try await run(db, [
            """
            CREATE OR REPLACE FUNCTION dms_forget_contact() RETURNS trigger LANGUAGE plpgsql AS $$
            BEGIN
              UPDATE dms_import_findings f SET detail = NULL
                WHERE f.tenant_id = NEW.tenant_id AND f.code = 'contact_possible_duplicate' AND f.detail IS NOT NULL
                  AND (f.detail ILIKE '%' || NEW.id || '%' OR f.ref IN (SELECT 'correspondent:' || i.ext_id FROM dms_import_items i
                       WHERE i.tenant_id = f.tenant_id AND i.run_id = f.run_id AND i.kind = 'correspondent' AND i.target_id = NEW.id));
              RETURN NULL;
            END $$
            """,
            """
            CREATE OR REPLACE TRIGGER dms_forget_contact AFTER UPDATE OF deleted_at ON contacts FOR EACH ROW WHEN (NEW.deleted_at IS NOT NULL)
              EXECUTE FUNCTION dms_forget_contact()
            """,
            "UPDATE contacts SET deleted_at = deleted_at WHERE deleted_at IS NOT NULL"])
    }

    func revert(on db: any Database) async throws {
        try await run(db, ["DROP TRIGGER IF EXISTS dms_forget_contact ON contacts", "DROP FUNCTION dms_forget_contact()"])
    }
}
