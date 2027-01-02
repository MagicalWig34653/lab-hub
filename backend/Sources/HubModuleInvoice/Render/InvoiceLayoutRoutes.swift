import Vapor
import Fluent
import SQLKit
import HubCore

// WP-R6d: Layouts (versioniert), Logos, Zuordnung je Belegart/Serie, Vorschau eines Entwurfs. Rechte: Layouts lesen `invoice.master.read`, ändern
// `invoice.master.manage` (Layouts sind Stammdaten); Vorschau anfordern `invoice.document.update`, abrufen `invoice.document.read`.
// Jede Abfrage ist mandantengefiltert; fremde oder unbekannte Ids sind 404, fremde Verweise in Eingaben 422 `not_found`.

enum InvoiceLayouts {
    static let kinds = ["quote", "order_confirmation", "delivery_note", "invoice", "credit_note"]

    // MARK: Laden für den Renderer

    /// Eingefrorene Layoutversion eines Belegs (Render-Job); ohne Version das Standardlayout.
    static func frozenLayout(document: UUID, tenant: UUID, store: any ObjectStore, on s: any SQLDatabase) async throws -> InvoiceRenderLayout {
        guard let row = try await s.raw("SELECT layout_version_id FROM invoice_documents WHERE tenant_id = \(bind: tenant) AND id = \(bind: document)").first(),
              let version = try row.decode(column: "layout_version_id", as: UUID?.self) else { return .standard }
        return try await layout(version: version, tenant: tenant, store: store, on: s)
    }

    /// Layout einer Version mit Logo-Bytes aus dem Objektspeicher.
    static func layout(version: UUID, tenant: UUID, store: any ObjectStore, on s: any SQLDatabase) async throws -> InvoiceRenderLayout {
        guard let row = try await s.raw("""
            SELECT v.layout_id, v.version, v.params::text AS params, l.is_standard FROM invoice_layout_versions v JOIN invoice_layouts l ON l.id = v.layout_id AND l.tenant_id = v.tenant_id
            WHERE v.tenant_id = \(bind: tenant) AND v.id = \(bind: version)
            """).first() else { throw PermanentJobError(code: "layout_missing") }
        let stored = try row.decode(column: "params", as: String.self)
        let key = try row.decode(column: "layout_id", as: UUID.self).uuidString.lowercased(), number = try row.decode(column: "version", as: Int.self)
        if InvoicePositionalLayout.schemaNumber(stored) == InvoicePositionalLayout.schema {
            let positional: InvoicePositionalLayout
            do { positional = try InvoicePositionalLayout.fromStored(stored) } catch { throw PermanentJobError(code: "layout_invalid") }
            var out = InvoiceRenderLayout(key: key, version: number, params: nil)
            // An uploaded font may be gone (deleted for licence reasons): the free substitute steps in. A picture never is.
            for asset in try await s.raw("""
                SELECT sha256, content_type, print_svg FROM invoice_layout_assets WHERE tenant_id = \(bind: tenant) AND sha256 = ANY(\(bind: Array(positional.pictureHashes))::text[])
                UNION ALL SELECT sha256, content_type, NULL FROM invoice_layout_fonts WHERE tenant_id = \(bind: tenant) AND sha256 = ANY(\(bind: Array(Set(positional.fonts.map(\.sha256))))::text[])
                """).all() {
                let sha = try asset.decode(column: "sha256", as: String.self)
                out.assets[sha] = try await printable(asset, sha, tenant: tenant, store: store)
            }
            guard positional.pictureHashes.allSatisfy({ out.assets[$0] != nil }) else { throw PermanentJobError(code: "layout_logo_missing") }
            out.positional = positional
            return out
        }
        let params: InvoiceLayoutParams
        do { params = try InvoiceLayoutParams.fromStored(stored) } catch { throw PermanentJobError(code: "layout_invalid") }
        guard let logo = params.logo else { return InvoiceRenderLayout(key: key, version: number, params: params) }
        guard let asset = try await s.raw("SELECT content_type, print_svg FROM invoice_layout_assets WHERE tenant_id = \(bind: tenant) AND sha256 = \(bind: logo.sha256)").first()
        else { throw PermanentJobError(code: "layout_logo_missing") }
        let picture = try await printable(asset, logo.sha256, tenant: tenant, store: store)
        var out = InvoiceRenderLayout(key: key, version: number, params: params, logo: picture.data, logoType: picture.contentType)
        out.logoBeside = try row.decode(column: "is_standard", as: Bool.self)
        return out
    }

