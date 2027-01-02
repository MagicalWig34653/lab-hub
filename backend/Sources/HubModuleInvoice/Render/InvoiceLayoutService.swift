import Vapor
import Fluent
import SQLKit
import HubCore

// Imported (positional) layouts: import, export, logo, fonts, default for invoices, rename, delete, preview with invented data. Every function takes a
// `Caller` and returns finished JSON, so the routes and the MCP tools (`InvoiceLayoutMCP`) are thin adapters over the same code.
// Permissions are checked by the caller's route or tool; every query is filtered by tenant.

struct InvoiceLayoutService: Sendable {
    struct Caller: Sendable { let tenant: UUID; let user: UUID; let requestID: String; let db: any Database }

    let store: @Sendable (any SQLDatabase) throws -> any ObjectStore

    private static func audit(_ c: Caller, _ action: String, type: String = "invoice.layout", _ id: String, _ meta: [String: Int] = [:], on s: any SQLDatabase) async throws {
        try await AuditLog.record(AuditEvent(action: "invoice.layout." + action, actor: c.user, tenant: c.tenant, subjectType: type, subjectID: id, meta: meta.mapValues { .number(Int64($0)) },
                                             requestID: c.requestID), on: s)
    }

    // MARK: Pictures and fonts in the object store

    /// Bytes first, then the `files` row and the row of the layout module in one transaction under the blob lock (as for documents and logos).
    private func put(_ data: Data, _ c: Caller) async throws -> StoredObject {
        try await store(try sql(c.db)).put(tenant: c.tenant, stream: InvoiceRenderJob.byteStream(data), expectedSHA256: nil)
    }

    private func register(_ stored: StoredObject, contentType: String, _ c: Caller, on s: any SQLDatabase) async throws -> UUID {
        try await FileRecordService.lockBlob(tenant: c.tenant, sha256: stored.key.sha256, on: s)
        let txStore = try store(s)
        guard try await txStore.exists(stored.key) else { throw HubError(.internalServerError, "internal_error") }
        return try await FileRecordService(s).register(stored, backend: txStore.kind, contentType: contentType)
    }

    private func register(_ picture: InvoicePositionalLayout.Picture, _ stored: StoredObject, _ c: Caller, on s: any SQLDatabase) async throws {
        let file = try await register(stored, contentType: picture.contentType, c, on: s)
        if try await s.raw("""
            INSERT INTO invoice_layout_assets (tenant_id, sha256, file_id, content_type, width, height, size_bytes, print_svg)
            VALUES (\(bind: c.tenant), \(bind: stored.key.sha256), \(bind: file), \(bind: picture.contentType), \(bind: picture.info.width), \(bind: picture.info.height), \(bind: Int64(picture.data.count)), \(bind: picture.svg))
            ON CONFLICT (tenant_id, sha256) DO UPDATE SET print_svg = EXCLUDED.print_svg WHERE invoice_layout_assets.print_svg IS NULL AND EXCLUDED.print_svg IS NOT NULL RETURNING id
            """).first() != nil {
            try await Self.audit(c, "logo_uploaded", type: "invoice.layout_asset", stored.key.sha256, ["bytes": picture.data.count], on: s)
        }
    }

    func uploadPicture(_ data: Data, contentType: String, _ c: Caller) async throws -> String {
        guard data.count <= InvoiceLogo.maxBytes else { throw HubError(.payloadTooLarge, "payload_too_large") }
        let picture = InvoiceLogo.vectorTypes.contains(contentType) ? try await vector(data, contentType: contentType, c)
            : InvoicePositionalLayout.Picture(contentType: contentType, data: data, info: try InvoiceLogo.inspect(data, contentType: contentType))
        let info = picture.info, stored = try await put(data, c)
        try await invoiceTransaction(c.db) { s in try await register(picture, stored, c, on: s) }
        return try InvoiceLayouts.json(["sha256": stored.key.sha256, "content_type": contentType, "width": info.width, "height": info.height, "size": data.count])
    }

