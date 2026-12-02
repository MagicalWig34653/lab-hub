import Vapor
import Fluent
import SQLKit
import HubCore

enum InvoiceImportWrite {
    private struct Receipt: Encodable {
        @InvoiceImportUUID var run_id: UUID
        @InvoiceImportUUID var snapshot_id: UUID
        let manifest_sha256: String
        let status = "committed"
        let imported: Int
        let unchanged: Int
        let documents: [InvoiceImportPlan.Document]
        let series_mappings: [InvoiceImportPlan.Series]
        let counters: [InvoiceImportPlan.Counter]
        let attachment_sha256: [String]
        let warnings: [InvoiceImportIssue]
        let devices_confirmed: Int
    }

    static func commit(_ manifest: InvoiceImportManifest, plan: InvoiceImportPlan, actor: UUID, requestID: String,
                       store: InvoiceImportRoutes.Store, on db: any SQLDatabase) async throws -> String {
        let tenant = manifest.tenant
        let mapping = Dictionary(uniqueKeysWithValues: plan.series_mappings.map { ($0.source_id, $0.series_id) })
        let scopes = Dictionary(uniqueKeysWithValues: manifest.series.map { ($0.source_id, InvoiceNumberFormat.Scope(rawValue: $0.scope)!) })
        do {
            for source in manifest.series {
                let series = mapping[source.source_id]!
                let code = InvoiceImportPlan.seriesCode(source.source_id)
                try await db.raw("""
                    INSERT INTO invoice_series (id, tenant_id, code, name, number_format, counter_scope)
                    VALUES (\(bind: series), \(bind: tenant), \(bind: code), \(bind: source.name), \(bind: source.number_format), \(bind: source.scope))
                    ON CONFLICT (tenant_id, id) DO NOTHING
                    """).run()
                try await db.raw("""
                    INSERT INTO invoice_sync_series (tenant_id, source_id, series_id)
                    VALUES (\(bind: tenant), \(bind: source.source_id), \(bind: series))
                    ON CONFLICT (tenant_id, source_id) DO NOTHING
                    """).run()
            }

            var counters = [InvoiceImportPlan.Counter]()
            let service = CounterService(db, auditHook: AuditLogCounterHook())
            for counter in plan.counter_plan {
                let key = InvoiceImportPlan.counterKey(series: counter.series_id, period: counter.period, scope: scopes[counter.source_id]!)
                let value = try await service.ensureAtLeast(tenant: tenant, key: key, value: Int64(counter.source_minimum)!,
                                                            reason: "invoice-sync", on: db)
                guard String(value) == counter.new_value else { throw HubError(.conflict, "sync_recheck_required") }
                counters.append(counter)
            }

            let newDocuments = zip(manifest.documents, plan.documents).filter { $0.1.status == "new" }.map { $0.0 }
            let files = try await registerFiles(newDocuments, tenant: tenant, run: plan.run_id, store: store, on: db)
            var types = [String: UUID]()
            var outcomes = [InvoiceImportPlan.Document]()
            for (document, outcome) in zip(manifest.documents, plan.documents) {
                guard outcome.status == "new" else {
                    outcomes.append(outcome)
                    continue
                }
                let fields = document.fields
                let type: UUID
                if let cached = types[fields.kind] { type = cached }
                else {
                    type = try await documentType(fields.kind, tenant: tenant, on: db)
                    types[fields.kind] = type
                }
                let series = fields.series_source_id.flatMap { mapping[$0] }
                let id = try await insert(document, tenant: tenant, type: type, series: series, files: files, on: db)
                outcomes.append(.init(origin_ref: fields.origin_ref, document_id: id.uuidString.lowercased(), status: "new"))
            }
            try await AuditLog.record(AuditEvent(action: "invoice.sync.committed", actor: actor, tenant: tenant, subjectType: "invoice.sync",
                                                subjectID: plan.run_id.uuidString, meta: ["created": .number(Int64(plan.new)),
                                                                                       "unchanged": .number(Int64(plan.unchanged))],
                                                requestID: requestID), on: db)
            return try InvoiceImportRoutes.encode(Receipt(run_id: plan.run_id, snapshot_id: manifest.snapshot, manifest_sha256: manifest.checksum,
                                                          imported: plan.new, unchanged: plan.unchanged, documents: outcomes,
                                                          series_mappings: plan.series_mappings, counters: counters,
                                                          attachment_sha256: manifest.blobs.keys.sorted(),
                                                          warnings: plan.issues.filter { $0.severity == "warning" },
                                                          devices_confirmed: plan.devices_confirmed ?? 0))
        } catch let error as any DatabaseError where error.isConstraintFailure {
            throw HubError(.conflict, "sync_recheck_required")
        }
    }

