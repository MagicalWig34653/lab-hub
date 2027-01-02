import Vapor
import Fluent
import SQLKit
import HubCore

// WP-D2: Dokumente (Anlegen aus Upload, Lesen, Ändern, ASN-Vergabe, Papierkorb). Alles mandantengefiltert, jede Änderung in einer Transaktion mit Audit.
// Korrespondent = Kern-`links` (from dms.document, to contact, kind correspondent): Kontakt-Merge (K5) schreibt Verweise automatisch um.

/// Transaktion, die sowohl Fluent-`Database` (für Kerndienste) als auch SQL-Zugriff bereitstellt. Verschachtelte Transaktionen laufen in derselben Verbindung.
func dmsTransaction<T: Sendable>(_ db: any Database, _ body: @escaping @Sendable (any Database, any SQLDatabase) async throws -> T) async throws -> T {
    try await db.transaction { tx in try await body(tx, try sql(tx)) }
}

enum DMSDocuments {
    static let asnKey = CounterKey(space: "dms", name: "asn")
    static let correspondentKind = "correspondent"

    private static let columns = """
        d.id, d.title, d.doc_date::text AS doc_date, d.received_at, d.document_type_id, d.storage_path_id, d.folder_id, d.kind_conflict,
        (SELECT ot.counts_as FROM dms_document_types ot WHERE ot.tenant_id = d.tenant_id AND ot.id = d.document_type_id) AS counts_as,
        (SELECT l.to_id FROM links l WHERE l.tenant_id = d.tenant_id AND l.from_type = 'dms.document' AND l.from_id = d.id AND l.to_type = 'contact'
           AND l.kind = 'correspondent' AND l.removed_at IS NULL ORDER BY l.created_at, l.id LIMIT 1) AS correspondent_id,
        d.asn, d.status, d.trashed_at, d.trash_reason, d.created_by, d.created_at, d.updated_at, d.rev, d.source,
        (SELECT count(*) FROM dms_suggestions g WHERE g.tenant_id = d.tenant_id AND g.document_id = d.id AND g.state = 'open')::int AS open_suggestions,
        EXISTS (SELECT 1 FROM dms_document_files tf WHERE tf.tenant_id = d.tenant_id AND tf.document_id = d.id AND tf.role = 'thumbnail') AS has_thumbnail
        """

    /// WP-D7: overview columns of the values that count (`DMSCorrections.join`, alias `x`), the same aliases in list and single view.
    static let extractionColumns = """
        x.kind AS x_kind, x.kind_score::float8 AS x_score, x.kind_certain AS x_certain, x.extractor_version AS x_version, x.amount::text AS x_amount, x.currency AS x_currency,
        x.extracted_date::text AS x_date, x.due_date::text AS x_due, x.reference AS x_reference, x.updated_at AS x_updated, x.corrected AS x_corrected
        """
    static let extractionJoin = DMSCorrections.join

    static func extractionSummary(_ r: any SQLRow) throws -> DMSExtractionOut? {
        let kind = try r.decode(column: "x_kind", as: String?.self)
        let corrected = try r.decode(column: "x_corrected", as: [String].self)
        // Own values of a document nothing was read from are a result of their own.
        guard kind != nil || !corrected.isEmpty else { return nil }
        var out = DMSExtractionOut(kind: kind ?? DocumentKind.other.rawValue, kind_score: try r.decode(column: "x_score", as: Double?.self) ?? 0,
                                   kind_certain: try r.decode(column: "x_certain", as: Bool?.self) ?? false,
                                   extractor_version: Int(try r.decode(column: "x_version", as: Int32?.self) ?? 0), amount: try r.decode(column: "x_amount", as: String?.self),
                                   currency: try r.decode(column: "x_currency", as: String?.self), extracted_date: try r.decode(column: "x_date", as: String?.self),
                                   due_date: try r.decode(column: "x_due", as: String?.self), reference: try r.decode(column: "x_reference", as: String?.self),
                                   updated_at: iso(try r.decode(column: "x_updated", as: Date.self)))
        out.corrected = corrected.isEmpty ? nil : corrected
        return out
    }

    /// Same rule as `DMSKinds.effective`: the chosen kind counts, a credit note filed with the invoices stays a credit note.
    /// List, detail and search answer with this value; the row carries the column `counts_as`.
    static func shownKind(_ r: any SQLRow, detected: String?) throws -> String? {
        let countsAs = try r.decode(column: "counts_as", as: String?.self)
        if countsAs == "invoice", detected == "credit_note" { return detected }
        return countsAs ?? detected
    }