    /// An SVG is read here first, so most refusals need no worker; what remains is checked and printed once there.
    private func vector(_ data: Data, contentType: String, _ c: Caller) async throws -> InvoicePositionalLayout.Picture {
        guard InvoiceLogo.detect([UInt8](data.prefix(1024))) == contentType else { throw InvoiceError.invalid("logo", "type_mismatch") }
        if contentType == "image/svg+xml" { _ = try InvoiceVectorLogo.check(data) }
        let checked = try await InvoiceVectorLogoJob.ask(data, contentType: contentType, tenant: c.tenant, on: c.db)
        // The size says only what shape it has; the columns are made for pixels
        let scale = min(1, Double(InvoiceLogo.maxPixels) / max(checked.width, checked.height))
        func whole(_ v: Double) -> Int { max(1, Int((v * scale).rounded())) }
        return .init(contentType: contentType, data: data, info: .init(contentType: contentType, width: whole(checked.width), height: whole(checked.height)), svg: checked.svg)
    }

    private static func fontJSON(_ r: any SQLRow) throws -> [String: Any] {
        ["sha256": try r.decode(column: "sha256", as: String.self), "label": try r.decode(column: "label", as: String.self), "size": try r.decode(column: "size_bytes", as: Int64.self)]
    }

    func uploadFont(_ data: Data, _ c: Caller) async throws -> String {
        guard data.count <= InvoiceLayoutFont.maxBytes else { throw HubError(.payloadTooLarge, "payload_too_large") }
        let font = try InvoiceLayoutFont(checking: data)
        let stored = try await put(data, c)
        return try await invoiceTransaction(c.db) { s in
            try await s.raw("SELECT pg_advisory_xact_lock(hashtextextended(\(bind: "invoice-layout-fonts:" + c.tenant.uuidString), 0))").run()
            let others = try await s.raw("SELECT count(*)::int AS n FROM invoice_layout_fonts WHERE tenant_id = \(bind: c.tenant) AND sha256 <> \(bind: stored.key.sha256)").first()?.decode(column: "n", as: Int.self) ?? 0
            guard others < InvoiceLayoutFont.maxPerTenant else { throw InvoiceError.invalid("font", "too_many") }
            let file = try await register(stored, contentType: font.contentType, c, on: s)
            if try await s.raw("""
                INSERT INTO invoice_layout_fonts (tenant_id, sha256, file_id, label, content_type, size_bytes)
                VALUES (\(bind: c.tenant), \(bind: stored.key.sha256), \(bind: file), \(bind: font.label), \(bind: font.contentType), \(bind: Int64(data.count)))
                ON CONFLICT (tenant_id, sha256) DO NOTHING RETURNING id
                """).first() != nil {
                try await Self.audit(c, "font_uploaded", type: "invoice.layout_font", stored.key.sha256, ["bytes": data.count], on: s)
            }
            guard let row = try await s.raw("SELECT sha256, label, size_bytes FROM invoice_layout_fonts WHERE tenant_id = \(bind: c.tenant) AND sha256 = \(bind: stored.key.sha256)").first()
            else { throw InvoiceError.notFound }
            return try InvoiceLayouts.json(try Self.fontJSON(row))
        }
    }

    func listFonts(_ c: Caller) async throws -> String {
        let rows = try await sql(c.db).raw("SELECT sha256, label, size_bytes FROM invoice_layout_fonts WHERE tenant_id = \(bind: c.tenant) ORDER BY lower(label), sha256").all()
        return try InvoiceLayouts.json(["items": try rows.map(Self.fontJSON)])
    }