    private static func documentType(_ kind: String, tenant: UUID, on db: any SQLDatabase) async throws -> UUID {
        if let row = try await db.raw("""
            SELECT id FROM invoice_document_types WHERE tenant_id = \(bind: tenant) AND kind = \(bind: kind) AND active
            ORDER BY created_at, id LIMIT 1 FOR SHARE
            """).first() { return try row.decode(column: "id", as: UUID.self) }
        let id = UUID()
        let suffix = id.uuidString.lowercased().prefix(24).replacingOccurrences(of: "-", with: "")
        let labels = ["quote": "Angebot", "order_confirmation": "Auftragsbestätigung", "delivery_note": "Lieferschein",
                      "invoice": "Rechnung", "credit_note": "Gutschrift"]
        let name = "Import: \(labels[kind]!) (\(suffix))"
        try await db.raw("""
            INSERT INTO invoice_document_types (id, tenant_id, code, name, kind)
            VALUES (\(bind: id), \(bind: tenant), \(bind: "legacy_" + suffix), \(bind: name), \(bind: kind))
            """).run()
        return id
    }

    private static func registerFiles(_ documents: [InvoiceImportManifest.Document], tenant: UUID, run: UUID,
                                      store: InvoiceImportRoutes.Store, on db: any SQLDatabase) async throws -> [String: UUID] {
        let attachments = Dictionary(grouping: documents.flatMap { $0.fields.attachments }, by: \.sha256)
        guard !attachments.isEmpty else { return [:] }
        let objectStore = try store(db)
        let records = FileRecordService(db)
        var files = [String: UUID]()
        for hash in attachments.keys.sorted() {
            let descriptors = attachments[hash]!
            let descriptor = descriptors.first(where: \.isPDF) ?? descriptors[0]
            guard let row = try await db.raw("""
                SELECT data FROM invoice_sync_blobs WHERE tenant_id = \(bind: tenant) AND run_id = \(bind: run) AND sha256 = \(bind: hash)
                """).first() else { throw HubError(.conflict, "sync_recheck_required") }
            let bytes = try row.decode(column: "data", as: Data.self)
            let stream = ByteStream { continuation in
                continuation.yield(ByteBuffer(data: bytes))
                continuation.finish()
            }
            try await FileRecordService.lockBlob(tenant: tenant, sha256: hash, on: db)
            let object = try await objectStore.put(tenant: tenant, stream: stream, expectedSHA256: hash)
            files[hash] = try await records.register(object, backend: objectStore.kind, contentType: descriptor.media_type)
        }
        return files
    }