    private static func summary(_ r: any SQLRow) throws -> DMSDocumentOut {
        var out = DMSDocumentOut(
            id: try r.decode(column: "id", as: UUID.self), title: try r.decode(column: "title", as: String.self),
            doc_date: try r.decode(column: "doc_date", as: String?.self), received_at: iso(try r.decode(column: "received_at", as: Date.self)),
            document_type_id: try r.decode(column: "document_type_id", as: UUID?.self), storage_path_id: try r.decode(column: "storage_path_id", as: UUID?.self),
            folder_id: try r.decode(column: "folder_id", as: UUID?.self), correspondent_id: try r.decode(column: "correspondent_id", as: UUID?.self), asn: try r.decode(column: "asn", as: Int64?.self),
            status: try r.decode(column: "status", as: String.self), trashed_at: try r.decode(column: "trashed_at", as: Date?.self).map(iso),
            trash_reason: try r.decode(column: "trash_reason", as: String?.self), created_by: try r.decode(column: "created_by", as: UUID?.self),
            created_at: iso(try r.decode(column: "created_at", as: Date.self)), updated_at: iso(try r.decode(column: "updated_at", as: Date.self)),
            rev: Int(try r.decode(column: "rev", as: Int32.self)), source: try r.decode(column: "source", as: String.self),
            open_suggestions: Int(try r.decode(column: "open_suggestions", as: Int32.self)), has_thumbnail: try r.decode(column: "has_thumbnail", as: Bool.self))
        out.extraction = try extractionSummary(r)
        out.kind_id = out.document_type_id
        out.kind = try shownKind(r, detected: out.extraction?.kind)
        out.kind_conflict = try r.decode(column: "kind_conflict", as: String?.self)
        return out
    }

    // MARK: Lesen

    /// Einzelansicht mit Tags, Feldern und Dateien. Fremde oder unbekannte ID: nil (Aufrufer antwortet 404).
    static func load(_ id: UUID, tenant: UUID, on s: any SQLDatabase) async throws -> DMSDocumentOut? {
        guard let row = try await s.raw("SELECT \(unsafeRaw: columns), \(unsafeRaw: extractionColumns) FROM dms_documents d \(unsafeRaw: extractionJoin) WHERE d.tenant_id = \(bind: tenant) AND d.id = \(bind: id)").first() else { return nil }
        var out = try summary(row)
        out.origin = try await DMSDocumentOrigin.load(id, tenant: tenant, on: s)
        out.filed_record = try await DMSRecordFiling.record(of: id, tenant: tenant, on: s)
        if out.extraction != nil, let f = try await DMSExtraction.loadFacts(document: id, tenant: tenant, on: s) { out.extraction = try await DMSCorrections.detail(f, tenant: tenant, on: s) }
        out.tag_ids = try await s.raw("SELECT tag_id FROM dms_document_tags WHERE tenant_id = \(bind: tenant) AND document_id = \(bind: id) ORDER BY tag_id").all()
            .map { try $0.decode(column: "tag_id", as: UUID.self) }
        var fields: [String: DMSFieldValue] = [:]
        for r in try await s.raw("""
            SELECT f.code, f.data_type, v.value_text, v.value_numeric::text AS value_numeric, v.value_date::text AS value_date, v.value_bool
            FROM dms_document_fields v JOIN dms_custom_fields f ON f.id = v.field_id AND f.tenant_id = v.tenant_id
            WHERE v.tenant_id = \(bind: tenant) AND v.document_id = \(bind: id)
            """).all() {
            let code = try r.decode(column: "code", as: String.self)
            switch try r.decode(column: "data_type", as: String.self) {
            case "int": fields[code] = .int(Int64(try r.decode(column: "value_numeric", as: String?.self) ?? "0") ?? 0)
            case "decimal": fields[code] = .string(try r.decode(column: "value_numeric", as: String?.self) ?? "")
            case "date": fields[code] = .string(try r.decode(column: "value_date", as: String?.self) ?? "")
            case "bool": fields[code] = .bool(try r.decode(column: "value_bool", as: Bool?.self) ?? false)
            default: fields[code] = .string(try r.decode(column: "value_text", as: String?.self) ?? "")
            }
        }
        out.fields = fields
        out.files = try await s.raw("""
            SELECT id, created_at, role, mime, size_bytes, sha256, page_count, original_name FROM dms_document_files
            WHERE tenant_id = \(bind: tenant) AND document_id = \(bind: id) ORDER BY created_at, id
            """).all().map {
            DMSFileOut(id: try $0.decode(column: "id", as: UUID.self), created_at: iso(try $0.decode(column: "created_at", as: Date.self)),
                       role: try $0.decode(column: "role", as: String.self), mime: try $0.decode(column: "mime", as: String.self),
                       size_bytes: try $0.decode(column: "size_bytes", as: Int64.self), sha256: try $0.decode(column: "sha256", as: String.self),
                       page_count: try $0.decode(column: "page_count", as: Int32?.self).map(Int.init), original_name: try $0.decode(column: "original_name", as: String?.self))
        }
        return out
    }

    struct Filter: Sendable {
        var trashed = false
        var status: String?
        var typeID: UUID?
        var tagID: UUID?
        var correspondentID: UUID?
        var asn: Int64?
        var q: String?
        // WP-D7: Extraktion (Art und Fakten), Sortierung
        var kind: String?
        var kindCertain: Bool?
        /// Card C7552498: documents whose detected kind disagreed with the chosen one at the update.
        var kindConflict: Bool?
        var currency: String?
        var amountMin: String?, amountMax: String?
        var extractedFrom: String?, extractedTo: String?
        var dueFrom: String?, dueTo: String?
        var reference: String?
        // WP-D9: Quelle, offene Vorschläge
        var source: String?
        var hasOpenSuggestions: Bool?
        /// Card 02AB965A: inbox or a folder
        var folder: DMSFolderFilter?
        var sort = "created_at"
        var descending = false
    }