    /// Removes the file for good (a font may have to go for licence reasons). Refused while a layout, or a finished invoice without its PDF, still needs it.
    func deleteFont(_ sha256: String, _ c: Caller) async throws {
        try await invoiceTransaction(c.db) { s in
            guard let row = try await s.raw("SELECT file_id FROM invoice_layout_fonts WHERE tenant_id = \(bind: c.tenant) AND sha256 = \(bind: sha256) FOR UPDATE").first() else { throw InvoiceError.notFound }
            let use = try InvoiceLayouts.json([["sha256": sha256]])
            let used = try await s.raw("""
                SELECT 1 AS x FROM invoice_layouts l
                JOIN LATERAL (SELECT params FROM invoice_layout_versions v WHERE v.layout_id = l.id AND v.tenant_id = l.tenant_id ORDER BY v.version DESC LIMIT 1) v ON true
                WHERE l.tenant_id = \(bind: c.tenant) AND l.archived_at IS NULL AND NOT l.is_standard AND v.params -> 'fonts' @> \(bind: use)::text::jsonb
                UNION ALL
                SELECT 1 FROM invoice_documents d JOIN invoice_layout_versions v ON v.id = d.layout_version_id AND v.tenant_id = d.tenant_id
                WHERE d.tenant_id = \(bind: c.tenant) AND d.status = 'final' AND v.params -> 'fonts' @> \(bind: use)::text::jsonb
                  AND NOT EXISTS (SELECT 1 FROM invoice_render_states r WHERE r.tenant_id = d.tenant_id AND r.document_id = d.id)
                LIMIT 1
                """).first() != nil
            guard !used else { throw InvoiceError.inUse }
            let file = try row.decode(column: "file_id", as: UUID.self)
            try await FileRecordService.lockBlob(tenant: c.tenant, sha256: sha256, on: s)
            try await s.raw("DELETE FROM invoice_layout_fonts WHERE tenant_id = \(bind: c.tenant) AND sha256 = \(bind: sha256)").run()
            try await Self.audit(c, "font_deleted", type: "invoice.layout_font", sha256, on: s)
            // The same bytes may belong to another module (a document in the archive): then its foreign key keeps the row and the bytes
            try await s.raw("SAVEPOINT layout_font_file").run()
            do {
                try await s.raw("DELETE FROM files WHERE tenant_id = \(bind: c.tenant) AND id = \(bind: file)").run()
                try await s.raw("RELEASE SAVEPOINT layout_font_file").run()
            } catch let e as any DatabaseError where e.isConstraintFailure {
                try await s.raw("ROLLBACK TO SAVEPOINT layout_font_file").run()
                return
            }
            try await store(s).delete(try ObjectKey(tenantID: c.tenant, sha256: sha256))
        }
    }

    private func bytes(_ sha256: String, _ c: Caller) async throws -> Data {
        var out = Data()
        for try await chunk in try await store(try sql(c.db)).get(try ObjectKey(tenantID: c.tenant, sha256: sha256)) { out.append(contentsOf: chunk.readableBytesView) }
        return out
    }

    // MARK: Import and export

    /// Always a new layout; a name already in use gets „(2)“.
    func importFile(_ data: Data, _ c: Caller) async throws -> String {
        var imported = try InvoicePositionalLayout.read(file: data)
        var stored: [(InvoicePositionalLayout.Picture, StoredObject)] = []
        for picture in imported.pictures { stored.append((picture, try await put(picture.data, c))) }
        // A vector picture the hub cannot print leaves its place empty, and the layout says so (`warnings`)
        for (sha, picture) in imported.vectors {
            do { stored.append((try await vector(picture.data, contentType: picture.contentType, c), try await put(picture.data, c))) }
            catch let e as HubError where e.code == "validation_failed" { imported.layout = try imported.layout.withoutPicture(sha) }
        }
        let layout = imported.layout, wanted = imported.name
        let pictures = stored
        return try await invoiceTransaction(c.db) { s in
            for (picture, object) in pictures.sorted(by: { $0.1.key.sha256 < $1.1.key.sha256 }) { try await register(picture, object, c, on: s) }
            try await s.raw("SELECT pg_advisory_xact_lock(hashtextextended(\(bind: "invoice-layout-names:" + c.tenant.uuidString), 0))").run()
            let name = try await freeName(imported.name, c, on: s)
            guard let row = try await s.raw("INSERT INTO invoice_layouts (tenant_id, name) VALUES (\(bind: c.tenant), \(bind: name)) RETURNING id").first() else { throw InvoiceError.notFound }
            let id = try row.decode(column: "id", as: UUID.self)
            try await s.raw("""
                INSERT INTO invoice_layout_versions (tenant_id, layout_id, version, params, created_by) VALUES (\(bind: c.tenant), \(bind: id), 1, \(bind: layout.canonicalJSON)::jsonb, \(bind: c.user))
                """).run()
            try await Self.audit(c, "imported", id.uuidString, ["bytes": data.count, "pictures": pictures.count], on: s)
            return try await InvoiceLayouts.fetch(id, tenant: c.tenant, on: s)
        }
    }

