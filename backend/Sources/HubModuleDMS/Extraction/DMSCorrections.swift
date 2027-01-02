import Vapor
import Fluent
import SQLKit
import HubCore

// Card 19349F2B: a person's own amount, due date and number of a document. Kept apart from `dms_extractions`, so reading the document again
// never touches them. Everything that shows, filters, sorts or sums goes through `join`, where the own value wins.

/// Migration `dms_059_corrections` (expand-only). A row exists only while at least one own value is set.
struct CreateDMSCorrections: AsyncMigration {
    let name = "dms_059_corrections"

    func prepare(on db: any Database) async throws {
        try await run(db, ["""
            CREATE TABLE dms_corrections (document_id uuid PRIMARY KEY, tenant_id uuid NOT NULL,
              amount numeric(14,2), currency text CHECK (currency IS NULL OR currency ~ '^[A-Z]{3}$'), due_date date,
              reference text CHECK (reference IS NULL OR char_length(reference) <= 100),
              updated_by uuid, updated_at timestamptz NOT NULL DEFAULT now(),
              FOREIGN KEY (tenant_id, document_id) REFERENCES dms_documents (tenant_id, id))
            """])
    }

    func revert(on db: any Database) async throws {
        try await run(db, ["DROP TABLE dms_corrections"])
    }
}

/// What the text recognition read, shown next to an own value.
struct DMSDetectedValues: Content, Sendable, Equatable {
    let amount: String?
    let currency: String?
    let due_date: String?
    let reference: String?
}

enum DMSCorrections {
    /// The patch keys that set or drop an own value.
    static let keys: Set<String> = ["amount", "currency", "due_date", "reference"]

    /// Alias `x` = the values that count for the document `d`.
    static let join = """
        LEFT JOIN dms_extractions xe ON xe.document_id = d.id AND xe.tenant_id = d.tenant_id
        LEFT JOIN dms_corrections xc ON xc.document_id = d.id AND xc.tenant_id = d.tenant_id
        CROSS JOIN LATERAL (SELECT xe.kind, xe.kind_score, xe.kind_certain, xe.extractor_version, xe.extracted_date,
          COALESCE(xc.amount, xe.amount) AS amount,
          CASE WHEN xc.amount IS NULL THEN xe.currency ELSE COALESCE(xc.currency, xe.currency, 'EUR') END AS currency,
          COALESCE(xc.due_date, xe.due_date) AS due_date,
          COALESCE(xc.reference, xe.reference) AS reference,
          GREATEST(xe.updated_at, xc.updated_at) AS updated_at,
          array_remove(ARRAY[CASE WHEN xc.amount IS NOT NULL THEN 'amount' END, CASE WHEN xc.due_date IS NOT NULL THEN 'due_date' END,
                             CASE WHEN xc.reference IS NOT NULL THEN 'reference' END], NULL) AS corrected) x
        """

    /// Validated change of own values; `nil` inside = back to the recognised value.
    struct Change: Sendable {
        let amount: String??
        let currency: String?
        let due: String??
        let reference: String??

        init?(_ body: DMSDocumentPatch) throws {
            let present = body.present
            guard !present.isDisjoint(with: DMSCorrections.keys) else { return nil }
            if let a = body.amount, a.range(of: "^-?[0-9]{1,12}(\\.[0-9]{1,2})?$", options: .regularExpression) == nil { throw DMSError.invalid("amount") }
            if present.contains("currency") {
                // A currency belongs to an own amount of the same request.
                guard body.amount != nil else { throw DMSError.invalid("currency", "amount_required") }
                if let c = body.currency, c.range(of: "^[A-Z]{3}$", options: .regularExpression) == nil { throw DMSError.invalid("currency") }
            }
            let trimmed = body.reference?.trimmingCharacters(in: .whitespacesAndNewlines)
            if let trimmed {
                if trimmed.isEmpty { throw DMSError.invalid("reference", "required") }
                if trimmed.unicodeScalars.count > 100 { throw DMSError.invalid("reference", "too_long") }
            }
            let checkedDue = try body.due_date.map { try DMSError.date($0, "due_date") }
            amount = present.contains("amount") ? .some(body.amount) : .none
            currency = body.currency
            due = present.contains("due_date") ? .some(checkedDue) : .none
            reference = present.contains("reference") ? .some(trimmed) : .none
        }

        /// In the transaction of the caller, which holds the lock on the document.
        func apply(to document: UUID, tenant: UUID, actor: UUID, on s: any SQLDatabase) async throws {
            // What a filed record says comes from the record; it is corrected where the record is kept.
            if try await DMSRecordFiling.record(of: document, tenant: tenant, on: s) != nil { throw HubError(.conflict, "document_linked") }
            try await s.raw("INSERT INTO dms_corrections (document_id, tenant_id) VALUES (\(bind: document), \(bind: tenant)) ON CONFLICT (document_id) DO NOTHING").run()
            let setAmount = amount != nil, newAmount = amount ?? nil
            try await s.raw("""
                UPDATE dms_corrections SET
                  amount = CASE WHEN \(bind: setAmount) THEN \(bind: newAmount)::text::numeric ELSE amount END,
                  currency = CASE WHEN NOT \(bind: setAmount) THEN currency WHEN \(bind: newAmount)::text IS NULL THEN NULL
                             ELSE COALESCE(\(bind: currency)::text, currency) END,
                  due_date = CASE WHEN \(bind: due != nil) THEN \(bind: due ?? nil)::text::date ELSE due_date END,
                  reference = CASE WHEN \(bind: reference != nil) THEN \(bind: reference ?? nil)::text ELSE reference END,
                  updated_by = \(bind: actor), updated_at = now()
                WHERE tenant_id = \(bind: tenant) AND document_id = \(bind: document)
                """).run()
            try await s.raw("""
                DELETE FROM dms_corrections WHERE tenant_id = \(bind: tenant) AND document_id = \(bind: document)
                  AND amount IS NULL AND due_date IS NULL AND reference IS NULL
                """).run()
        }
    }

    /// The detail view of the recognition result with the own values of the document in place.
    static func detail(_ f: DocumentFacts, tenant: UUID, on s: any SQLDatabase) async throws -> DMSExtractionOut {
        var out = DMSExtraction.out(f, detail: true)
        guard let row = try await s.raw("""
            SELECT \(unsafeRaw: DMSDocuments.extractionColumns) FROM dms_documents d \(unsafeRaw: join)
            WHERE d.tenant_id = \(bind: tenant) AND d.id = \(bind: f.documentID)
            """).first(), let own = try DMSDocuments.extractionSummary(row), let corrected = own.corrected else { return out }
        out.detected = DMSDetectedValues(amount: out.amount, currency: out.currency, due_date: out.due_date, reference: out.reference)
        out.corrected = corrected
        let amount = corrected.contains("amount"), due = corrected.contains("due_date"), reference = corrected.contains("reference")
        if amount { out.amount = own.amount; out.currency = own.currency }
        if due { out.due_date = own.due_date }
        if reference { out.reference = own.reference }
        if let i = out.invoice {
            out.invoice = InvoiceProfile(number: reference ? own.reference : i.number, issue_date: i.issue_date, due_date: due ? own.due_date : i.due_date,
                                         gross: amount ? own.amount : i.gross, net: i.net, tax: i.tax, currency: amount ? own.currency : i.currency,
                                         seller_name: i.seller_name, seller_iban: i.seller_iban, seller_vat_id: i.seller_vat_id)
        }
        return out
    }
}