    /// Sortierschlüssel (feste Liste, nie Nutzereingabe im SQL). Fehlende Werte stehen immer am Ende; der Cursor trägt den Schlüssel als Text.
    static func sortSpec(_ sort: String, descending: Bool) -> (expr: String, text: String, cast: String) {
        func nulls(_ col: String, _ lo: String, _ hi: String) -> String { "COALESCE(\(col), \(descending ? lo : hi))" }
        switch sort {
        case "amount": let e = nulls("x.amount", "-1e15::numeric", "1e15::numeric"); return (e, "(\(e))::text", "numeric")
        case "extracted_date": let e = nulls("x.extracted_date", "DATE '0001-01-01'", "DATE '9999-12-31'"); return (e, "(\(e))::text", "date")
        case "due_date": let e = nulls("x.due_date", "DATE '0001-01-01'", "DATE '9999-12-31'"); return (e, "(\(e))::text", "date")
        default: return ("d.created_at", "d.created_at::text", "timestamptz")
        }
    }

    /// Gemeinsame Bedingungen von Liste, Summen und Suche (Alias `d` = dms_documents, `x` = dms_extractions): Extraktion, Quelle, offene Vorschläge.
    static func extractionConditions(_ f: Filter) -> SQLQueryString {
        let folder = f.folder?.condition ?? ""
        return """
        AND (\(bind: f.kind)::text IS NULL OR \(unsafeRaw: DMSKinds.effective) = \(bind: f.kind)::text)
        AND (\(bind: f.kindCertain)::boolean IS NULL OR (\(unsafeRaw: DMSKinds.certain)) = \(bind: f.kindCertain)::boolean)
        AND (\(bind: f.kindConflict)::boolean IS NULL OR (d.kind_conflict IS NOT NULL) = \(bind: f.kindConflict)::boolean)
        AND (\(bind: f.currency)::text IS NULL OR x.currency = \(bind: f.currency)::text)
        AND (\(bind: f.amountMin)::text IS NULL OR x.amount >= \(bind: f.amountMin)::text::numeric)
        AND (\(bind: f.amountMax)::text IS NULL OR x.amount <= \(bind: f.amountMax)::text::numeric)
        AND (\(bind: f.extractedFrom)::text IS NULL OR x.extracted_date >= \(bind: f.extractedFrom)::text::date)
        AND (\(bind: f.extractedTo)::text IS NULL OR x.extracted_date <= \(bind: f.extractedTo)::text::date)
        AND (\(bind: f.dueFrom)::text IS NULL OR x.due_date >= \(bind: f.dueFrom)::text::date)
        AND (\(bind: f.dueTo)::text IS NULL OR x.due_date <= \(bind: f.dueTo)::text::date)
        AND (\(bind: f.reference)::text IS NULL OR x.reference = \(bind: f.reference)::text)
        AND (\(bind: f.source)::text IS NULL OR d.source = \(bind: f.source)::text)
        AND (\(bind: f.hasOpenSuggestions)::boolean IS NULL OR \(bind: f.hasOpenSuggestions)::boolean =
              EXISTS (SELECT 1 FROM dms_suggestions g WHERE g.tenant_id = d.tenant_id AND g.document_id = d.id AND g.state = 'open'))\(folder)
        """
    }

