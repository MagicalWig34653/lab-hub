import Fluent
import SQLKit
import HubCore

// Card E6DED770: the new inbox. Filed means reviewed, filings have a history with undo, due dates can be ticked off,
// "new" is per person, mailboxes remember since when they fail. Expand-only.
struct CreateDMSInbox: AsyncMigration {
    let name = "dms_059_inbox"

    private static let kinds = ["correspondent", "type", "tag", "date", "title", "path", "folder", "amount", "note"]

    private static func kindCheck(_ kinds: [String]) -> [String] {
        ["ALTER TABLE dms_suggestions DROP CONSTRAINT dms_suggestions_kind_check",
         "ALTER TABLE dms_suggestions ADD CONSTRAINT dms_suggestions_kind_check CHECK (kind IN (\(kinds.map { "'\($0)'" }.joined(separator: ", "))))"]
    }

    private static func archivedCheck(_ condition: String) -> [String] {
        ["ALTER TABLE dms_documents DROP CONSTRAINT dms_documents_archived_check",
         "ALTER TABLE dms_documents ADD CONSTRAINT dms_documents_archived_check CHECK (\(condition))"]
    }

    func prepare(on db: any Database) async throws {
        try await run(db, [
            "ALTER TABLE dms_documents ADD COLUMN done_at timestamptz, ADD COLUMN done_by uuid",
            """
            CREATE TABLE dms_document_seen (tenant_id uuid NOT NULL, user_id uuid NOT NULL REFERENCES users (id) ON DELETE CASCADE, document_id uuid NOT NULL,
              seen_at timestamptz NOT NULL DEFAULT now(), PRIMARY KEY (user_id, document_id),
              FOREIGN KEY (tenant_id, document_id) REFERENCES dms_documents (tenant_id, id) ON DELETE CASCADE)
            """,
            // no foreign key on folder_id: the history outlives a deleted folder
            """
            CREATE TABLE dms_filings (id uuid PRIMARY KEY DEFAULT gen_random_uuid(), tenant_id uuid NOT NULL, created_by uuid, rule_id uuid,
              created_at timestamptz NOT NULL DEFAULT now(), undone_at timestamptz, undone_by uuid, UNIQUE (tenant_id, id))
            """,
            "CREATE INDEX dms_filings_page ON dms_filings (tenant_id, created_at DESC, id DESC)",
            """
            CREATE TABLE dms_filing_items (tenant_id uuid NOT NULL, filing_id uuid NOT NULL, document_id uuid NOT NULL, folder_id uuid NOT NULL,
              before jsonb NOT NULL, after jsonb NOT NULL, decided jsonb NOT NULL DEFAULT '[]'::jsonb, PRIMARY KEY (filing_id, document_id),
              FOREIGN KEY (tenant_id, filing_id) REFERENCES dms_filings (tenant_id, id) ON DELETE CASCADE,
              FOREIGN KEY (tenant_id, document_id) REFERENCES dms_documents (tenant_id, id) ON DELETE CASCADE)
            """,
            "CREATE INDEX dms_filing_items_document ON dms_filing_items (tenant_id, document_id)"]
            + Self.archivedCheck("status <> 'archived' OR asn IS NOT NULL OR source IN ('import', 'record') OR folder_id IS NOT NULL") + [
            // A document in a folder is reviewed; one taken out of its folder is not, unless something else closed it.
            """
            CREATE OR REPLACE FUNCTION dms_documents_review_state() RETURNS trigger LANGUAGE plpgsql AS $$
            BEGIN
              IF NEW.folder_id IS NOT NULL THEN
                IF NEW.status = 'needs_review' THEN NEW.status := 'archived'; END IF;
              ELSIF TG_OP = 'UPDATE' THEN
                IF OLD.folder_id IS NOT NULL AND NEW.status = 'archived' AND NEW.asn IS NULL AND NEW.source NOT IN ('import', 'record') THEN NEW.status := 'needs_review'; END IF;
              END IF;
              RETURN NEW;
            END $$
            """,
            "CREATE TRIGGER dms_documents_review_state BEFORE INSERT OR UPDATE OF folder_id, status ON dms_documents FOR EACH ROW EXECUTE FUNCTION dms_documents_review_state()",
            // existing documents: nobody has to touch them
            "UPDATE dms_documents SET status = 'archived' WHERE folder_id IS NOT NULL AND status = 'needs_review'",
            "ALTER TABLE dms_sources ADD COLUMN error_since timestamptz",
            "UPDATE dms_sources SET error_since = last_run_at WHERE last_status = 'error'",
            """
            CREATE OR REPLACE FUNCTION dms_sources_error_since() RETURNS trigger LANGUAGE plpgsql AS $$
            BEGIN
              IF NEW.last_status IS DISTINCT FROM 'error' THEN NEW.error_since := NULL;
              ELSIF NEW.error_since IS NULL THEN NEW.error_since := COALESCE(NEW.last_run_at, now());
              END IF;
              RETURN NEW;
            END $$
            """,
            "CREATE TRIGGER dms_sources_error_since BEFORE INSERT OR UPDATE ON dms_sources FOR EACH ROW EXECUTE FUNCTION dms_sources_error_since()"]
            + Self.kindCheck(Self.kinds + ["done"]))
    }

    func revert(on db: any Database) async throws {
        try await run(db, ["DELETE FROM dms_suggestions WHERE kind = 'done'"] + Self.kindCheck(Self.kinds) + [
            "DROP TRIGGER dms_sources_error_since ON dms_sources", "DROP FUNCTION dms_sources_error_since()", "ALTER TABLE dms_sources DROP COLUMN error_since",
            "DROP TRIGGER dms_documents_review_state ON dms_documents", "DROP FUNCTION dms_documents_review_state()",
            "UPDATE dms_documents SET status = 'needs_review' WHERE status = 'archived' AND asn IS NULL AND source NOT IN ('import', 'record')"]
            + Self.archivedCheck("status <> 'archived' OR asn IS NOT NULL OR source IN ('import', 'record')") + [
            "DROP TABLE dms_filing_items", "DROP TABLE dms_filings", "DROP TABLE dms_document_seen", "ALTER TABLE dms_documents DROP COLUMN done_at, DROP COLUMN done_by"])
    }
}
