import Fluent

/// Card 4251CA76 (WP-H3): `contacts.deleted_at` erases the contact. The row stays without any personal data, so that references and a repeated takeover still
/// find it. A trigger does it, not the service: an older instance that still runs during an update erases as well, and modules hook in the same way.
/// Contacts merged into the deleted one go with it, the ones deleted earlier are erased here once. Reverting removes the trigger, not the erasure.
struct CreateContactErasure: AsyncMigration {
    let name = "030_contact_erasure"
    /// Shown to people wherever a reference to the erased contact is still resolved.
    static let placeholder = "Gelöschter Kontakt"

    func prepare(on db: any Database) async throws {
        try await run(db, [
            "CREATE INDEX IF NOT EXISTS contacts_merged_into ON contacts (merged_into) WHERE merged_into IS NOT NULL",
            """
            CREATE OR REPLACE FUNCTION contacts_erase_deleted() RETURNS trigger LANGUAGE plpgsql AS $$
            BEGIN
              DELETE FROM contact_addresses WHERE contact_id = NEW.id;
              DELETE FROM contact_emails WHERE contact_id = NEW.id;
              DELETE FROM contact_bank_accounts WHERE contact_id = NEW.id;
              DELETE FROM contact_aliases WHERE contact_id = NEW.id;
              UPDATE contacts SET display_name = '\(Self.placeholder)', first_name = NULL, last_name = NULL, company_name = NULL, vat_id = NULL, note = NULL WHERE id = NEW.id;
              -- Stored answers for repeated requests: the contact itself is not found any more, others lose the hint that names it.
              UPDATE idempotency_keys k SET
                  response_status = CASE WHEN own THEN 404 ELSE response_status END,
                  response_body = CASE WHEN own THEN '{"type":"https://hub.example.org/errors/not_found","title":"Die angeforderte Ressource wurde nicht gefunden.","status":404,"code":"not_found","request_id":""}'
                                       ELSE (response_body::jsonb - 'duplicates')::text END
                FROM (SELECT tenant_id, key, lower(response_body::jsonb->>'id') = NEW.id::text AS own FROM idempotency_keys
                      WHERE tenant_id = NEW.tenant_id AND response_body ~* ('"id": ?"' || NEW.id || '"')) hit
                WHERE k.tenant_id = hit.tenant_id AND k.key = hit.key;
              UPDATE contacts SET deleted_at = NEW.deleted_at, updated_at = now() WHERE merged_into = NEW.id AND deleted_at IS NULL;
              RETURN NULL;
            END $$
            """,
            """
            CREATE OR REPLACE TRIGGER contacts_erase_deleted AFTER UPDATE OF deleted_at ON contacts FOR EACH ROW WHEN (NEW.deleted_at IS NOT NULL)
              EXECUTE FUNCTION contacts_erase_deleted()
            """,
            "UPDATE contacts SET deleted_at = deleted_at WHERE deleted_at IS NOT NULL"])
    }

    func revert(on db: any Database) async throws {
        try await run(db, ["DROP TRIGGER IF EXISTS contacts_erase_deleted ON contacts", "DROP FUNCTION contacts_erase_deleted()", "DROP INDEX contacts_merged_into"])
    }
}