    /// Bedingungen der Liste ohne Cursor (Mandant, Papierkorb, Stammdaten, Titel, Extraktion).
    private static func listConditions(tenant: UUID, _ f: Filter) -> SQLQueryString {
        let pattern = f.q.flatMap { $0.isEmpty ? nil : "%" + $0.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "%", with: "\\%").replacingOccurrences(of: "_", with: "\\_") + "%" }
        return """
            d.tenant_id = \(bind: tenant) AND (d.trashed_at IS NOT NULL) = \(bind: f.trashed)
              AND (\(bind: f.status)::text IS NULL OR d.status = \(bind: f.status)::text)
              AND (\(bind: f.typeID)::uuid IS NULL OR d.document_type_id = \(bind: f.typeID)::uuid)
              AND (\(bind: f.asn)::bigint IS NULL OR d.asn = \(bind: f.asn)::bigint)
              AND (\(bind: f.tagID)::uuid IS NULL OR EXISTS (SELECT 1 FROM dms_document_tags t WHERE t.document_id = d.id AND t.tag_id = \(bind: f.tagID)::uuid))
              AND (\(bind: f.correspondentID)::uuid IS NULL OR EXISTS (SELECT 1 FROM links l WHERE l.tenant_id = d.tenant_id AND l.from_type = 'dms.document'
                    AND l.from_id = d.id AND l.to_type = 'contact' AND l.kind = 'correspondent' AND l.removed_at IS NULL AND l.to_id = \(bind: f.correspondentID)::uuid))
              AND (\(bind: pattern)::text IS NULL OR d.title ILIKE \(bind: pattern)::text)
              \(extractionConditions(f))
            """
    }

    struct Totals: Content, Sendable, Equatable {
        /// ISO-Währung; `nil` = Betrag ohne erkannte Währung (nie mit anderen Währungen vermischt).
        let currency: String?
        /// Dezimalzeichenkette (numeric, nie Gleitkomma), zwei Nachkommastellen.
        let sum: String
        /// Anzahl der Dokumente mit Betrag in dieser Währung.
        let count: Int
    }

    struct Page: Content, Sendable {
        let items: [DMSDocumentOut]
        let next_cursor: String?
        let total: Int?
        /// WP-D9: nur mit `totals=true`; Summe der Beträge der gefilterten Menge je Währung (ohne Cursor, über alle Seiten).
        let totals: [Totals]?
    }

    static func list(tenant: UUID, page: HubPageRequest, filter f: Filter, withTotals: Bool = false, on db: any Database) async throws -> Page {
        let s = try sql(db)
        let cur = page.cursor
        let spec = sortSpec(f.sort, descending: f.descending)
        let op = f.descending ? "<" : ">", dir = f.descending ? "DESC" : "ASC"
        let cursorClause: SQLQueryString = cur == nil ? "TRUE"
            : "(\(unsafeRaw: spec.expr), d.id) \(unsafeRaw: op) (\(bind: cur!.createdAt)::\(unsafeRaw: spec.cast), \(bind: cur!.id)::uuid)"
        let conditions = listConditions(tenant: tenant, f)
        let rows = try await s.raw("""
            SELECT \(unsafeRaw: columns), \(unsafeRaw: extractionColumns), \(unsafeRaw: spec.text) AS created_text FROM dms_documents d \(unsafeRaw: extractionJoin)
            WHERE \(conditions)
              AND \(cursorClause)
            ORDER BY \(unsafeRaw: spec.expr) \(unsafeRaw: dir), d.id \(unsafeRaw: dir) LIMIT \(bind: page.limit + 1)
            """).all()
        let items = try rows.map { (try summary($0), try $0.decode(column: "created_text", as: String.self)) }
        var total: Int?
        if page.wantsCount {
            total = Int(try await s.raw("SELECT count(*)::bigint AS n FROM dms_documents WHERE tenant_id = \(bind: tenant) AND (trashed_at IS NOT NULL) = \(bind: f.trashed)")
                .first()?.decode(column: "n", as: Int64.self) ?? 0)
        }
        var totals: [Totals]?
        if withTotals {
            totals = try await s.raw("""
                SELECT x.currency, sum(x.amount)::text AS sum, count(*)::bigint AS n FROM dms_documents d \(unsafeRaw: extractionJoin)
                WHERE \(conditions) AND x.amount IS NOT NULL GROUP BY x.currency ORDER BY x.currency NULLS LAST
                """).all().map {
                Totals(currency: try $0.decode(column: "currency", as: String?.self), sum: try $0.decode(column: "sum", as: String.self), count: Int(try $0.decode(column: "n", as: Int64.self)))
            }
        }
        let created = Dictionary(uniqueKeysWithValues: items.map { ($0.0.id, $0.1) })
        let p = HubPage(fetched: items.map(\.0), limit: page.limit, cursorOf: { PageCursor(createdAt: created[$0.id] ?? "", id: $0.id) }, total: total)
        return Page(items: p.items, next_cursor: p.next_cursor, total: p.total, totals: totals)
    }

    // MARK: Anlegen aus Upload

    struct NewDocument: Sendable {
        let title: String
        let docDate: String?
        let typeID: UUID?
        let originalName: String?
        let archive: Bool
        let kind: DMSFileKind
        let stored: StoredObject
        let backend: ObjectStoreKind
        /// WP-H6: Speicherquota des Mandanten in Bytes (Summe aller `files` des Mandanten, Dedup zählt einmal).
        let quotaBytes: Int64
        /// WP-H6: prüft unter der Blob-Sperre, dass das Objekt noch im Speicher liegt (ein paralleler, fehlgeschlagener Upload darf es nicht verworfen haben).
        var verifyBlob: (@Sendable (any SQLDatabase) async throws -> Bool)? = nil
        /// WP-O2: Priorität des OCR-Jobs; nil = kein OCR-Job (Modul ohne Worker-Anbindung, z. B. in Tests).
        var ocrPriority: Int? = nil
        /// WP-D4: Quelle des Eingangsvorgangs (Standard Upload), Herkunftskennung (ohne Nutzdaten) und Absender (Mail, für die Regelbedingung `sender_contains`).
        var ingestSource: DMSIngest.Source = .upload
        var originRef: String? = nil
        var sender: String? = nil
        /// Card E48E431C: subject and date header of the mail, for `origin`.
        var mailSubject: String? = nil
        var mailDate: String? = nil
        /// WP-D9: Quelle des Dokuments; nil = aus `ingestSource` abgeleitet (der Paperless-Import setzt `.import`).
        var documentSource: DMSDocumentSource? = nil
        /// Card 02AB965A: folder chosen by a person or by the confirmed mapping; nil = inbox.
        var folderID: UUID? = nil
    }

    /// Dokument mit Original in einer Transaktion. Gleiches Original im Mandanten: Hinweis `duplicates`, kein Abbruch.
    /// Mit `archive` wird die ASN in derselben Transaktion vergeben (Rollback gibt die Nummer zurück).
    /// `actor`: nil = the system itself (filed records).
    static func create(tenant: UUID, actor: UUID?, requestID: String, doc n: NewDocument, on db: any Database) async throws -> DMSDocumentOut {
        try await dmsTransaction(db) { _, s in
            // WP-H6: erst Blob-Sperre (serialisiert gegen das Verwerfen unreferenzierter Blobs), dann Mandanten-Quota-Sperre; Reihenfolge immer so.
            try await DMSUpload.lockBlob(tenant: tenant, sha256: n.stored.key.sha256, on: s)
            if try await s.raw("SELECT 1 AS x FROM files WHERE tenant_id = \(bind: tenant) AND sha256 = \(bind: n.stored.key.sha256)").first() == nil {
                try await DMSUpload.enforceQuota(tenant: tenant, adding: n.stored.size, limit: n.quotaBytes, on: s)
            }
            if let verify = n.verifyBlob, !(try await verify(s)) { throw HubError(.conflict, "upload_interrupted") }
            let fileID = try await FileRecordService(s).register(n.stored, backend: n.backend, contentType: n.kind.mime)
            if let typeID = n.typeID { try await requireRef("dms_document_types", typeID, tenant: tenant, field: "document_type_id", on: s) }
            if let folder = n.folderID { try await DMSFolders.requireTarget(folder, tenant: tenant, on: s) }
            let duplicates = try await s.raw("""
                SELECT document_id FROM dms_document_files WHERE tenant_id = \(bind: tenant) AND sha256 = \(bind: n.stored.key.sha256) AND role = 'original'
                ORDER BY created_at, id LIMIT 20
                """).all().map { try $0.decode(column: "document_id", as: UUID.self) }
            guard let row = try await s.raw("""
                INSERT INTO dms_documents (tenant_id, title, doc_date, document_type_id, folder_id, created_by, source)
                VALUES (\(bind: tenant), \(bind: n.title), \(bind: n.docDate)::text::date, \(bind: n.typeID), \(bind: n.folderID), \(bind: actor), \(bind: (n.documentSource ?? DMSDocumentSource(ingest: n.ingestSource)).rawValue)) RETURNING id
                """).first() else { throw Abort(.internalServerError) }
            let id = try row.decode(column: "id", as: UUID.self)
            try await s.raw("""
                INSERT INTO dms_document_files (tenant_id, document_id, role, file_id, mime, size_bytes, sha256, original_name)
                VALUES (\(bind: tenant), \(bind: id), 'original', \(bind: fileID), \(bind: n.kind.mime), \(bind: n.stored.size), \(bind: n.stored.key.sha256), \(bind: n.originalName))
                """).run()
            try await DMSDuplicates.detectHash(document: id, sha256: n.stored.key.sha256, tenant: tenant, on: s)   // WP-D3 Stufe 1
            var asn: Int64?
            // WP-O1: Eingangsvorgang; Upload hat Speichern und Hash synchron erledigt, weitere Schritte (OCR usw.) führen Worker aus.
            let ingestID = try await DMSIngest.create(tenant: tenant, document: id, source: n.ingestSource, originRef: n.originRef, sender: n.sender, mailSubject: n.mailSubject, mailDate: n.mailDate, actor: actor, upTo: .hashed, on: s)
            try await AuditLog.record(AuditEvent(action: "dms.ingest.received", actor: actor, tenant: tenant, subjectType: "dms.ingest_item", subjectID: ingestID.uuidString,
                                                 meta: ["source": .safe(n.ingestSource.rawValue)], requestID: requestID), on: s)
            if let priority = n.ocrPriority { try await DMSOCR.enqueue(item: ingestID, tenant: tenant, priority: priority, on: s) }
            if n.archive { asn = try await assignASN(id, tenant: tenant, actor: actor, requestID: requestID, on: s) }
            try await AuditLog.record(AuditEvent(action: "dms.document.created", actor: actor, tenant: tenant, subjectType: "dms.document", subjectID: id.uuidString,
                                                 meta: ["kind": .safe(n.kind.rawValue), "size": .number(n.stored.size), "duplicates": .number(Int64(duplicates.count)),
                                                        "archived": .number(asn == nil ? 0 : 1)], requestID: requestID), on: s)
            guard var out = try await load(id, tenant: tenant, on: s) else { throw Abort(.internalServerError) }
            out.duplicates = duplicates
            out.ingest_item_id = ingestID
            return out
        }
    }

    /// WP-AB3: weitere Datei (Rolle `derivative`) zu einem bestehenden Dokument. Original und Dokumentzeile bleiben unverändert.
    /// Sperrreihenfolge wie beim endgültigen Löschen (`DMSPurge`): Dokumentzeile, dann Blob, dann Quota.
    static func addDerivative(_ id: UUID, tenant: UUID, actor: UUID, requestID: String, name: String?, kind: DMSFileKind, stored: StoredObject, backend: ObjectStoreKind,
                              quotaBytes: Int64, verifyBlob: @escaping @Sendable (any SQLDatabase) async throws -> Bool, on db: any Database) async throws -> DMSDocumentOut {
        try await dmsTransaction(db) { _, s in
            guard let row = try await s.raw("SELECT trashed_at FROM dms_documents WHERE tenant_id = \(bind: tenant) AND id = \(bind: id) FOR UPDATE").first()
            else { throw DMSError.notFound }
            if try row.decode(column: "trashed_at", as: Date?.self) != nil { throw DMSError.trashed }
            try await DMSUpload.lockBlob(tenant: tenant, sha256: stored.key.sha256, on: s)
            if try await s.raw("SELECT 1 AS x FROM files WHERE tenant_id = \(bind: tenant) AND sha256 = \(bind: stored.key.sha256)").first() == nil {
                try await DMSUpload.enforceQuota(tenant: tenant, adding: stored.size, limit: quotaBytes, on: s)
            }
            if !(try await verifyBlob(s)) { throw HubError(.conflict, "upload_interrupted") }
            let fileID = try await FileRecordService(s).register(stored, backend: backend, contentType: kind.mime)
            try await s.raw("""
                INSERT INTO dms_document_files (tenant_id, document_id, role, file_id, mime, size_bytes, sha256, original_name)
                VALUES (\(bind: tenant), \(bind: id), 'derivative', \(bind: fileID), \(bind: kind.mime), \(bind: stored.size), \(bind: stored.key.sha256), \(bind: name))
                """).run()
            try await AuditLog.record(AuditEvent(action: "dms.document.derivative_added", actor: actor, tenant: tenant, subjectType: "dms.document", subjectID: id.uuidString,
                                                 meta: ["kind": .safe(kind.rawValue), "size": .number(stored.size)], requestID: requestID), on: s)
            guard let out = try await load(id, tenant: tenant, on: s) else { throw Abort(.internalServerError) }
            return out
        }
    }

    /// Verweis auf eine Stammdatenzeile des Mandanten; fremd oder unbekannt: 422 (keine Auskunft über andere Mandanten).
    static func requireRef(_ table: String, _ id: UUID, tenant: UUID, field: String, on s: any SQLDatabase) async throws {
        guard try await s.raw("SELECT 1 AS x FROM \(unsafeRaw: table) WHERE tenant_id = \(bind: tenant) AND id = \(bind: id)").first() != nil
        else { throw DMSError.invalid(field, "unknown") }
    }

    // MARK: ASN (AK-D7)

    /// Vergibt die Archivnummer atomar: Zeilensperre auf dem Dokument, dann Zähler `dms:asn` in derselben Transaktion (Rollback macht die Nummer wieder frei).
    /// Idempotent: eine vorhandene ASN bleibt. Reihenfolge der Sperren immer Dokument, dann Zähler.
    @discardableResult
    static func assignASN(_ id: UUID, tenant: UUID, actor: UUID?, requestID: String, on s: any SQLDatabase) async throws -> Int64 {
        guard let row = try await s.raw("SELECT asn, trashed_at FROM dms_documents WHERE tenant_id = \(bind: tenant) AND id = \(bind: id) FOR UPDATE").first()
        else { throw DMSError.notFound }
        if try row.decode(column: "trashed_at", as: Date?.self) != nil { throw DMSError.trashed }
        if let existing = try row.decode(column: "asn", as: Int64?.self) { return existing }
        let asn = try await CounterService(s).next(tenant: tenant, key: asnKey, on: s)
        try await s.raw("""
            UPDATE dms_documents SET asn = \(bind: asn), status = 'archived', rev = rev + 1, updated_at = now() WHERE tenant_id = \(bind: tenant) AND id = \(bind: id)
            """).run()
        try await AuditLog.record(AuditEvent(action: "dms.document.archived", actor: actor, tenant: tenant, subjectType: "dms.document", subjectID: id.uuidString,
                                             meta: ["asn": .number(asn)], requestID: requestID), on: s)
        return asn
    }

    static func archive(_ id: UUID, tenant: UUID, actor: UUID, requestID: String, on db: any Database) async throws -> DMSDocumentOut {
        try await dmsTransaction(db) { _, s in
            try await assignASN(id, tenant: tenant, actor: actor, requestID: requestID, on: s)
            guard let out = try await load(id, tenant: tenant, on: s) else { throw DMSError.notFound }
            return out
        }
    }

    // MARK: Ändern

    static func patch(_ id: UUID, tenant: UUID, actor: UUID, requestID: String, body: DMSDocumentPatch, ifMatch: Int?, on db: any Database) async throws -> DMSDocumentOut {
        // Eingaben vor der Transaktion prüfen, die nur ohne Datenbank prüfbar sind
        let present = body.present
        let title: String? = present.contains("title") ? try DMSError.title(body.title) : nil
        let docDate: String? = present.contains("doc_date") ? try body.doc_date.map { try DMSError.date($0, "doc_date") } : nil
        let own = try DMSCorrections.Change(body)
        return try await dmsTransaction(db) { tx, s in
            // The folder before the document, the same order as deleting a folder.
            if let folder = body.folder_id { try await DMSFolders.requireTarget(folder, tenant: tenant, on: s) }
            guard let row = try await s.raw("SELECT rev, trashed_at FROM dms_documents WHERE tenant_id = \(bind: tenant) AND id = \(bind: id) FOR UPDATE").first()
            else { throw DMSError.notFound }
            if try row.decode(column: "trashed_at", as: Date?.self) != nil { throw DMSError.trashed }
            if let ifMatch, ifMatch != Int(try row.decode(column: "rev", as: Int32.self)) { throw HubError(.preconditionFailed, "precondition_failed") }

            if present.contains("document_type_id"), let t = body.document_type_id { try await requireRef("dms_document_types", t, tenant: tenant, field: "document_type_id", on: s) }
            if present.contains("storage_path_id"), let p = body.storage_path_id { try await requireRef("dms_storage_paths", p, tenant: tenant, field: "storage_path_id", on: s) }
            try await s.raw("""
                UPDATE dms_documents SET
                  title = CASE WHEN \(bind: title != nil) THEN \(bind: title)::text ELSE title END,
                  doc_date = CASE WHEN \(bind: present.contains("doc_date")) THEN \(bind: docDate)::text::date ELSE doc_date END,
                  document_type_id = CASE WHEN \(bind: present.contains("document_type_id")) THEN \(bind: body.document_type_id)::uuid ELSE document_type_id END,
                  storage_path_id = CASE WHEN \(bind: present.contains("storage_path_id")) THEN \(bind: body.storage_path_id)::uuid ELSE storage_path_id END,
                  folder_id = CASE WHEN \(bind: present.contains("folder_id")) THEN \(bind: body.folder_id)::uuid ELSE folder_id END,
                  rev = rev + 1, updated_at = now()
                WHERE tenant_id = \(bind: tenant) AND id = \(bind: id)
                """).run()
            if present.contains("correspondent_id") { try await setCorrespondent(id, to: body.correspondent_id, tenant: tenant, actor: actor, requestID: requestID, db: tx, s: s) }
            if present.contains("tag_ids") { try await setTags(id, to: body.tag_ids ?? [], tenant: tenant, actor: actor, on: s) }
            if let fields = body.fields { try await setFields(id, fields, tenant: tenant, on: s) }
            if let own { try await own.apply(to: id, tenant: tenant, actor: actor, on: s) }

            var meta: [String: AuditValue] = [:]
            for key in present.sorted() { meta[key] = .number(1) }
            try await AuditLog.record(AuditEvent(action: "dms.document.updated", actor: actor, tenant: tenant, subjectType: "dms.document", subjectID: id.uuidString,
                                                 meta: meta, requestID: requestID), on: s)
            guard let out = try await load(id, tenant: tenant, on: s) else { throw DMSError.notFound }
            return out
        }
    }

    private static func setCorrespondent(_ id: UUID, to contact: UUID?, tenant: UUID, actor: UUID, requestID: String, db: any Database, s: any SQLDatabase) async throws {
        if let contact, !(try await ContactService.exists(contact, tenant: tenant, on: s)) { throw DMSError.invalid("correspondent_id", "unknown") }
        let current = try await LinkService.list(tenant: tenant, type: "dms.document", id: id, includeRemoved: false, on: db)
            .filter { $0.from_type == "dms.document" && $0.to_type == "contact" && $0.kind == correspondentKind }
        if let contact, current.count == 1, current[0].to_id == contact { return }
        for link in current { try await LinkService.remove(link.id, tenant: tenant, actor: actor, requestID: requestID, on: db) }
        if let contact {
            _ = try await LinkService.create(tenant: tenant, actor: actor, body: LinkBody(from_type: "dms.document", from_id: id, to_type: "contact", to_id: contact,
                                                                                          kind: correspondentKind, source: "manual"), requestID: requestID, on: db)
        }
    }

    /// Ersetzt die Tag-Zuordnung. Alle Tags müssen zum Mandanten gehören; in einer exklusiven Gruppe höchstens eines.
    private static func setTags(_ id: UUID, to tags: [UUID], tenant: UUID, actor: UUID, on s: any SQLDatabase) async throws {
        let unique = Array(Set(tags))
        var perGroup: [UUID: Int] = [:]
        for t in unique {
            guard let r = try await s.raw("""
                SELECT t.group_id, g.exclusive FROM dms_tags t LEFT JOIN dms_tag_groups g ON g.id = t.group_id AND g.tenant_id = t.tenant_id
                WHERE t.tenant_id = \(bind: tenant) AND t.id = \(bind: t)
                """).first() else { throw DMSError.invalid("tag_ids", "unknown") }
            if let group = try r.decode(column: "group_id", as: UUID?.self), try r.decode(column: "exclusive", as: Bool?.self) == true {
                perGroup[group, default: 0] += 1
                if perGroup[group]! > 1 { throw DMSError.invalid("tag_ids", "exclusive_group") }
            }
        }
        try await s.raw("DELETE FROM dms_document_tags WHERE tenant_id = \(bind: tenant) AND document_id = \(bind: id) AND NOT (tag_id = ANY(\(bind: unique)::uuid[]))").run()
        for t in unique {
            try await s.raw("""
                INSERT INTO dms_document_tags (tenant_id, document_id, tag_id, assigned_by) VALUES (\(bind: tenant), \(bind: id), \(bind: t), \(bind: actor)) ON CONFLICT DO NOTHING
                """).run()
        }
    }

    private static func setFields(_ id: UUID, _ fields: [String: DMSFieldValue?], tenant: UUID, on s: any SQLDatabase) async throws {
        for (code, value) in fields.sorted(by: { $0.key < $1.key }) {
            let path = "fields.\(code)"
            guard let def = try await s.raw("SELECT id, data_type, options::text AS options FROM dms_custom_fields WHERE tenant_id = \(bind: tenant) AND code = \(bind: code)").first()
            else { throw DMSError.invalid(path, "unknown") }
            let fieldID = try def.decode(column: "id", as: UUID.self)
            guard let value else {
                try await s.raw("DELETE FROM dms_document_fields WHERE tenant_id = \(bind: tenant) AND document_id = \(bind: id) AND field_id = \(bind: fieldID)").run()
                continue
            }
            var text: String?, numeric: String?, date: String?, bool: Bool?
            switch (try def.decode(column: "data_type", as: String.self), value) {
            case ("string", .string(let v)) where v.count <= 1000 && !v.isEmpty: text = v
            case ("int", .int(let v)): numeric = String(v)
            case ("decimal", .int(let v)): numeric = String(v)
            case ("decimal", .string(let v)) where v.range(of: "^-?[0-9]{1,15}(\\.[0-9]{1,4})?$", options: .regularExpression) != nil: numeric = v
            case ("date", .string(let v)): date = try DMSError.date(v, path)
            case ("bool", .bool(let v)): bool = v
            case ("select", .string(let v)):
                let options = (try def.decode(column: "options", as: String?.self)).flatMap { $0.data(using: .utf8) }.flatMap { try? JSONDecoder().decode([String].self, from: $0) } ?? []
                guard options.contains(v) else { throw DMSError.invalid(path, "not_an_option") }
                text = v
            case ("contact", .string(let v)):
                guard let c = UUID(uuidString: v), try await ContactService.exists(c, tenant: tenant, on: s) else { throw DMSError.invalid(path, "unknown") }
                text = c.uuidString.lowercased()
            default: throw DMSError.invalid(path, "wrong_type")
            }
            try await s.raw("""
                INSERT INTO dms_document_fields (tenant_id, document_id, field_id, value_text, value_numeric, value_date, value_bool)
                VALUES (\(bind: tenant), \(bind: id), \(bind: fieldID), \(bind: text)::text, \(bind: numeric)::text::numeric, \(bind: date)::text::date, \(bind: bool)::boolean)
                ON CONFLICT (document_id, field_id) DO UPDATE SET value_text = EXCLUDED.value_text, value_numeric = EXCLUDED.value_numeric,
                  value_date = EXCLUDED.value_date, value_bool = EXCLUDED.value_bool
                """).run()
        }
    }

    // MARK: Papierkorb

    static func trash(_ id: UUID, reason: String?, tenant: UUID, actor: UUID, requestID: String, ifMatch: Int? = nil, on db: any Database) async throws -> DMSDocumentOut {
        guard let reason = reason?.trimmingCharacters(in: .whitespacesAndNewlines), !reason.isEmpty else { throw DMSError.invalid("reason", "required") }
        guard reason.count <= 500 else { throw DMSError.invalid("reason", "too_long") }
        return try await dmsTransaction(db) { _, s in
            guard let row = try await s.raw("SELECT rev, trashed_at FROM dms_documents WHERE tenant_id = \(bind: tenant) AND id = \(bind: id) FOR UPDATE").first() else { throw DMSError.notFound }
            if try row.decode(column: "trashed_at", as: Date?.self) != nil { throw DMSError.trashed }
            if let ifMatch, ifMatch != Int(try row.decode(column: "rev", as: Int32.self)) { throw HubError(.preconditionFailed, "precondition_failed") }
            if try await DMSRecordFiling.record(of: id, tenant: tenant, on: s) != nil { throw HubError(.conflict, "document_linked") }
            try await s.raw("""
                UPDATE dms_documents SET trashed_at = now(), trashed_by = \(bind: actor), trash_reason = \(bind: reason), rev = rev + 1, updated_at = now()
                WHERE tenant_id = \(bind: tenant) AND id = \(bind: id)
                """).run()
            try await AuditLog.record(AuditEvent(action: "dms.document.trashed", actor: actor, tenant: tenant, subjectType: "dms.document", subjectID: id.uuidString, requestID: requestID), on: s)
            guard let out = try await load(id, tenant: tenant, on: s) else { throw DMSError.notFound }
            return out
        }
    }

    static func restore(_ id: UUID, tenant: UUID, actor: UUID, requestID: String, on db: any Database) async throws -> DMSDocumentOut {
        try await dmsTransaction(db) { _, s in
            guard let row = try await s.raw("SELECT trashed_at FROM dms_documents WHERE tenant_id = \(bind: tenant) AND id = \(bind: id) FOR UPDATE").first() else { throw DMSError.notFound }
            if try row.decode(column: "trashed_at", as: Date?.self) == nil { throw HubError(.conflict, "conflict", detail: "Das Dokument liegt nicht im Papierkorb.") }
            try await s.raw("""
                UPDATE dms_documents SET trashed_at = NULL, trashed_by = NULL, trash_reason = NULL, rev = rev + 1, updated_at = now()
                WHERE tenant_id = \(bind: tenant) AND id = \(bind: id)
                """).run()
            try await AuditLog.record(AuditEvent(action: "dms.document.restored", actor: actor, tenant: tenant, subjectType: "dms.document", subjectID: id.uuidString, requestID: requestID), on: s)
            guard let out = try await load(id, tenant: tenant, on: s) else { throw DMSError.notFound }
            return out
        }
    }

    // MARK: Datei

    struct StoredFile: Sendable { let sha256: String; let size: Int64; let mime: String; let originalName: String?; let title: String }

    static func file(of id: UUID, role: String, fileID: UUID? = nil, tenant: UUID, on s: any SQLDatabase) async throws -> StoredFile? {
        guard let r = try await s.raw("""
            SELECT f.sha256, f.size_bytes, f.mime, f.original_name, d.title FROM dms_document_files f
            JOIN dms_documents d ON d.id = f.document_id AND d.tenant_id = f.tenant_id
            WHERE f.tenant_id = \(bind: tenant) AND f.document_id = \(bind: id) AND f.role = \(bind: role)
              AND (\(bind: fileID)::uuid IS NULL OR f.id = \(bind: fileID)::uuid) ORDER BY f.created_at, f.id LIMIT 1
            """).first() else { return nil }
        return StoredFile(sha256: try r.decode(column: "sha256", as: String.self), size: try r.decode(column: "size_bytes", as: Int64.self),
                          mime: try r.decode(column: "mime", as: String.self), originalName: try r.decode(column: "original_name", as: String?.self),
                          title: try r.decode(column: "title", as: String.self))
    }
}
