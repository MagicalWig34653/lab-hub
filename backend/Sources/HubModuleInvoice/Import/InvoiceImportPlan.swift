import Vapor
import SQLKit
import HubCore

@propertyWrapper
struct InvoiceImportUUID: Codable, Equatable, Sendable {
    var wrappedValue: UUID

    init(wrappedValue: UUID) { self.wrappedValue = wrappedValue }

    init(from decoder: any Decoder) throws {
        wrappedValue = try decoder.singleValueContainer().decode(UUID.self)
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(wrappedValue.uuidString.lowercased())
    }
}

struct InvoiceImportIssue: Codable, Equatable, Sendable {
    let severity: String
    let code: String
    var origin_ref: String? = nil
    var field: String? = nil
    var stored: InvoiceImportManifest.Fields.Totals? = nil
    var calculated: InvoiceImportManifest.Fields.Totals? = nil
}

struct InvoiceImportPlan: Codable, Equatable, Sendable {
    struct Series: Codable, Equatable, Sendable {
        @InvoiceImportUUID var source_id: UUID
        @InvoiceImportUUID var series_id: UUID
    }

    struct Document: Codable, Equatable, Sendable {
        let origin_ref: String
        let document_id: String?
        let status: String
    }

    struct Counter: Codable, Equatable, Sendable {
        @InvoiceImportUUID var source_id: UUID
        @InvoiceImportUUID var series_id: UUID
        let period: String
        let hub_value: String
        let source_minimum: String
        let new_value: String
    }

    @InvoiceImportUUID var run_id: UUID
    @InvoiceImportUUID var snapshot_id: UUID
    let manifest_sha256: String
    let expires_at: String
    let can_commit: Bool
    let new: Int
    let unchanged: Int
    let blocked: Int
    let documents: [Document]
    let series_mappings: [Series]
    let counter_plan: [Counter]
    let missing_blobs: [String]
    let issues: [InvoiceImportIssue]
    /// WP-R4: Gerätebestätigungen des Laufs. Optional nur, damit vor der Migration gespeicherte Berichte noch lesbar sind; neue Berichte setzen beides immer.
    var devices: [InvoiceSyncDevices.Device]? = nil
    var devices_confirmed: Int? = nil
    var report_sha256: String? = nil

