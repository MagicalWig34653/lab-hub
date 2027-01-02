import Fluent
import SQLKit

/// Card 87B0610A: finished records that belong into the archive of documents. One module announces a record with its finished file here, another one files it;
/// neither knows the other. The row stays as the proof that the record is filed: it blocks deleting the document and removing the reference.
/// - `UNIQUE (tenant_id, record_type, record_id)`: a record is announced once, so it is filed once.
/// - `document_id` is empty until the record is filed. An archive that is switched off simply leaves the row waiting; switching it on later catches up.
/// - `file_id` points to the stored file of the record itself: the archive reuses it, nothing is stored twice.
/// Expand-only (one new table).
struct CreateDocumentFilings: AsyncMigration {
    let name = "034_document_filings"

    func prepare(on db: any Database) async throws {
        try await run(db, [
            """
            CREATE TABLE document_filings (id uuid PRIMARY KEY DEFAULT gen_random_uuid(), tenant_id uuid NOT NULL,
              record_type text NOT NULL CHECK (record_type ~ '^[a-z][a-z0-9_.]{0,63}$'), record_id uuid NOT NULL,
              category text NOT NULL CHECK (category ~ '^[a-z][a-z0-9_]{0,39}$'),
              title text NOT NULL CHECK (char_length(title) BETWEEN 1 AND 300), doc_date date, contact_id uuid,
              reference text CHECK (reference IS NULL OR char_length(reference) <= 100), amount numeric(18,2), currency text CHECK (currency IS NULL OR currency ~ '^[A-Z]{3}$'),
              file_id uuid NOT NULL REFERENCES files (id) ON DELETE RESTRICT,
              document_id uuid, filed_at timestamptz,
              attempts integer NOT NULL DEFAULT 0, next_attempt_at timestamptz NOT NULL DEFAULT now(), created_at timestamptz NOT NULL DEFAULT now(),
              UNIQUE (tenant_id, record_type, record_id), CHECK ((document_id IS NULL) = (filed_at IS NULL)))
            """,
            "CREATE INDEX document_filings_open ON document_filings (tenant_id, next_attempt_at) WHERE document_id IS NULL",
            "CREATE INDEX document_filings_document ON document_filings (tenant_id, document_id) WHERE document_id IS NOT NULL",
            // The reference stays, also against an older instance that still runs during an update. `LinkService` answers people before this is reached.
            """
            CREATE OR REPLACE FUNCTION links_keep_filing() RETURNS trigger LANGUAGE plpgsql AS $$
            BEGIN
              IF EXISTS (SELECT 1 FROM document_filings f WHERE f.tenant_id = OLD.tenant_id AND f.document_id = OLD.to_id AND f.record_type = OLD.from_type AND f.record_id = OLD.from_id) THEN
                RAISE EXCEPTION 'the reference of a filed record stays' USING ERRCODE = '23000';
              END IF;
              RETURN NEW;
            END $$
            """,
            """
            CREATE TRIGGER links_keep_filing BEFORE UPDATE OF removed_at ON links FOR EACH ROW
              WHEN (OLD.kind = 'attachment' AND OLD.removed_at IS NULL AND NEW.removed_at IS NOT NULL) EXECUTE FUNCTION links_keep_filing()
            """])
    }

    func revert(on db: any Database) async throws { try await run(db, ["DROP TRIGGER links_keep_filing ON links", "DROP FUNCTION links_keep_filing()", "DROP TABLE document_filings"]) }
}

/// The kind of the record as its module calls it, so that the archive can tell apart records of one category. Empty for records announced without one.
/// Expand-only (one nullable column).
struct AddDocumentFilingKind: AsyncMigration {
    let name = "035_document_filing_kind"

    func prepare(on db: any Database) async throws {
        try await run(db, ["ALTER TABLE document_filings ADD COLUMN kind text CHECK (kind ~ '^[a-z][a-z0-9_]{0,39}$')"])
    }

    func revert(on db: any Database) async throws { try await run(db, ["ALTER TABLE document_filings DROP COLUMN kind"]) }
}