    /// What is printed and shown: the checked SVG of a vector logo (`content_type`, `print_svg`), otherwise the stored bytes.
    static func printable(_ row: any SQLRow, _ sha256: String, tenant: UUID, store: any ObjectStore) async throws -> InvoiceRenderLayout.Asset {
        let type = try row.decode(column: "content_type", as: String.self)
        guard InvoiceLogo.vectorTypes.contains(type) else { return .init(contentType: type, data: try await bytes(sha256, tenant: tenant, store: store)) }
        guard let svg = try row.decode(column: "print_svg", as: String?.self) else { throw PermanentJobError(code: "layout_logo_missing") }
        return .init(contentType: "image/svg+xml", data: Data(svg.utf8))
    }

    static func bytes(_ sha256: String, tenant: UUID, store: any ObjectStore) async throws -> Data {
        var out = Data()
        for try await chunk in try await store.get(try ObjectKey(tenantID: tenant, sha256: sha256)) { out.append(contentsOf: chunk.readableBytesView) }
        return out
    }

    /// Version für einen Beleg nach Zuordnung: Belegart und Serie > nur Serie > nur Belegart > Vorgabe; jeweils die neueste Version.
    /// Without one: the standard layout with the logo of the tenant; nil = the built-in standard layout.
    static func resolve(kind: String, series: UUID?, tenant: UUID, on s: any SQLDatabase) async throws -> UUID? {
        let chosen = try await s.raw("""
            SELECT v.id FROM invoice_layout_assignments a
            JOIN LATERAL (SELECT id FROM invoice_layout_versions v WHERE v.tenant_id = a.tenant_id AND v.layout_id = a.layout_id ORDER BY v.version DESC LIMIT 1) v ON true
            WHERE a.tenant_id = \(bind: tenant) AND (a.document_kind IS NULL OR a.document_kind = \(bind: kind)) AND (a.series_id IS NULL OR a.series_id = \(bind: series))
            ORDER BY (a.document_kind IS NOT NULL AND a.series_id IS NOT NULL) DESC, (a.series_id IS NOT NULL) DESC, (a.document_kind IS NOT NULL) DESC LIMIT 1
            """).first()?.decode(column: "id", as: UUID.self)
        if let chosen { return chosen }
        return try await standardVersion(tenant: tenant, on: s)
    }

    /// Newest version of the standard layout of the tenant if it has a logo.
    static func standardVersion(tenant: UUID, on s: any SQLDatabase) async throws -> UUID? {
        guard let newest = try await s.raw("""
            SELECT v.id, (v.params -> 'logo') IS NOT NULL AS has_logo FROM invoice_layout_versions v JOIN invoice_layouts l ON l.id = v.layout_id AND l.tenant_id = v.tenant_id
            WHERE l.tenant_id = \(bind: tenant) AND l.is_standard ORDER BY v.version DESC LIMIT 1
            """).first(), try newest.decode(column: "has_logo", as: Bool.self) else { return nil }
        return try newest.decode(column: "id", as: UUID.self)
    }

    static func latestVersion(layout: UUID, tenant: UUID, on s: any SQLDatabase) async throws -> UUID? {
        try await s.raw("""
            SELECT v.id FROM invoice_layout_versions v JOIN invoice_layouts l ON l.id = v.layout_id AND l.tenant_id = v.tenant_id
            WHERE v.tenant_id = \(bind: tenant) AND v.layout_id = \(bind: layout) AND l.archived_at IS NULL AND NOT l.is_standard ORDER BY v.version DESC LIMIT 1
            """).first()?.decode(column: "id", as: UUID.self)
    }

    static func isPositional(_ layout: UUID, tenant: UUID, on s: any SQLDatabase) async throws -> Bool {
        try await s.raw("SELECT 1 AS x FROM invoice_layout_versions WHERE tenant_id = \(bind: tenant) AND layout_id = \(bind: layout) AND params ->> 'schema' = '2' LIMIT 1").first() != nil
    }