    private static func insert(_ document: InvoiceImportManifest.Document, tenant: UUID, type: UUID, series: UUID?,
                               files: [String: UUID], on db: any SQLDatabase) async throws -> UUID {
        let id = UUID()
        let json = document.json
        let fields = document.fields
        // Build children while the new row is a draft. The existing immutability triggers
        // protect it as soon as the historical state is set, before this transaction becomes visible.
        try await db.raw("""
            INSERT INTO invoice_documents (id, tenant_id, document_type_id, series_id, kind, issue_date, due_date, delivery_date,
              currency, price_mode, rounding_mode, discount_percent, discount_amount, header_text, footer_text, note,
              net_total, tax_total, gross_total, discount_total, tax_regime, sender, recipient, created_at, updated_at)
            SELECT \(bind: id), \(bind: tenant), \(bind: type), \(bind: series), j->>'kind', (j->>'issue_date')::date,
              (j->>'due_date')::date, (j->>'delivery_date')::date, j->>'currency', j->>'price_mode', j->>'rounding_mode',
              (j->>'discount_percent')::numeric, (j->>'discount_amount')::numeric, j->>'header_text', j->>'footer_text', j->>'note',
              (j#>>'{totals,net}')::numeric, (j#>>'{totals,tax}')::numeric, (j#>>'{totals,gross}')::numeric, (j#>>'{totals,discount}')::numeric,
              j->>'tax_regime', j->'sender', j->'recipient', (j->>'created_at')::timestamptz, (j->>'updated_at')::timestamptz
            FROM (SELECT \(bind: json)::jsonb AS j) input
            """).run()
        try await db.raw("""
            INSERT INTO invoice_lines (tenant_id, document_id, position, kind, description, unit, quantity, second_quantity,
                                       unit_price, tax_rate, discount_kind, discount_value)
            SELECT \(bind: tenant), \(bind: id), p, j->>'kind', j->>'description', j->>'unit', (j->>'quantity')::numeric,
                   (j->>'second_quantity')::numeric, (j->>'unit_price')::numeric, (j->>'tax_rate')::numeric,
                   j#>>'{discount,kind}', (j#>>'{discount,value}')::numeric
            FROM jsonb_array_elements(\(bind: json)::jsonb->'lines') WITH ORDINALITY AS lines(j, p)
            """).run()
        try await db.raw("""
            INSERT INTO invoice_charges (tenant_id, document_id, position, description, amount, tax_rate)
            SELECT \(bind: tenant), \(bind: id), p, j->>'description', (j->>'amount')::numeric, (j->>'tax_rate')::numeric
            FROM jsonb_array_elements(\(bind: json)::jsonb->'charges') WITH ORDINALITY AS charges(j, p)
            """).run()
        try await db.raw("""
            INSERT INTO invoice_tax_totals (tenant_id, document_id, rate, net, tax, gross)
            SELECT \(bind: tenant), \(bind: id), (j->>'rate')::numeric, (j->>'net')::numeric, (j->>'tax')::numeric, (j->>'gross')::numeric
            FROM jsonb_array_elements(\(bind: json)::jsonb#>'{totals,by_rate}') AS rates(j)
            """).run()
        for (i, attachment) in fields.attachments.enumerated() {
            try await db.raw("""
                INSERT INTO invoice_sync_attachments (tenant_id, document_id, position, file_id, role, filename, media_type)
                VALUES (\(bind: tenant), \(bind: id), \(bind: i + 1), \(bind: files[attachment.sha256]!), \(bind: attachment.role),
                        \(bind: attachment.filename), \(bind: attachment.media_type))
                """).run()
        }
        if fields.historical {
            try await db.raw("""
                UPDATE invoice_documents SET status = \(bind: fields.status), number = \(bind: fields.number),
                  counter_value = \(bind: fields.counter_value)::bigint, finalized_at = \(bind: fields.finalized_at)::timestamptz,
                  content_hash = \(bind: document.fingerprint)
                WHERE tenant_id = \(bind: tenant) AND id = \(bind: id)
                """).run()
        }
        try await db.raw("""
            INSERT INTO invoice_sync_documents (tenant_id, origin_ref, document_id, fingerprint, historical)
            VALUES (\(bind: tenant), \(bind: fields.origin_ref), \(bind: id), \(bind: document.fingerprint), \(bind: fields.historical))
            """).run()
        return id
    }

    struct OriginalPDF {
        let sha: String
        let size: Int64
        let number: String?
    }

    static func originalPDF(document: UUID, tenant: UUID, on db: any SQLDatabase) async throws -> OriginalPDF? {
        guard let row = try await db.raw("""
            SELECT d.number, f.sha256, f.size_bytes FROM invoice_sync_attachments a
            JOIN files f ON f.tenant_id = a.tenant_id AND f.id = a.file_id
            JOIN invoice_documents d ON d.tenant_id = a.tenant_id AND d.id = a.document_id
            WHERE a.tenant_id = \(bind: tenant) AND a.document_id = \(bind: document) AND a.role = 'final_pdf'
            """).first() else { return nil }
        return try OriginalPDF(sha: row.decode(column: "sha256", as: String.self), size: row.decode(column: "size_bytes", as: Int64.self),
                               number: row.decode(column: "number", as: String?.self))
    }

    static func importedHistorical(document: UUID, tenant: UUID, on db: any SQLDatabase) async throws -> Bool {
        try await db.raw("SELECT 1 FROM invoice_sync_documents WHERE tenant_id = \(bind: tenant) AND document_id = \(bind: document) AND historical").first() != nil
    }
}