    /// A name not used yet: „Name“, „Name (2)“, … Call inside the transaction that creates the layout.
    private func freeName(_ wanted: String, _ c: Caller, on s: any SQLDatabase) async throws -> String {
        let taken = Set(try await s.raw("SELECT lower(name) AS n FROM invoice_layouts WHERE tenant_id = \(bind: c.tenant) AND archived_at IS NULL AND NOT is_standard").all().map { try $0.decode(column: "n", as: String.self) })
        var name = wanted, n = 2
        while taken.contains(name.lowercased()) { name = "\(wanted.prefix(94)) (\(n))"; n += 1 }
        return name
    }

    // MARK: Duplicate

    /// A copy of the newest version for documents of `kind`. The original and finished documents stay as they are; the copy is not assigned.
    /// `adjustments` names every title rewritten and every text that the copy no longer prints.
    func duplicate(_ id: UUID, kind: String, name wanted: String?, _ c: Caller) async throws -> String {
        guard let kindTitle = InvoiceRenderData.titles[kind]?.0 else { throw InvoiceError.invalid("document_kind") }
        return try await invoiceTransaction(c.db) { s in
            guard let source = try await s.raw("SELECT name FROM invoice_layouts WHERE tenant_id = \(bind: c.tenant) AND id = \(bind: id) AND archived_at IS NULL AND NOT is_standard FOR SHARE").first(),
                  let stored = try await s.raw("SELECT params::text AS params FROM invoice_layout_versions WHERE tenant_id = \(bind: c.tenant) AND layout_id = \(bind: id) ORDER BY version DESC LIMIT 1")
                      .first()?.decode(column: "params", as: String.self) else { throw InvoiceError.notFound }
            let canonical: String, adjustments: [InvoiceLayoutAdjustment]
            if InvoicePositionalLayout.schemaNumber(stored) == InvoicePositionalLayout.schema {
                let adapted = try InvoicePositionalLayout.fromStored(stored).adapted(to: kind)
                (canonical, adjustments) = (adapted.layout.canonicalJSON, adapted.adjustments)
            } else {
                var params = try InvoiceLayoutParams.fromStored(stored)
                var removed: [InvoiceLayoutAdjustment] = []
                if let text = params.headerText, !InvoiceLayoutKind.fits(text, kind) { params.headerText = nil; removed.append(.init(element: "header", action: "removed", text: text)) }
                if let text = params.footerText, !InvoiceLayoutKind.fits(text, kind) { params.footerText = nil; removed.append(.init(element: "footer", action: "removed", text: text)) }
                (canonical, adjustments) = (params.canonicalJSON, removed)
            }
            try await s.raw("SELECT pg_advisory_xact_lock(hashtextextended(\(bind: "invoice-layout-names:" + c.tenant.uuidString), 0))").run()
            let suffix = " (\(kindTitle))", original = try source.decode(column: "name", as: String.self)
            let name = try await freeName(wanted ?? String(original.prefix(100 - suffix.count)) + suffix, c, on: s)
            guard let copy = try await s.raw("INSERT INTO invoice_layouts (tenant_id, name) VALUES (\(bind: c.tenant), \(bind: name)) RETURNING id").first()?.decode(column: "id", as: UUID.self)
            else { throw InvoiceError.notFound }
            try await s.raw("""
                INSERT INTO invoice_layout_versions (tenant_id, layout_id, version, params, created_by) VALUES (\(bind: c.tenant), \(bind: copy), 1, \(bind: canonical)::jsonb, \(bind: c.user))
                """).run()
            try await Self.audit(c, "duplicated", copy.uuidString, ["adjustments": adjustments.count], on: s)
            var out = try JSONSerialization.jsonObject(with: Data(try await InvoiceLayouts.fetch(copy, tenant: c.tenant, on: s).utf8)) as? [String: Any] ?? [:]
            out["adjustments"] = adjustments.map { ["element": $0.element, "action": $0.action, "text": $0.text] }
            return try InvoiceLayouts.json(out)
        }
    }