    /// The only document kind a layout may print; nil: every kind (parameter layouts take the title from the document).
    static func onlyKind(_ layout: UUID, tenant: UUID, on s: any SQLDatabase) async throws -> String? {
        guard let stored = try await s.raw("SELECT params::text AS params FROM invoice_layout_versions WHERE tenant_id = \(bind: tenant) AND layout_id = \(bind: layout) ORDER BY version DESC LIMIT 1")
            .first()?.decode(column: "params", as: String.self), InvoicePositionalLayout.schemaNumber(stored) == InvoicePositionalLayout.schema else { return nil }
        return try InvoicePositionalLayout.fromStored(stored).documentKind
    }

    // MARK: Eingabe

    private static func body(_ req: Request) throws -> [String: LayoutJSON] {
        guard let buffer = req.body.data, let value = try? JSONDecoder().decode([String: LayoutJSON].self, from: Data(buffer: buffer)) else { throw InvoiceError.invalid("body", "invalid") }
        return value
    }

    private static func uuid(_ v: LayoutJSON?) -> UUID? { if case .string(let s)? = v { return UUID(uuidString: s) }; return nil }

    /// Parameter prüfen, Logo-Verweis gegen die Logos des Mandanten.
    private static func checkedParams(_ value: LayoutJSON?, tenant: UUID, on s: any SQLDatabase) async throws -> InvoiceLayoutParams {
        guard let value else { throw InvoiceError.invalid("params", "required") }
        let p = try InvoiceLayoutParams.parse(value)
        if let logo = p.logo, try await s.raw("SELECT 1 AS x FROM invoice_layout_assets WHERE tenant_id = \(bind: tenant) AND sha256 = \(bind: logo.sha256)").first() == nil {
            throw InvoiceError.invalid("params.logo.sha256", "not_found")
        }
        return p
    }

    // MARK: Ausgabe

    /// `is_default`: used for new invoices unless their number series has a layout of its own.
    private static let layoutColumns = """
        l.id, l.name, l.created_at, l.updated_at, v.id AS version_id, v.version, v.params::text AS params, v.created_at AS version_created_at,
        coalesce(l.id = (SELECT a.layout_id FROM invoice_layout_assignments a WHERE a.tenant_id = l.tenant_id AND a.series_id IS NULL AND coalesce(a.document_kind, 'invoice') = 'invoice'
                         ORDER BY a.document_kind NULLS LAST LIMIT 1), false) AS is_default
        """
    private static let layoutSelect = """
        SELECT \(layoutColumns)
        FROM invoice_layouts l JOIN invoice_layout_versions v ON v.layout_id = l.id AND v.tenant_id = l.tenant_id
        """


    private static func object(_ r: any SQLRow) throws -> [String: Any] {
        let stored = try r.decode(column: "params", as: String.self)
        let params = InvoicePositionalLayout.schemaNumber(stored) == InvoicePositionalLayout.schema ? try summary(try InvoicePositionalLayout.fromStored(stored))
            : try JSONSerialization.jsonObject(with: Data(stored.utf8))
        return ["id": try r.decode(column: "id", as: UUID.self).uuidString, "name": try r.decode(column: "name", as: String.self), "is_default": try r.decode(column: "is_default", as: Bool.self),
                "version": try r.decode(column: "version", as: Int.self), "version_id": try r.decode(column: "version_id", as: UUID.self).uuidString,
                "params": params, "created_at": iso(try r.decode(column: "created_at", as: Date.self)), "updated_at": iso(try r.decode(column: "updated_at", as: Date.self)),
                "version_created_at": iso(try r.decode(column: "version_created_at", as: Date.self))]
    }

    /// What people and agents need to know about an imported layout; the coordinates themselves come with the export.
    private static func summary(_ layout: InvoicePositionalLayout) throws -> [String: Any] {
        ["schema": InvoicePositionalLayout.schema, "document_kind": layout.documentKind, "hidden": layout.hiddenTexts.map { ["element": $0.element, "text": $0.text] }, "logo_place": layout.hasLogoPlace, "logo_sha256": layout.logo ?? NSNull(),
         "fonts": layout.fontUses.map { use -> [String: Any] in
             let own = layout.font(use), substitute = InvoiceFontSubstitute(for: use.name, area: use.area)
             return ["area": use.area.rawValue, "name": use.name, "substitute": substitute.family, "sha256": own?.sha256 ?? NSNull(), "label": own?.label ?? NSNull()]
         },
         "warnings": layout.warnings.map { w -> [String: Any] in ["code": w.code, "detail": w.detail ?? NSNull()] }]
    }