    static func build(_ manifest: InvoiceImportManifest, run: UUID, expiry: String, devicesRequired: Bool = false, on db: any SQLDatabase) async throws -> Self {
        let tenant = manifest.tenant
        var issues = [InvoiceImportIssue]()
        var mappings = [UUID: UUID]()
        var mapped = Set<UUID>()
        var sources = [UUID: InvoiceNumberFormat.Scope]()
        var formats = [UUID: InvoiceNumberFormat]()
        // Finalize formats numbers with the tenant abbreviation; the same value tells which historic numbers the hub could produce again.
        let abbreviation = try await db.raw("SELECT abbreviation FROM invoice_settings WHERE tenant_id = \(bind: tenant)").first()
            .flatMap { try $0.decode(column: "abbreviation", as: String?.self) }
        var floors = [UUID: [String: Int64]]()

        for series in manifest.series {
            let sourceID = series.source_id
            guard let format = try? InvoiceNumberFormat.parse(series.number_format),
                  format.scope.rawValue == series.scope, series.name.unicodeScalars.count <= 100,
                  series.number_format.unicodeScalars.count <= 100,
                  let id = try await seriesID(series, tenant: tenant, on: db),
                  mapped.insert(id).inserted else {
                issues.append(.init(severity: "blocking", code: "series_conflict", field: "series.\(sourceID.uuidString.lowercased())"))
                continue
            }
            mappings[sourceID] = id
            sources[sourceID] = format.scope
            formats[sourceID] = format
            floors[sourceID] = Dictionary(uniqueKeysWithValues: series.counters.map { ($0.period, Int64($0.last_value)!) })
        }

        // Numbers claimed by different documents in the same manifest are conflicts even on an empty hub.
        let numbered = Dictionary(grouping: manifest.documents.compactMap { doc -> (NumberKey, String)? in
            guard let source = doc.fields.series_source_id, let number = doc.fields.number else { return nil }
            return (NumberKey(series: source, number: number), doc.fields.origin_ref)
        }, by: { $0.0 })
        var outcomes = [Document]()
        for doc in manifest.documents {
            let fields = doc.fields
            let origin = fields.origin_ref
            let source = fields.series_source_id
            let hubSeries = source.flatMap { mappings[$0] }
            var conflict: String?
            var documentID: UUID?
            if let source, hubSeries == nil {
                conflict = "series_conflict"
            } else if let source, let hubSeries, let number = fields.number {
                if numbered[NumberKey(series: source, number: number), default: []].count > 1 {
                    conflict = "number_conflict"
                } else if try await db.raw("""
                    SELECT 1 FROM invoice_documents d LEFT JOIN invoice_sync_documents x
                      ON x.tenant_id = d.tenant_id AND x.document_id = d.id
                    WHERE d.tenant_id = \(bind: tenant) AND d.series_id = \(bind: hubSeries) AND d.number = \(bind: number)
                      AND x.origin_ref IS DISTINCT FROM \(bind: origin)
                    """).first() != nil {
                    conflict = "number_conflict"
                }
                let period = period(for: fields.issue_date, scope: sources[source]!)
                let value = max(Int64(fields.counter_value!)!, formats[source]?.counter(in: number, abbreviation: abbreviation) ?? 0)
                floors[source, default: [:]][period] = max(floors[source]?[period] ?? 0, value)
            }
            if let prior = try await db.raw("""
                SELECT fingerprint, document_id FROM invoice_sync_documents
                WHERE tenant_id = \(bind: tenant) AND origin_ref = \(bind: origin) FOR SHARE
                """).first() {
                documentID = try prior.decode(column: "document_id", as: UUID?.self)
                if try prior.decode(column: "fingerprint", as: String.self) != doc.fingerprint { conflict = "source_changed" }
                if documentID == nil { conflict = "document_removed" }
            }
            let calculated = fields.computedTotals()
            if calculated.values != fields.totals.values {
                issues.append(.init(severity: "warning", code: "totals_mismatch", origin_ref: origin, field: "totals",
                                    stored: fields.totals, calculated: calculated))
            }
            if fields.historical && !fields.attachments.contains(where: \.isPDF) {
                issues.append(.init(severity: "warning", code: "original_pdf_missing", origin_ref: origin, field: "attachments"))
            }
            if let conflict { issues.append(.init(severity: "blocking", code: conflict, origin_ref: origin)) }
            outcomes.append(.init(origin_ref: origin, document_id: documentID?.uuidString.lowercased(),
                                  status: conflict == nil ? (documentID == nil ? "new" : "unchanged") : "blocked"))
        }

        let seriesMappings = manifest.series.compactMap { series in
            mappings[series.source_id].map { Series(source_id: series.source_id, series_id: $0) }
        }
        var counters = [Counter]()
        for mapping in seriesMappings {
            let source = mapping.source_id
            for period in (floors[source] ?? [:]).keys.sorted() {
                let key = counterKey(series: mapping.series_id, period: period, scope: sources[source]!)
                let minimum = floors[source]![period]!
                let current = try await db.raw("SELECT value FROM counters WHERE tenant_id = \(bind: tenant) AND key = \(bind: key.rawValue)")
                    .first()?.decode(column: "value", as: Int64.self) ?? 0
                counters.append(.init(source_id: source, series_id: mapping.series_id, period: period,
                                      hub_value: String(current), source_minimum: String(minimum), new_value: String(max(current, minimum))))
            }
        }
        let staged = try await db.raw("SELECT sha256 FROM invoice_sync_blobs WHERE tenant_id = \(bind: tenant) AND run_id = \(bind: run)").all()
        let received = Set(try staged.map { try $0.decode(column: "sha256", as: String.self) })
        let required = Set(zip(manifest.documents, outcomes).flatMap { doc, outcome in
            outcome.status == "new" ? doc.fields.attachments.map(\.sha256) : []
        })
        let missing = required.subtracting(received).sorted()
        let devices = try await InvoiceSyncDevices.load(manifest, run: run, on: db)
        let evaluation = InvoiceSyncDevices.evaluate(devices, required: devicesRequired)
        issues.append(contentsOf: evaluation.issues)
        return .init(run_id: run, snapshot_id: manifest.snapshot, manifest_sha256: manifest.checksum, expires_at: expiry,
                     can_commit: missing.isEmpty && !issues.contains { $0.severity == "blocking" },
                     new: outcomes.filter { $0.status == "new" }.count, unchanged: outcomes.filter { $0.status == "unchanged" }.count,
                     blocked: outcomes.filter { $0.status == "blocked" }.count, documents: outcomes,
                     series_mappings: seriesMappings, counter_plan: counters, missing_blobs: missing, issues: issues,
                     devices: devices, devices_confirmed: evaluation.confirmed)
    }