    /// The layout as `.taxlayout` file. Layouts made of parameters only (schema 1) have no file form: 409 `layout_not_exportable`.
    func export(_ id: UUID, _ c: Caller) async throws -> (name: String, file: Data) {
        guard let row = try await sql(c.db).raw("""
            SELECT l.name, v.params::text AS params FROM invoice_layouts l JOIN invoice_layout_versions v ON v.layout_id = l.id AND v.tenant_id = l.tenant_id
            WHERE l.tenant_id = \(bind: c.tenant) AND l.id = \(bind: id) AND l.archived_at IS NULL AND NOT l.is_standard ORDER BY v.version DESC LIMIT 1
            """).first() else { throw InvoiceError.notFound }
        let params = try row.decode(column: "params", as: String.self), name = try row.decode(column: "name", as: String.self)
        guard InvoicePositionalLayout.schemaNumber(params) == InvoicePositionalLayout.schema else { throw HubError(.conflict, "layout_not_exportable") }
        let layout = try InvoicePositionalLayout.fromStored(params)
        var pictures: [String: Data] = [:]
        for sha in layout.pictureHashes { pictures[sha] = try await bytes(sha, c) }
        return (name, try layout.file(name: name, pictures: pictures))
    }

    // MARK: Change, default, delete

    enum Change<T: Sendable>: Sendable { case keep, set(T?) }
    struct FontChange: Sendable { let use: InvoicePositionalLayout.FontUse; let sha256: String? }

    /// Renames in place; logo and fonts make a new version, so finished invoices keep the look they had.
    func update(_ id: UUID, name: String?, logo: Change<String> = .keep, fonts: [FontChange] = [], _ c: Caller) async throws -> String {
        try await invoiceTransaction(c.db) { s in
            guard try await s.raw("SELECT 1 AS x FROM invoice_layouts WHERE tenant_id = \(bind: c.tenant) AND id = \(bind: id) AND archived_at IS NULL AND NOT is_standard FOR UPDATE").first() != nil else { throw InvoiceError.notFound }
            if let name {
                try await s.raw("UPDATE invoice_layouts SET name = \(bind: name), updated_at = now() WHERE tenant_id = \(bind: c.tenant) AND id = \(bind: id)").run()
                try await Self.audit(c, "renamed", id.uuidString, on: s)
            }
            var changesLook = !fonts.isEmpty
            if case .set = logo { changesLook = true }
            guard changesLook else { return try await InvoiceLayouts.fetch(id, tenant: c.tenant, on: s) }

            guard let row = try await s.raw("SELECT version, params::text AS params FROM invoice_layout_versions WHERE tenant_id = \(bind: c.tenant) AND layout_id = \(bind: id) ORDER BY version DESC LIMIT 1").first()
            else { throw InvoiceError.notFound }
            let params = try row.decode(column: "params", as: String.self)
            guard InvoicePositionalLayout.schemaNumber(params) == InvoicePositionalLayout.schema else { throw InvoiceError.invalid("logo_sha256", "not_imported") }
            let before = try InvoicePositionalLayout.fromStored(params)
            var layout = before
            if case .set(let sha) = logo {
                var asset: (sha256: String, contentType: String, size: Int)?
                if let sha {
                    guard let a = try await s.raw("SELECT content_type, size_bytes FROM invoice_layout_assets WHERE tenant_id = \(bind: c.tenant) AND sha256 = \(bind: sha)").first()
                    else { throw InvoiceError.invalid("logo_sha256", "not_found") }
                    asset = (sha, try a.decode(column: "content_type", as: String.self), Int(try a.decode(column: "size_bytes", as: Int64.self)))
                }
                layout = try layout.settingLogo(asset)
            }
            for change in fonts {
                var font: (sha256: String, label: String)?
                if let sha = change.sha256 {
                    // FOR SHARE: the font cannot be deleted between this check and the new version
                    guard let f = try await s.raw("SELECT label FROM invoice_layout_fonts WHERE tenant_id = \(bind: c.tenant) AND sha256 = \(bind: sha) FOR SHARE").first() else { throw InvoiceError.invalid("fonts", "not_found") }
                    font = (sha, try f.decode(column: "label", as: String.self))
                }
                layout = try layout.settingFont(change.use, to: font)
            }
            if layout != before {
                let version = try row.decode(column: "version", as: Int.self) + 1
                try await s.raw("""
                    INSERT INTO invoice_layout_versions (tenant_id, layout_id, version, params, created_by) VALUES (\(bind: c.tenant), \(bind: id), \(bind: version), \(bind: layout.canonicalJSON)::jsonb, \(bind: c.user))
                    """).run()
                try await s.raw("UPDATE invoice_layouts SET updated_at = now() WHERE tenant_id = \(bind: c.tenant) AND id = \(bind: id)").run()
                try await Self.audit(c, "versioned", id.uuidString, ["version": version], on: s)
            }
            return try await InvoiceLayouts.fetch(id, tenant: c.tenant, on: s)
        }
    }