    static func json(_ o: Any) throws -> String {
        String(decoding: try JSONSerialization.data(withJSONObject: o, options: [.sortedKeys, .withoutEscapingSlashes]), as: UTF8.self)
    }

    /// Layout mit neuester (oder bestimmter) Version; 404 für fremde oder unbekannte Ids.
    static func fetch(_ id: UUID, version: Int? = nil, tenant: UUID, on s: any SQLDatabase) async throws -> String {
        let row: (any SQLRow)?
        if let version {
            row = try await s.raw("\(unsafeRaw: layoutSelect) WHERE l.tenant_id = \(bind: tenant) AND l.id = \(bind: id) AND l.archived_at IS NULL AND NOT l.is_standard AND v.version = \(bind: version)").first()
        } else {
            row = try await s.raw("\(unsafeRaw: layoutSelect) WHERE l.tenant_id = \(bind: tenant) AND l.id = \(bind: id) AND l.archived_at IS NULL AND NOT l.is_standard ORDER BY v.version DESC LIMIT 1").first()
        }
        guard let row else { throw InvoiceError.notFound }
        return try json(try object(row))
    }

    // MARK: Routen Layouts

    static func list(_ req: Request) async throws -> Response {
        invoiceJSONResponse(try await list(tenant: try req.requireTenant().tenantID, on: try sql(req.db)), status: .ok)
    }

    static func list(tenant: UUID, on s: any SQLDatabase) async throws -> String {
        let rows = try await s.raw("""
            SELECT DISTINCT ON (lower(l.name), l.id) \(unsafeRaw: layoutColumns)
            FROM invoice_layouts l JOIN invoice_layout_versions v ON v.layout_id = l.id AND v.tenant_id = l.tenant_id
            WHERE l.tenant_id = \(bind: tenant) AND l.archived_at IS NULL AND NOT l.is_standard ORDER BY lower(l.name), l.id, v.version DESC
            """).all()
        return try json(["items": try rows.map(object), "standard": try await standardObject(tenant: tenant, on: s)])
    }

    /// The standard layout of the tenant: its logo, and whether new invoices use it. Version 0: never changed.
    static func standardObject(tenant: UUID, on s: any SQLDatabase) async throws -> [String: Any] {
        let newest = try await s.raw("""
            SELECT v.version, v.params -> 'logo' ->> 'sha256' AS logo FROM invoice_layout_versions v JOIN invoice_layouts l ON l.id = v.layout_id AND l.tenant_id = v.tenant_id
            WHERE l.tenant_id = \(bind: tenant) AND l.is_standard ORDER BY v.version DESC LIMIT 1
            """).first()
        let other = try await s.raw("""
            SELECT 1 AS x FROM invoice_layout_assignments WHERE tenant_id = \(bind: tenant) AND series_id IS NULL AND coalesce(document_kind, 'invoice') = 'invoice' LIMIT 1
            """).first() != nil
        return ["version": try newest?.decode(column: "version", as: Int.self) ?? 0, "logo_sha256": try newest?.decode(column: "logo", as: String?.self) ?? NSNull(), "is_default": !other]
    }

    static func standard(tenant: UUID, on s: any SQLDatabase) async throws -> String { try json(try await standardObject(tenant: tenant, on: s)) }

    static func get(_ req: Request) async throws -> Response {
        let tenant = try req.requireTenant().tenantID
        return invoiceJSONResponse(try await fetch(try InvoiceValidation.id(req), tenant: tenant, on: try sql(req.db)), status: .ok)
    }

    static func getVersion(_ req: Request) async throws -> Response {
        let tenant = try req.requireTenant().tenantID
        guard let version = req.parameters.get("version", as: Int.self), version >= 1 else { throw InvoiceError.notFound }
        return invoiceJSONResponse(try await fetch(try InvoiceValidation.id(req), version: version, tenant: tenant, on: try sql(req.db)), status: .ok)
    }

