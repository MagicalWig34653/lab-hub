import Vapor
import Fluent
import SQLKit
import HubCore

enum InvoiceImportRoutes {
    typealias Store = @Sendable (any SQLDatabase) throws -> any ObjectStore

    struct Run: Sendable {
        let id: UUID
        let sha: String
        let manifest: String?
        let report: String?
        let receipt: String?
        let expires: String
        let expired: Bool

        init(_ row: any SQLRow) throws {
            id = try row.decode(column: "id", as: UUID.self)
            sha = try row.decode(column: "manifest_sha256", as: String.self)
            manifest = try row.decode(column: "manifest", as: String?.self)
            report = try row.decode(column: "report", as: String?.self)
            receipt = try row.decode(column: "receipt", as: String?.self)
            expires = try row.decode(column: "expires", as: String.self)
            expired = try row.decode(column: "expired", as: Bool.self)
        }

        func pendingManifest() throws -> InvoiceImportManifest {
            guard receipt == nil else { throw HubError(.conflict, "sync_committed") }
            guard !expired, let manifest else { throw HubError(.gone, "sync_expired") }
            return try InvoiceImportManifest(Data(manifest.utf8))
        }

        func response() throws -> String {
            if let receipt { return receipt }
            guard !expired, let report else { throw HubError(.gone, "sync_expired") }
            return report
        }
    }

    struct Access: Sendable {
        let tenant: UUID
        let device: UUID
        let actor: UUID

        init(_ req: Request) throws {
            tenant = try req.requireTenant().tenantID
            actor = try req.requireAuth().user.id
            guard let context = req.storage[DeviceTokenKey.self] else { throw HubError(.forbidden, "sync_device_required") }
            device = context.id
        }

        func recheck(on db: any SQLDatabase) async throws {
            // Serialize commits with finalization and changes to the tenant's module switch.
            try await InvoiceNumbering.lockTenant(tenant, on: db)
            guard try await db.raw("""
                SELECT 1 FROM device_tokens d
                JOIN memberships m ON m.tenant_id = d.tenant_id AND m.user_id = d.user_id
                JOIN users u ON u.id = d.user_id
                JOIN tenant_modules tm ON tm.tenant_id = d.tenant_id AND tm.module_key = d.module
                WHERE d.id = \(bind: device) AND d.tenant_id = \(bind: tenant) AND d.user_id = \(bind: actor)
                  AND d.module = 'invoice' AND d.revoked_at IS NULL AND d.expires_at > clock_timestamp()
                  AND u.disabled_at IS NULL AND m.role IN ('owner', 'accountant') AND tm.enabled
                  AND NOT EXISTS (SELECT 1 FROM installation_modules im WHERE im.module_key = d.module AND NOT im.enabled)
                FOR SHARE OF d, m, u, tm
                """).first() != nil else { throw HubError(.forbidden, "forbidden") }
        }
    }

    static func versions(_ req: Request) throws -> Response {
        _ = try Access(req)
        return try jsonResponse(["protocols": [InvoiceImportManifest.version]])
    }

    static func preview(_ req: Request, devicesRequired: Bool = false) async throws -> Response {
        let access = try Access(req)
        guard req.headers.contentType?.type == "application", req.headers.contentType?.subType == "json" else {
            throw HubError(.unsupportedMediaType, "unsupported_media_type")
        }
        guard let buffer = req.body.data else { throw InvoiceError.invalid("body") }
        let manifest = try InvoiceImportManifest(Data(buffer: buffer))
        guard manifest.tenant == access.tenant else { throw InvoiceError.notFound }
        return try await invoiceTransaction(req.db) { db in
            try await access.recheck(on: db)
            let tenant = access.tenant
            if let existing = try await find(tenant, id: manifest.snapshot, bySnapshot: true, lock: true, on: db) {
                guard existing.sha == manifest.checksum else { throw HubError(.conflict, "sync_snapshot_changed") }
                if let receipt = existing.receipt { return invoiceJSONResponse(receipt, status: .ok) }
                if existing.expired {
                    try await removeStaging(tenant, run: existing.id, on: db)
                    try await db.raw("""
                        UPDATE invoice_sync_runs SET manifest = \(bind: manifest.raw), report = NULL, expires_at = now() + interval '24 hours'
                        WHERE tenant_id = \(bind: tenant) AND id = \(bind: existing.id)
                        """).run()
                }
                let run = try await requireRun(tenant, id: existing.id, on: db)
                return try await refresh(run, manifest: manifest, status: .ok, devicesRequired: devicesRequired, on: db)
            }
            guard let row = try await db.raw("""
                INSERT INTO invoice_sync_runs (tenant_id, snapshot_id, manifest_sha256, manifest)
                VALUES (\(bind: tenant), \(bind: manifest.snapshot), \(bind: manifest.checksum), \(bind: manifest.raw))
                RETURNING \(Self.runColumns)
                """).first() else { throw HubError(.internalServerError, "internal_error") }
            return try await refresh(Run(row), manifest: manifest, status: .created, devicesRequired: devicesRequired, on: db)
        }
    }