    /// Puts a logo into the standard layout of the tenant (nil takes it out): a new version, so finished documents keep the look they had.
    func setStandardLogo(_ sha: String?, _ c: Caller) async throws -> String {
        try await invoiceTransaction(c.db) { s in
            try await s.raw("SELECT pg_advisory_xact_lock(hashtextextended(\(bind: "invoice-standard-layout:" + c.tenant.uuidString), 0))").run()
            if let sha, try await s.raw("SELECT 1 AS x FROM invoice_layout_assets WHERE tenant_id = \(bind: c.tenant) AND sha256 = \(bind: sha)").first() == nil {
                throw InvoiceError.invalid("logo_sha256", "not_found")
            }
            let newest = try await s.raw("""
                SELECT l.id, v.version, v.params -> 'logo' ->> 'sha256' AS logo FROM invoice_layouts l JOIN invoice_layout_versions v ON v.layout_id = l.id AND v.tenant_id = l.tenant_id
                WHERE l.tenant_id = \(bind: c.tenant) AND l.is_standard ORDER BY v.version DESC LIMIT 1
                """).first()
            guard try newest?.decode(column: "logo", as: String?.self) != sha else { return try await InvoiceLayouts.standard(tenant: c.tenant, on: s) }
            var params = InvoiceLayoutParams()
            params.logo = sha.map { .init(sha256: $0, widthMM: InvoiceLogo.standardWidthMM, align: "left") }
            let found: UUID?
            if let newest { found = try newest.decode(column: "id", as: UUID.self) } else {
                found = try await s.raw("INSERT INTO invoice_layouts (tenant_id, name, is_standard) VALUES (\(bind: c.tenant), 'Standardlayout', true) RETURNING id").first()?.decode(column: "id", as: UUID.self)
            }
            guard let id = found else { throw InvoiceError.notFound }
            let version = (try newest?.decode(column: "version", as: Int.self) ?? 0) + 1
            try await s.raw("""
                INSERT INTO invoice_layout_versions (tenant_id, layout_id, version, params, created_by) VALUES (\(bind: c.tenant), \(bind: id), \(bind: version), \(bind: params.canonicalJSON)::jsonb, \(bind: c.user))
                """).run()
            try await s.raw("UPDATE invoice_layouts SET updated_at = now() WHERE tenant_id = \(bind: c.tenant) AND id = \(bind: id)").run()
            try await Self.audit(c, "versioned", id.uuidString, ["version": version], on: s)
            return try await InvoiceLayouts.standard(tenant: c.tenant, on: s)
        }
    }