    static func create(_ req: Request) async throws -> Response {
        let tenant = try req.requireTenant().tenantID, actor = try req.requireAuth().user.id, requestID = req.requestId
        let b = try body(req)
        guard case .string(let raw)? = b["name"], let name = cleanName(raw) else {
            throw InvoiceError.invalid("name", b["name"] == nil ? "required" : "invalid")
        }
        for key in b.keys where !["name", "params"].contains(key) { throw InvoiceError.invalid(key, "unknown") }
        let out = try await invoiceTransaction(req.db) { s -> String in
            let params = try await checkedParams(b["params"], tenant: tenant, on: s)
            guard let row = try await s.raw("INSERT INTO invoice_layouts (tenant_id, name) VALUES (\(bind: tenant), \(bind: name)) RETURNING id").first() else { throw InvoiceError.notFound }
            let id = try row.decode(column: "id", as: UUID.self)
            try await s.raw("""
                INSERT INTO invoice_layout_versions (tenant_id, layout_id, version, params, created_by) VALUES (\(bind: tenant), \(bind: id), 1, \(bind: params.canonicalJSON)::jsonb, \(bind: actor))
                """).run()
            try await AuditLog.record(AuditEvent(action: "invoice.layout.created", actor: actor, tenant: tenant, subjectType: "invoice.layout", subjectID: id.uuidString,
                                                 meta: ["version": .number(1)], requestID: requestID), on: s)
            return try await fetch(id, tenant: tenant, on: s)
        }
        return invoiceJSONResponse(out, status: .created)
    }

    /// Neue Version (Nummer = höchste + 1, unter Zeilensperre des Layouts); ältere Versionen bleiben unverändert.
    static func createVersion(_ req: Request) async throws -> Response {
        let tenant = try req.requireTenant().tenantID, actor = try req.requireAuth().user.id, requestID = req.requestId
        let id = try InvoiceValidation.id(req)
        let b = try body(req)
        for key in b.keys where key != "params" { throw InvoiceError.invalid(key, "unknown") }
        let out = try await invoiceTransaction(req.db) { s -> String in
            guard try await s.raw("SELECT 1 AS x FROM invoice_layouts WHERE tenant_id = \(bind: tenant) AND id = \(bind: id) AND archived_at IS NULL AND NOT is_standard FOR UPDATE").first() != nil else { throw InvoiceError.notFound }
            if try await isPositional(id, tenant: tenant, on: s) { throw InvoiceError.invalid("params.schema", "unsupported") }
            let params = try await checkedParams(b["params"], tenant: tenant, on: s)
            guard let row = try await s.raw("""
                INSERT INTO invoice_layout_versions (tenant_id, layout_id, version, params, created_by)
                SELECT \(bind: tenant), \(bind: id), coalesce(max(version), 0) + 1, \(bind: params.canonicalJSON)::jsonb, \(bind: actor) FROM invoice_layout_versions WHERE layout_id = \(bind: id)
                RETURNING version
                """).first() else { throw InvoiceError.notFound }
            let version = try row.decode(column: "version", as: Int.self)
            try await s.raw("UPDATE invoice_layouts SET updated_at = now() WHERE tenant_id = \(bind: tenant) AND id = \(bind: id)").run()
            try await AuditLog.record(AuditEvent(action: "invoice.layout.versioned", actor: actor, tenant: tenant, subjectType: "invoice.layout", subjectID: id.uuidString,
                                                 meta: ["version": .number(Int64(version))], requestID: requestID), on: s)
            return try await fetch(id, tenant: tenant, on: s)
        }
        return invoiceJSONResponse(out, status: .created)
    }

    // MARK: Logo

    /// Rohe Bildbytes mit `Content-Type: image/png|image/jpeg|image/svg+xml|application/pdf`. Geprüft (Format, Größe, Maße) wird vor dem Speichern: Abgelehntes erreicht nie den Objektspeicher.
    static func uploadLogo(_ req: Request, store: @escaping @Sendable (any SQLDatabase) throws -> any ObjectStore) async throws -> Response {
        let type = req.headers.contentType.map { "\($0.type)/\($0.subType)".lowercased() }
        guard let type, InvoiceLogo.types.contains(type) else { throw HubError(.unsupportedMediaType, "unsupported_media_type") }
        let data = req.body.data.map { Data(buffer: $0) } ?? Data()
        guard data.count <= InvoiceLogo.maxBytes else { throw HubError(.payloadTooLarge, "payload_too_large") }
        return invoiceJSONResponse(try await InvoiceLayoutService(store: store).uploadPicture(data, contentType: type, try caller(req)), status: .created)
    }