    private struct NumberKey: Hashable { let series: UUID, number: String }

    private static func seriesID(_ series: InvoiceImportManifest.Series, tenant: UUID, on db: any SQLDatabase) async throws -> UUID? {
        let source = series.source_id
        let existing = try await db.raw("""
            SELECT s.id, s.number_format, s.counter_scope
            FROM invoice_sync_series x JOIN invoice_series s ON s.tenant_id = x.tenant_id AND s.id = x.series_id
            WHERE x.tenant_id = \(bind: tenant) AND x.source_id = \(bind: source) FOR SHARE OF s
            """).first()
        if let existing { return try compatible(existing, series) }

        let candidates = try await db.raw("""
            SELECT s.id, s.number_format, s.counter_scope FROM invoice_series s
            WHERE s.tenant_id = \(bind: tenant) AND s.name = \(bind: series.name)
              AND NOT EXISTS (SELECT 1 FROM invoice_sync_series x WHERE x.tenant_id = s.tenant_id AND x.series_id = s.id)
            ORDER BY s.id LIMIT 2 FOR SHARE OF s
            """).all()
        if candidates.count > 1 { return nil }
        if let candidate = candidates.first { return try compatible(candidate, series) }
        let code = seriesCode(source)
        guard try await db.raw("SELECT 1 FROM invoice_series WHERE tenant_id = \(bind: tenant) AND code = \(bind: code)").first() == nil else {
            return nil
        }
        return suggestedID(tenant: tenant, source: source)
    }

    static func seriesCode(_ source: UUID) -> String {
        "legacy_" + source.uuidString.lowercased().replacingOccurrences(of: "-", with: "")
    }

    private static func compatible(_ row: any SQLRow, _ source: InvoiceImportManifest.Series) throws -> UUID? {
        guard try row.decode(column: "number_format", as: String.self) == source.number_format,
              try row.decode(column: "counter_scope", as: String.self) == source.scope else { return nil }
        return try row.decode(column: "id", as: UUID.self)
    }

    private static func suggestedID(tenant: UUID, source: UUID) -> UUID {
        let hash = InvoiceValidation.sha256([Data("invoice-sync:\(tenant):\(source)".utf8)])
        // Split into typed steps: as one literal the Linux compiler gives up type-checking it (CI, Swift 6 on Linux).
        let variant: String = "8" + String(hash.dropFirst(13).prefix(3))
        let clock: String = "8" + String(hash.dropFirst(17).prefix(3))
        let parts: [String] = [String(hash.prefix(8)), String(hash.dropFirst(8).prefix(4)), variant, clock, String(hash.dropFirst(20).prefix(12))]
        return UUID(uuidString: parts.joined(separator: "-"))!
    }

    private static func period(for date: String, scope: InvoiceNumberFormat.Scope) -> String {
        switch scope {
        case .continuous: "all"
        case .perYear: String(date.prefix(4))
        case .perMonth: String(date.prefix(7))
        }
    }

    static func counterKey(series: UUID, period: String, scope: InvoiceNumberFormat.Scope) -> CounterKey {
        InvoiceNumbering.counterKey(series: series, scope: scope, year: Int(period.prefix(4)) ?? 0, month: Int(period.suffix(2)) ?? 0)
    }
}