    /// Layout for new documents of one kind; nil goes back to the standard layout. A layout chosen for one number series stays in force for that series.
    func setDefault(_ id: UUID?, kind: String = "invoice", _ c: Caller) async throws -> String {
        guard InvoiceLayouts.kinds.contains(kind) else { throw InvoiceError.invalid("document_kind") }
        return try await invoiceTransaction(c.db) { s in
            if let id {
                guard try await s.raw("SELECT 1 AS x FROM invoice_layouts WHERE tenant_id = \(bind: c.tenant) AND id = \(bind: id) AND archived_at IS NULL AND NOT is_standard FOR SHARE").first() != nil
                else { throw InvoiceError.invalid("layout_id", "not_found") }
                if let only = try await InvoiceLayouts.onlyKind(id, tenant: c.tenant, on: s), only != kind { throw InvoiceError.invalid("layout_id", "kind_mismatch") }
                try await s.raw("""
                    INSERT INTO invoice_layout_assignments (tenant_id, document_kind, series_id, layout_id) VALUES (\(bind: c.tenant), \(bind: kind), NULL, \(bind: id))
                    ON CONFLICT (tenant_id, coalesce(document_kind, ''), coalesce(series_id, '00000000-0000-0000-0000-000000000000'::uuid)) DO UPDATE SET layout_id = EXCLUDED.layout_id
                    """).run()
            } else {
                try await s.raw("DELETE FROM invoice_layout_assignments WHERE tenant_id = \(bind: c.tenant) AND document_kind = \(bind: kind) AND series_id IS NULL").run()
            }
            try await Self.audit(c, "assigned", type: "invoice.layout_assignments", c.tenant.uuidString, on: s)
            return try await InvoiceLayouts.assignments(tenant: c.tenant, on: s)
        }
    }

    /// The layout leaves every list and assignment; new invoices fall back to the standard layout. Finished invoices keep their version.
    func delete(_ id: UUID, _ c: Caller) async throws {
        try await invoiceTransaction(c.db) { s in
            guard try await s.raw("UPDATE invoice_layouts SET archived_at = now(), updated_at = now() WHERE tenant_id = \(bind: c.tenant) AND id = \(bind: id) AND archived_at IS NULL AND NOT is_standard RETURNING id").first() != nil
            else { throw InvoiceError.notFound }
            try await s.raw("DELETE FROM invoice_layout_assignments WHERE tenant_id = \(bind: c.tenant) AND layout_id = \(bind: id)").run()
            try await Self.audit(c, "deleted", id.uuidString, on: s)
        }
    }

    // MARK: Preview with invented data

    /// Queues a preview of the newest version: the tenant's own letterhead, everything else invented.
    func preview(_ id: UUID, _ c: Caller) async throws -> String {
        try await invoiceTransaction(c.db) { s in
            guard try await s.raw("SELECT 1 AS x FROM invoice_layouts WHERE tenant_id = \(bind: c.tenant) AND id = \(bind: id) AND archived_at IS NULL AND NOT is_standard").first() != nil,
                  let version = try await InvoiceLayouts.latestVersion(layout: id, tenant: c.tenant, on: s) else { throw InvoiceError.notFound }
            return try await sample(version: version, kind: try await InvoiceLayouts.onlyKind(id, tenant: c.tenant, on: s) ?? "invoice", c, on: s)
        }
    }

    /// The same for the standard layout, with the logo of the tenant if there is one.
    func previewStandard(_ c: Caller) async throws -> String {
        try await invoiceTransaction(c.db) { s in try await sample(version: try await InvoiceLayouts.standardVersion(tenant: c.tenant, on: s), c, on: s) }
    }