    /// `GET layouts/logos/{sha256}`: the logo as it is printed, for an `<img>`. An SVG comes without rights of its own, should someone open it directly.
    static func logo(_ req: Request, store: @escaping @Sendable (any SQLDatabase) throws -> any ObjectStore) async throws -> Response {
        let tenant = try req.requireTenant().tenantID, s = try sql(req.db)
        guard let sha = req.parameters.get("sha256"), sha.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil,
              let row = try await s.raw("SELECT content_type, print_svg FROM invoice_layout_assets WHERE tenant_id = \(bind: tenant) AND sha256 = \(bind: sha)").first() else { throw InvoiceError.notFound }
        let picture: InvoiceRenderLayout.Asset
        do { picture = try await printable(row, sha, tenant: tenant, store: try store(s)) } catch is PermanentJobError { throw InvoiceError.notFound }
        var headers = HTTPHeaders()
        headers.replaceOrAdd(name: .contentType, value: picture.contentType)
        headers.replaceOrAdd(name: .cacheControl, value: "private, no-store")
        headers.replaceOrAdd(name: "X-Content-Type-Options", value: "nosniff")
        headers.replaceOrAdd(name: .contentDisposition, value: "attachment; filename=\"logo.\(InvoiceLogo.fileExtension(picture.contentType))\"")
        headers.replaceOrAdd(name: "Content-Security-Policy", value: "default-src 'none'; style-src 'unsafe-inline'; sandbox; frame-ancestors 'none'; base-uri 'none'; form-action 'none'")
        return Response(status: .ok, headers: headers, body: .init(data: picture.data))
    }

    // MARK: Imported layouts (adapters over `InvoiceLayoutService`)

    private static func caller(_ req: Request) throws -> InvoiceLayoutService.Caller {
        .init(tenant: try req.requireTenant().tenantID, user: try req.requireAuth().user.id, requestID: req.requestId, db: req.db)
    }
    private static func bytes(_ req: Request) -> Data { req.body.data.map { Data(buffer: $0) } ?? Data() }

    static func importFile(_ req: Request, _ service: InvoiceLayoutService) async throws -> Response {
        invoiceJSONResponse(try await service.importFile(bytes(req), try caller(req)), status: .created)
    }

    static func export(_ req: Request, _ service: InvoiceLayoutService) async throws -> Response {
        let (name, file) = try await service.export(try InvoiceValidation.id(req), try caller(req))
        var headers = HTTPHeaders()
        headers.replaceOrAdd(name: .contentType, value: "application/json")
        headers.replaceOrAdd(name: .cacheControl, value: "private, no-store")
        headers.replaceOrAdd(name: "X-Content-Type-Options", value: "nosniff")
        let safe = name.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "Layout"
        headers.replaceOrAdd(name: .contentDisposition, value: "attachment; filename=\"layout.taxlayout\"; filename*=UTF-8''\(safe).taxlayout")
        return Response(status: .ok, headers: headers, body: .init(data: file))
    }

    /// `PATCH layouts/{id}`: `name`, `logo_sha256` (null empties the place), `fonts` (`area`, `name`, `sha256` or null for the substitute).
    static func update(_ req: Request, _ service: InvoiceLayoutService) async throws -> Response {
        let b = try body(req)
        for key in b.keys.sorted() where !["name", "logo_sha256", "fonts"].contains(key) { throw InvoiceError.invalid(key, "unknown") }
        var name: String?
        if let raw = b["name"] {
            guard case .string(let text) = raw, let clean = cleanName(text) else { throw InvoiceError.invalid("name", "invalid") }
            name = clean
        }
        var logo = InvoiceLayoutService.Change<String>.keep
        if let raw = b["logo_sha256"] { logo = .set(try hash(raw, "logo_sha256")) }
        var fonts: [InvoiceLayoutService.FontChange] = []
        if let raw = b["fonts"] {
            guard case .array(let items) = raw, items.count <= 100 else { throw InvoiceError.invalid("fonts", "invalid") }
            for item in items {
                guard case .object(let o) = item, Set(o.keys) == ["area", "name", "sha256"], case .string(let areaName)? = o["area"], let area = InvoicePositionalLayout.FontArea(rawValue: areaName),
                      case .string(let font)? = o["name"] else { throw InvoiceError.invalid("fonts", "invalid") }
                fonts.append(.init(use: .init(area: area, name: font), sha256: try hash(o["sha256"], "fonts")))
            }
        }
        return invoiceJSONResponse(try await service.update(try InvoiceValidation.id(req), name: name, logo: logo, fonts: fonts, try caller(req)), status: .ok)
    }

