import Vapor
import Fluent
import SQLKit
import HubCore

// WP-R5: E-Rechnung im Render-Job und beim Abruf. Das XML entsteht nur im ersten Rendern eines finalen Belegs (zusammen mit dem PDF) und wird
// danach nie neu erzeugt (F-37). `GET documents/{id}/e-invoice?format=facturx|xrechnung` (Recht invoice.document.read) liefert genau die
// gespeicherten Bytes. Codes (409) wie beim PDF, dazu `xml_unavailable` mit den Gründen als Feldfehlern.

extension InvoiceEInvoiceReference {
    /// The finalized invoice a credit note was made from, `nil` for every other document.
    static func corrected(by document: UUID, tenant: UUID, on s: any SQLDatabase) async throws -> InvoiceEInvoiceReference? {
        try await s.raw("""
            SELECT d.number, d.issue_date::text AS issued FROM invoice_document_links l JOIN invoice_documents d ON d.id = l.from_document_id AND d.tenant_id = l.tenant_id
            WHERE l.tenant_id = \(bind: tenant) AND l.to_document_id = \(bind: document) AND l.kind = 'credit_note' AND d.number IS NOT NULL
            """).first().map { InvoiceEInvoiceReference(number: try $0.decode(column: "number", as: String.self), issueDate: try $0.decode(column: "issued", as: String.self)) }
    }
}

/// Ergebnis eines Profils vor dem Speichern.
struct InvoiceEInvoiceBuilt: Sendable {
    let profile: InvoiceEInvoiceProfile
    let outcome: InvoiceEInvoiceOutcome

    /// Für beide Profile aus den eingefrorenen Daten. Andere Belegarten als Rechnung und Gutschrift haben keine E-Rechnung (leer).
    static func all(documentJSON: Data, kind: String, document: UUID, tenant: UUID, on s: any SQLDatabase) async throws -> [InvoiceEInvoiceBuilt] {
        guard kind == "invoice" || kind == "credit_note" else { return [] }
        let preceding = kind == "credit_note" ? try await InvoiceEInvoiceReference.corrected(by: document, tenant: tenant, on: s) : nil
        // Steuerkategorien (F-40): Standardrichtlinie `.current`; 0 % in der Regelbesteuerung bleibt offen
        return InvoiceEInvoiceProfile.allCases.map { InvoiceEInvoiceBuilt(profile: $0, outcome: InvoiceEInvoice.build(documentJSON, profile: $0, preceding: preceding)) }
    }

    /// Schreibt die Zeile in der Transaktion des Render-Jobs; `stored` ist die vorab abgelegte XML-Datei (nil ohne XML).
    func insert(stored: StoredObject?, backend: ObjectStoreKind, document: UUID, tenant: UUID, store: any ObjectStore, on tx: any SQLDatabase) async throws {
        var file: UUID?
        if let stored {
            try await FileRecordService.lockBlob(tenant: tenant, sha256: stored.key.sha256, on: tx)
            guard try await store.exists(stored.key) else { throw InvoiceRenderJobError.blobMissing }
            file = try await FileRecordService(tx).register(stored, backend: backend, contentType: InvoiceEInvoiceRoutes.contentType)
        }
        let issues = String(decoding: try JSONEncoder().encode(outcome.issues), as: UTF8.self)
        try await tx.raw("""
            INSERT INTO invoice_einvoices (tenant_id, document_id, profile, file_id, xml_sha256, issues, generator_version)
            VALUES (\(bind: tenant), \(bind: document), \(bind: profile.rawValue), \(bind: file), \(bind: stored?.key.sha256), \(bind: issues)::text::jsonb,
              \(bind: InvoiceEInvoice.generatorVersion))
            """).run()
    }
}

enum InvoiceEInvoiceRoutes {
    static let contentType = "application/xml"
    private static let formats: [String: InvoiceEInvoiceProfile] = ["facturx": .en16931, "xrechnung": .xrechnung]

    static func unavailable(_ issues: [InvoiceEInvoiceIssue]) -> HubError {
        HubError(.conflict, "xml_unavailable", errors: issues.map { FieldError(field: $0.field, code: $0.code) })
    }

    static func download(_ req: Request, store: @Sendable (any SQLDatabase) throws -> any ObjectStore) async throws -> Response {
        let tenant = try req.requireTenant().tenantID, s = try sql(req.db)
        let file = try await stored(try InvoiceValidation.id(req), format: req.query["format"] ?? "facturx", tenant: tenant, on: s)
        return try await InvoiceRenderRoutes.stored(req, tenant: tenant, sha256: file.sha, size: file.size, contentType: contentType,
                                                    disposition: "attachment; filename=\"\(file.name)\"", store: try store(s))
    }

    /// The stored XML of a final document; 409 while the PDF is being made, and with the reasons when there is none.
    static func stored(_ id: UUID, format: String, tenant: UUID, on s: any SQLDatabase) async throws -> (sha: String, size: Int64, name: String) {
        let number = try await InvoiceRenderRoutes.finalDocument(id, tenant: tenant, lock: false, on: s)
        guard let profile = formats[format] else { throw InvoiceError.invalid("format") }
        let kind = try await s.raw("SELECT kind FROM invoice_documents WHERE tenant_id = \(bind: tenant) AND id = \(bind: id)").first()?.decode(column: "kind", as: String.self)
        guard kind == "invoice" || kind == "credit_note" else { throw unavailable([.init(field: "kind", code: "not_supported")]) }
        try await InvoiceRenderRoutes.requireRendered(id, tenant: tenant, on: s)
        guard let row = try await s.raw("""
            SELECT e.xml_sha256, e.issues::text AS issues, f.size_bytes FROM invoice_einvoices e LEFT JOIN files f ON f.id = e.file_id
            WHERE e.tenant_id = \(bind: tenant) AND e.document_id = \(bind: id) AND e.profile = \(bind: profile.rawValue)
            """).first() else { throw unavailable([.init(field: "document", code: "rendered_without_einvoice")]) }
        guard let sha = try row.decode(column: "xml_sha256", as: String?.self), let size = try row.decode(column: "size_bytes", as: Int64?.self) else {
            throw unavailable(try JSONDecoder().decode([InvoiceEInvoiceIssue].self, from: Data(try row.decode(column: "issues", as: String.self).utf8)))
        }
        let name = profile == .en16931 ? FacturXMetadata.fileName : InvoiceRenderRoutes.safeName(number) + "-xrechnung.xml"
        return (sha, size, name)
    }
}