    private func sample(version: UUID?, kind: String = "invoice", _ c: Caller, on s: any SQLDatabase) async throws -> String {
        let sender = try await InvoiceDocuments.senderJSON(tenant: c.tenant, on: s)?.json
        return try await InvoicePreviewJob.enqueue(input: InvoiceLayoutSample.document(sender: sender, kind: kind), document: nil, version: version, tenant: c.tenant, actor: c.user, on: s)
    }
}

/// Invented invoice for layout previews: long enough for a second page, with headings, a note and a long description.
enum InvoiceLayoutSample {
    static let sender = """
        {"sender_name":"Atelier Muster","sender_addition":"Gestaltung und Druck","street":"Beispielweg 12","postal_code":"12345","city":"Musterstadt","country":"DE","tax_number":"12/345/67890",
        "email":"post@muster.example","phone":"0123 456 78 90","mobile":"0170 123 45 67","website":"www.muster.example","bank_name":"Musterbank","iban":"DE02120300000000202051"}
        """

    static func document(sender own: String?, kind: String = "invoice") throws -> String {
        let today = ISO8601DateFormatter.string(from: Date(), timeZone: .gmt, formatOptions: [.withFullDate])
        let due = ISO8601DateFormatter.string(from: Date().addingTimeInterval(14 * 86400), timeZone: .gmt, formatOptions: [.withFullDate])
        func item(_ text: String, _ quantity: String, _ unit: String, _ price: String) -> [String: Any] {
            ["kind": "item", "description": text, "quantity": quantity, "unit": unit, "unit_price": price, "tax_rate": "19.0000"]
        }
        let lines: [[String: Any]] = [
            ["kind": "heading", "description": "HAUPTPROJEKT"],
            item("PLAKATE FÜR DIE SOMMERAUSSTELLUNG: Entwurf + Reinzeichnung + Druckdaten\nDrei Entwürfe in zwei Formaten,\nAbstimmung am Bildschirm und auf Papier,\neine Korrekturschleife,\nÜbergabe als druckfertige Dateien\nmit Beschnitt und eingebetteten Schriften.", "1", "Stk.", "460.0000"),
            item("PFLEGE der Internetseite\nwww.ausstellung.example\nNeue Termine eintragen, alte Einträge\nins Archiv verschieben, Bilder zuschneiden.\nBerechnet wird je angefangene Einheit.", "4", "Std.", "40.0000"),
            ["kind": "heading", "description": "NEBENPROJEKT Fachtagung"],
            item("PROGRAMMHEFT\n24 Seiten im Format A5,\nBildbearbeitung für zwölf Fotos,\nTexte aus der gelieferten Datei setzen.", "1", "Stk.", "380.0000"),
            item("SCHILDER für den Eingangsbereich\nSechs Schilder im Format A3,\ngedruckt und auf Karton aufgezogen.", "6", "Stk.", "18.5000")]
        let object: [String: Any] = [
            "kind": kind, "status": "preview", "number": "2031-007", "issue_date": today, "delivery_date": today, "due_date": due, "finalized_at": today + "T09:00:00Z", "currency": "EUR", "price_mode": "net",
            "header_text": "Guten Tag Frau Beispiel,\nwir berechnen Ihnen wie folgt:",
            "footer_text": "Bitte prüfen Sie alle Angaben und melden Sie Abweichungen innerhalb einer Woche.\n\nVielen Dank und freundliche Grüße",
            "net_total": "1111.00", "gross_total": "1322.09", "discount_total": "0.00", "rounding_mode": "halfAwayFromZero", "tax_regime": "standard", "lines": lines, "charges": [Any](),
            "tax_totals": [["rate": "19.0000", "net": "1111.00", "tax": "211.09"]],
            "sender": try JSONSerialization.jsonObject(with: Data((own ?? sender).utf8)),
            "recipient": ["company_name": "Kulturverein Beispielhausen", "first_name": "Erika", "last_name": "Beispiel",
                          "address": ["street": "Musterallee 7", "postal_code": "54321", "city": "Beispielhausen", "country": "DE"]]]
        return String(decoding: try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]), as: UTF8.self)
    }
}