    /// SHA-256 of a stored file, or null.
    private static func hash(_ v: LayoutJSON?, _ field: String) throws -> String? {
        switch v {
        case .null?: return nil
        case .string(let s)? where s.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil: return s
        default: throw InvoiceError.invalid(field, "invalid")
        }
    }

    // MARK: Standard layout

    static func getStandard(_ req: Request) async throws -> Response {
        invoiceJSONResponse(try await standard(tenant: try req.requireTenant().tenantID, on: try sql(req.db)), status: .ok)
    }

    /// `PATCH layouts/standard`: `logo_sha256` (null takes the logo out).
    static func updateStandard(_ req: Request, _ service: InvoiceLayoutService) async throws -> Response {
        let b = try body(req)
        for key in b.keys.sorted() where key != "logo_sha256" { throw InvoiceError.invalid(key, "unknown") }
        guard let raw = b["logo_sha256"] else { throw InvoiceError.invalid("logo_sha256", "required") }
        return invoiceJSONResponse(try await service.setStandardLogo(try hash(raw, "logo_sha256"), try caller(req)), status: .ok)
    }

    static func previewStandard(_ req: Request, _ service: InvoiceLayoutService) async throws -> Response {
        invoiceJSONResponse(try await service.previewStandard(try caller(req)), status: .accepted)
    }

    static func cleanName(_ raw: String) -> String? {
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return (1...100).contains(name.count) && !name.contains("\0") ? name : nil
    }

    static func delete(_ req: Request, _ service: InvoiceLayoutService) async throws -> Response {
        try await service.delete(try InvoiceValidation.id(req), try caller(req))
        return Response(status: .noContent)
    }

    static func preview(_ req: Request, _ service: InvoiceLayoutService) async throws -> Response {
        invoiceJSONResponse(try await service.preview(try InvoiceValidation.id(req), try caller(req)), status: .accepted)
    }

    static func uploadFont(_ req: Request, _ service: InvoiceLayoutService) async throws -> Response {
        invoiceJSONResponse(try await service.uploadFont(bytes(req), try caller(req)), status: .created)
    }

    static func listFonts(_ req: Request, _ service: InvoiceLayoutService) async throws -> Response {
        invoiceJSONResponse(try await service.listFonts(try caller(req)), status: .ok)
    }

    static func deleteFont(_ req: Request, _ service: InvoiceLayoutService) async throws -> Response {
        guard let sha = req.parameters.get("sha256"), sha.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil else { throw InvoiceError.notFound }
        try await service.deleteFont(sha, try caller(req))
        return Response(status: .noContent)
    }

    /// `POST layouts/{id}/duplicate`: `document_kind`, optional `name`.
    static func duplicate(_ req: Request, _ service: InvoiceLayoutService) async throws -> Response {
        let b = try body(req)
        for key in b.keys.sorted() where !["document_kind", "name"].contains(key) { throw InvoiceError.invalid(key, "unknown") }
        guard case .string(let kind)? = b["document_kind"] else { throw InvoiceError.invalid("document_kind", b["document_kind"] == nil ? "required" : "invalid") }
        var name: String?
        if let raw = b["name"] {
            guard case .string(let text) = raw, let clean = cleanName(text) else { throw InvoiceError.invalid("name", "invalid") }
            name = clean
        }
        return invoiceJSONResponse(try await service.duplicate(try InvoiceValidation.id(req), kind: kind, name: name, try caller(req)), status: .created)
    }

    /// `PUT layout-assignments/{kind}`: `layout_id` (null: standard layout).
    static func putDefault(_ req: Request, _ service: InvoiceLayoutService) async throws -> Response {
        guard let kind = req.parameters.get("kind"), kinds.contains(kind) else { throw InvoiceError.notFound }
        let b = try body(req)
        guard Set(b.keys) == ["layout_id"] else { throw InvoiceError.invalid("layout_id", "required") }
        let id = uuid(b["layout_id"])
        guard id != nil || b["layout_id"] == .null else { throw InvoiceError.invalid("layout_id", "invalid") }
        return invoiceJSONResponse(try await service.setDefault(id, kind: kind, try caller(req)), status: .ok)
    }