    static func status(_ req: Request, bySnapshot: Bool = false) async throws -> Response {
        let access = try Access(req)
        let id = try InvoiceValidation.id(req)
        guard let run = try await find(access.tenant, id: id, bySnapshot: bySnapshot, on: try sql(req.db)) else { throw InvoiceError.notFound }
        return try invoiceJSONResponse(run.response(), status: .ok)
    }

    static func inspect(_ req: Request, devicesRequired: Bool = false) async throws -> Response {
        let access = try Access(req)
        let id = try InvoiceValidation.id(req)
        return try await invoiceTransaction(req.db) { db in
            try await access.recheck(on: db)
            let run = try await requireRun(access.tenant, id: id, lock: true, on: db)
            if let receipt = run.receipt { return invoiceJSONResponse(receipt, status: .ok) }
            return try await refresh(run, manifest: run.pendingManifest(), status: .ok, devicesRequired: devicesRequired, on: db)
        }
    }

    static func upload(_ req: Request) async throws -> Response {
        let access = try Access(req)
        let id = try InvoiceValidation.id(req)
        guard let sha = req.parameters.get("sha256"), ObjectKey.isValidHash(sha) else { throw InvoiceError.notFound }
        guard req.headers.contentType == .binary, let buffer = req.body.data else { throw HubError(.unsupportedMediaType, "unsupported_media_type") }
        let data = Data(buffer: buffer)
        return try await invoiceTransaction(req.db) { db in
            try await access.recheck(on: db)
            let run = try await requireRun(access.tenant, id: id, lock: true, on: db)
            let manifest = try run.pendingManifest()
            guard let expected = manifest.blobs[sha] else { throw InvoiceError.notFound }
            guard data.count == expected.size, InvoiceValidation.sha256([data]) == sha else {
                throw InvoiceError.invalid("blob", "checksum_or_size_mismatch")
            }
            if expected.pdf, !isPDF(data) { throw InvoiceError.invalid("blob", "invalid_pdf") }
            try await db.raw("""
                INSERT INTO invoice_sync_blobs (tenant_id, run_id, sha256, data)
                VALUES (\(bind: access.tenant), \(bind: id), \(bind: sha), \(bind: data)) ON CONFLICT DO NOTHING
                """).run()
            return Response(status: .noContent)
        }
    }

    static func commit(_ req: Request, devicesRequired: Bool = false, store: @escaping Store) async throws -> Response {
        let access = try Access(req)
        let id = try InvoiceValidation.id(req)
        let requestID = req.requestId
        guard let key = req.headers.first(name: IdempotencyMiddleware.header), !key.isEmpty, key.utf8.count <= 255 else {
            throw HubError(.badRequest, "idempotency_key_required")
        }
        let input = try InvoiceValidation.body(req)
        guard !input.keys.contains(where: { !["manifest_sha256", "report_sha256"].contains($0) }),
              case .string(let sha) = input["manifest_sha256"], ObjectKey.isValidHash(sha),
              case .string(let reportSHA) = input["report_sha256"], ObjectKey.isValidHash(reportSHA) else {
            throw InvoiceError.invalid("body")
        }
        return try await InvoiceIdempotency.run(req, tenant: access.tenant, status: .ok) { db in
            try await access.recheck(on: db)
            let run = try await requireRun(access.tenant, id: id, lock: true, on: db)
            guard run.sha == sha else { throw HubError(.conflict, "sync_snapshot_changed") }
            if let receipt = run.receipt { return receipt }
            let manifest = try run.pendingManifest()
            let plan = try await plan(run, manifest: manifest, devicesRequired: devicesRequired, on: db)
            guard plan.report_sha256 == reportSHA,
                  let saved = run.report, try decodePlan(saved).report_sha256 == reportSHA else {
                throw HubError(.conflict, "sync_recheck_required")
            }
            guard plan.can_commit else { throw HubError(.conflict, "sync_blocked") }
            let receipt = try await InvoiceImportWrite.commit(manifest, plan: plan, actor: access.actor, requestID: requestID, store: store, on: db)
            try await db.raw("""
                UPDATE invoice_sync_runs SET manifest = NULL, report = NULL, receipt = \(bind: receipt)
                WHERE tenant_id = \(bind: access.tenant) AND id = \(bind: id)
                """).run()
            try await removeStaging(access.tenant, run: id, on: db)
            return receipt
        }
    }

    private static let runColumns: SQLQueryString = """
        id, manifest_sha256, manifest, report, receipt, expires_at <= clock_timestamp() AS expired,
        to_char(expires_at AT TIME ZONE 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US"Z"') AS expires
        """

