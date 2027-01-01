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
              reference text CHECK (reference IS NULL OR char_length(reference) <= 100), amount numeric(14,2), currency text CHECK (currency IS NULL OR currency ~ '^[A-Z]{3}$'),
              file_id uuid NOT NULL REFERENCES files (id) ON DELETE RESTRICT,
              document_id uuid, filed_at timestamptz,
              attempts integer NOT NULL DEFAULT 0, next_attempt_at timestamptz NOT NULL DEFAULT now(), created_at timestamptz NOT NULL DEFAULT now(),
              UNIQUE (tenant_id, record_type, record_id), CHECK ((document_id IS NULL) = (filed_at IS NULL)))
            """,
            "CREATE INDEX document_filings_open ON document_filings (tenant_id, next_attempt_at) WHERE document_id IS NULL",
            "CREATE INDEX document_filings_document ON document_filings (tenant_id, document_id) WHERE document_id IS NOT NULL"])
    }

    func revert(on db: any Database) async throws { try await run(db, ["DROP TABLE document_filings"]) }
}