    // MARK: Zuordnung

    static func assignments(tenant: UUID, on s: any SQLDatabase) async throws -> String {
        let rows = try await s.raw("""
            SELECT document_kind, series_id, layout_id FROM invoice_layout_assignments WHERE tenant_id = \(bind: tenant)
            ORDER BY document_kind NULLS FIRST, series_id NULLS FIRST, id
            """).all()
        return try json(["items": try rows.map { r -> [String: Any] in
            ["document_kind": try r.decode(column: "document_kind", as: String?.self) ?? NSNull(),
             "series_id": try r.decode(column: "series_id", as: UUID?.self)?.uuidString ?? NSNull(),
             "layout_id": try r.decode(column: "layout_id", as: UUID.self).uuidString]
        }])
    }

    static func getAssignments(_ req: Request) async throws -> Response {
        invoiceJSONResponse(try await assignments(tenant: try req.requireTenant().tenantID, on: try sql(req.db)), status: .ok)
    }

    /// Ersetzt alle Zuordnungen des Mandanten (`items`: `document_kind`, `series_id`, `layout_id`). Jede Kombination höchstens einmal.
    static func putAssignments(_ req: Request) async throws -> Response {
        let tenant = try req.requireTenant().tenantID, actor = try req.requireAuth().user.id, requestID = req.requestId
        let b = try body(req)
        guard case .array(let items)? = b["items"], items.count <= 200 else { throw InvoiceError.invalid("items", "invalid") }
        let out = try await invoiceTransaction(req.db) { s -> String in
            var seen = Set<String>(), rows: [(String?, UUID?, UUID)] = []
            for (i, item) in items.enumerated() {
                guard case .object(let o) = item else { throw InvoiceError.invalid("items[\(i)]", "invalid") }
                for key in o.keys where !["document_kind", "series_id", "layout_id"].contains(key) { throw InvoiceError.invalid("items[\(i)].\(key)", "unknown") }
                var kind: String?
                switch o["document_kind"] {
                case nil, .null?: kind = nil
                case .string(let k)? where kinds.contains(k): kind = k
                default: throw InvoiceError.invalid("items[\(i)].document_kind", "invalid")
                }
                var series: UUID?
                if let raw = o["series_id"], raw != .null {
                    guard let id = uuid(raw), try await s.raw("SELECT 1 AS x FROM invoice_series WHERE tenant_id = \(bind: tenant) AND id = \(bind: id)").first() != nil
                    else { throw InvoiceError.invalid("items[\(i)].series_id", "not_found") }
                    series = id
                }
                guard let layout = uuid(o["layout_id"]), try await s.raw("SELECT 1 AS x FROM invoice_layouts WHERE tenant_id = \(bind: tenant) AND id = \(bind: layout) AND archived_at IS NULL AND NOT is_standard FOR SHARE").first() != nil
                else { throw InvoiceError.invalid("items[\(i)].layout_id", "not_found") }
                if let only = try await onlyKind(layout, tenant: tenant, on: s), kind != only { throw InvoiceError.invalid("items[\(i)].layout_id", "kind_mismatch") }
                guard seen.insert("\(kind ?? "")|\(series?.uuidString ?? "")").inserted else { throw InvoiceError.invalid("items[\(i)]", "duplicate") }
                rows.append((kind, series, layout))
            }
            try await s.raw("DELETE FROM invoice_layout_assignments WHERE tenant_id = \(bind: tenant)").run()
            for (kind, series, layout) in rows {
                try await s.raw("""
                    INSERT INTO invoice_layout_assignments (tenant_id, document_kind, series_id, layout_id) VALUES (\(bind: tenant), \(bind: kind), \(bind: series), \(bind: layout))
                    """).run()
            }
            try await AuditLog.record(AuditEvent(action: "invoice.layout.assigned", actor: actor, tenant: tenant, subjectType: "invoice.layout_assignments", subjectID: tenant.uuidString,
                                                 meta: ["count": .number(Int64(rows.count))], requestID: requestID), on: s)
            return try await assignments(tenant: tenant, on: s)
        }
        return invoiceJSONResponse(out, status: .ok)
    }
}