    private static func find(_ tenant: UUID, id: UUID, bySnapshot: Bool, lock: Bool = false, on db: any SQLDatabase) async throws -> Run? {
        let key = bySnapshot ? SQLIdentifier("snapshot_id") : SQLIdentifier("id")
        let lockClause: SQLQueryString = lock ? "FOR UPDATE" : ""
        return try await db.raw("""
            SELECT \(Self.runColumns) FROM invoice_sync_runs WHERE tenant_id = \(bind: tenant) AND \(key) = \(bind: id) \(lockClause)
            """).first().map(Run.init)
    }

    static func requireRun(_ tenant: UUID, id: UUID, lock: Bool = false, on db: any SQLDatabase) async throws -> Run {
        guard let run = try await find(tenant, id: id, bySnapshot: false, lock: lock, on: db) else { throw InvoiceError.notFound }
        return run
    }

    private static func refresh(_ run: Run, manifest: InvoiceImportManifest, status: HTTPStatus, devicesRequired: Bool, on db: any SQLDatabase) async throws -> Response {
        let report = try encode(await plan(run, manifest: manifest, devicesRequired: devicesRequired, on: db))
        try await db.raw("UPDATE invoice_sync_runs SET report = \(bind: report) WHERE tenant_id = \(bind: manifest.tenant) AND id = \(bind: run.id)").run()
        return invoiceJSONResponse(report, status: status)
    }

    private static func plan(_ run: Run, manifest: InvoiceImportManifest, devicesRequired: Bool, on db: any SQLDatabase) async throws -> InvoiceImportPlan {
        var result = try await InvoiceImportPlan.build(manifest, run: run.id, expiry: run.expires, devicesRequired: devicesRequired, on: db)
        result.report_sha256 = InvoiceValidation.sha256([Data(try encode(result).utf8)])
        return result
    }

    static func encode(_ value: some Encodable) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try encoder.encode(value), as: UTF8.self)
    }

    private static func decodePlan(_ value: String) throws -> InvoiceImportPlan {
        try JSONDecoder().decode(InvoiceImportPlan.self, from: Data(value.utf8))
    }

    /// Staging eines Laufs entfernen: Blobs und Gerätebestätigungen (verfallen mit dem Lauf).
    private static func removeStaging(_ tenant: UUID, run: UUID, on db: any SQLDatabase) async throws {
        try await db.raw("DELETE FROM invoice_sync_blobs WHERE tenant_id = \(bind: tenant) AND run_id = \(bind: run)").run()
        try await db.raw("DELETE FROM invoice_sync_devices WHERE tenant_id = \(bind: tenant) AND run_id = \(bind: run)").run()
    }

    static func sweepExpired(on db: any SQLDatabase) async throws {
        try await db.raw("""
            WITH expired AS (
              SELECT tenant_id, id FROM invoice_sync_runs
              WHERE manifest IS NOT NULL AND expires_at <= now()
              ORDER BY expires_at LIMIT 32 FOR UPDATE SKIP LOCKED
            ), removed AS (
              DELETE FROM invoice_sync_blobs b USING expired e WHERE b.tenant_id = e.tenant_id AND b.run_id = e.id
            ), removed_devices AS (
              DELETE FROM invoice_sync_devices d USING expired e WHERE d.tenant_id = e.tenant_id AND d.run_id = e.id
            )
            UPDATE invoice_sync_runs r SET manifest = NULL, report = NULL FROM expired e
            WHERE r.tenant_id = e.tenant_id AND r.id = e.id
            """).run()
    }

    private static func isPDF(_ data: Data) -> Bool {
        guard let header = String(data: Data(data.prefix(8)), encoding: .ascii),
              header.range(of: "^%PDF-[12]\\.[0-9]$", options: .regularExpression) != nil else { return false }
        let trailer = String(decoding: data.suffix(2048), as: UTF8.self)
        guard let marker = trailer.range(of: "startxref[ \\t\\r\\n]+[0-9]+[ \\t\\r\\n]+%%EOF[ \\t\\r\\n]*\\z", options: .regularExpression),
              let offsetText = trailer[marker].split(whereSeparator: \.isWhitespace).dropFirst().first,
              let offset = Int(offsetText), offset >= 8, offset < data.count else { return false }
        let xref = String(decoding: data.dropFirst(offset).prefix(64), as: UTF8.self)
        let tokens = xref.split(whereSeparator: \.isWhitespace)
        if tokens.first == "xref" { return true }
        guard tokens.count >= 3, Int(tokens[0]) != nil, Int(tokens[1]) != nil else { return false }
        let objectToken = tokens[2]
        return objectToken == "obj" || objectToken.hasPrefix("obj<<") || objectToken.hasPrefix("obj%")
    }
}
