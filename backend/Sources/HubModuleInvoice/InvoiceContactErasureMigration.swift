import Fluent
import HubCore

/// Card 4251CA76 (WP-H3): what this module keeps about an erased contact besides finished documents: previews of its documents and the supplier name in a
/// stored answer. Finished documents carry their own copy of the recipient and stay as they are.
struct CreateInvoiceContactErasure: AsyncMigration {
    let name = "invoice_056_contact_erasure"

    func prepare(on db: any Database) async throws {
        try await run(db, [
            """
            CREATE OR REPLACE FUNCTION invoice_forget_contact() RETURNS trigger LANGUAGE plpgsql AS $$
            BEGIN
              DELETE FROM invoice_previews p USING invoice_documents d
                WHERE d.tenant_id = NEW.tenant_id AND d.contact_id = NEW.id AND p.tenant_id = d.tenant_id AND p.document_id = d.id;
              UPDATE idempotency_keys SET response_body = jsonb_set(response_body::jsonb, '{supplier_name}', to_jsonb('Gelöschter Kontakt'::text), false)::text
                WHERE tenant_id = NEW.tenant_id AND response_body ~* ('"supplier_id": ?"' || NEW.id || '"');
              RETURN NULL;
            END $$
            """,
            """
            CREATE OR REPLACE TRIGGER invoice_forget_contact AFTER UPDATE OF deleted_at ON contacts FOR EACH ROW WHEN (NEW.deleted_at IS NOT NULL)
              EXECUTE FUNCTION invoice_forget_contact()
            """,
            "UPDATE contacts SET deleted_at = deleted_at WHERE deleted_at IS NOT NULL"])
    }

    func revert(on db: any Database) async throws {
        try await run(db, ["DROP TRIGGER IF EXISTS invoice_forget_contact ON contacts", "DROP FUNCTION invoice_forget_contact()"])
    }
}
