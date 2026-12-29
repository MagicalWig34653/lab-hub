import Vapor
import Fluent
import SQLKit
import Logging
import HubCore

// Karte 22D52A15: Dokument-Einstellungen (Texterkennung, Speichergrenze, größte Datei, Aufbewahrungsjahre) liegen in der Datenbank statt in der .env.
// Betreiber (Konto mit `is_operator`): Texterkennung insgesamt, Obergrenze der Dateigröße, Standard-Speichergrenze (je Mandant überschreibbar), Standard der Aufbewahrung.
// Mandant (Recht `dms.settings.manage`, nur Eigentümer): Aufbewahrungsjahre, Dateigröße bis zur Obergrenze, Texterkennung (nur wenn der Betreiber sie erlaubt).
// Wirksam = Mandantenwert, sonst Betreiberwert, sonst Standard des Moduls (Code oder, in Tests, Aufrufer). Kein Zwischenspeicher im Prozess (ADR 0003):
// jede Anfrage und jeder Job liest die Werte aus der Datenbank, eine Änderung gilt sofort auf allen Instanzen.
// Die vier Umgebungsvariablen werden beim ersten Gebrauch genau einmal als Betreiberwerte übernommen (mit Warnung); danach zählt nur noch die Datenbank.

struct CreateDMSSettings: AsyncMigration {
    let name = "dms_051_settings"
    func prepare(on db: any Database) async throws {
        try await run(db, ["""
            CREATE TABLE dms_operator_settings (
              singleton boolean PRIMARY KEY DEFAULT true CHECK (singleton),
              ocr_enabled boolean,
              max_upload_bytes bigint CHECK (max_upload_bytes > 0),
              default_quota_bytes bigint CHECK (default_quota_bytes > 0),
              default_retention_years integer CHECK (default_retention_years BETWEEN 0 AND 100),
              env_imported text[] NOT NULL DEFAULT '{}',
              env_seen text[] NOT NULL DEFAULT '{}',
              env_imported_at timestamptz NOT NULL DEFAULT now(),
              updated_at timestamptz NOT NULL DEFAULT now(), updated_by uuid)
            """, """
            CREATE TABLE dms_tenant_settings (
              tenant_id uuid PRIMARY KEY REFERENCES tenants (id),
              quota_bytes bigint CHECK (quota_bytes > 0),
              max_upload_bytes bigint CHECK (max_upload_bytes > 0),
              retention_years integer CHECK (retention_years BETWEEN 0 AND 100),
              ocr_enabled boolean,
              updated_at timestamptz NOT NULL DEFAULT now(), updated_by uuid)
            """])
    }
    func revert(on db: any Database) async throws {
        try await run(db, ["DROP TABLE IF EXISTS dms_tenant_settings", "DROP TABLE IF EXISTS dms_operator_settings"])
    }
}

extension DMSSourceLimits {
    /// Wirksame Werte eines Mandanten: Datenbank (Mandant, dann Betreiber) über den Standardwerten dieser Struktur.
    /// Gibt es noch keine Betreiberzeile und trägt die Struktur eine Umgebung (`environment`), wird sie hier einmal übernommen.
    func resolved(tenant: UUID, on s: any SQLDatabase, logger: Logger = Logger(label: "dms.settings")) async throws -> DMSSourceLimits {
        try await DMSSettings.load(tenant: tenant, base: self, logger: logger, on: s).limits
    }
}

enum DMSSettings {
    /// Die vier Umgebungsvariablen, die nur noch beim ersten Gebrauch gelesen werden.
    static let environmentNames = ["DMS_DEFAULT_RETENTION_YEARS", "DMS_MAX_UPLOAD_BYTES", "DMS_OCR_ENABLED", "DMS_TENANT_QUOTA_BYTES"]

    /// Nur die vier Namen, alle immer vorhanden (leer = nicht gesetzt); so unterscheidet sich ein Prozess ohne Umgebung (Tests) von einem, der nichts gesetzt hat.
    static func snapshot(_ env: [String: String]) -> [String: String] {
        Dictionary(uniqueKeysWithValues: environmentNames.map { ($0, env[$0] ?? "") })
    }

    // MARK: Übernahme aus der Umgebung

    /// Gültige, gesetzte Werte der Umgebung: (Name, Spalte, SQL-Typ). Texterkennung: nur „false“ weicht vom Standard ab.
    private static func candidates(_ env: [String: String]) -> [(name: String, column: String, type: String, value: any Encodable & Sendable, shown: String)] {
        var out: [(String, String, String, any Encodable & Sendable, String)] = []
        if env["DMS_OCR_ENABLED"] == "false" { out.append(("DMS_OCR_ENABLED", "ocr_enabled", "boolean", false, "false")) }
        if let v = env["DMS_MAX_UPLOAD_BYTES"].flatMap(Int64.init), v > 0 { out.append(("DMS_MAX_UPLOAD_BYTES", "max_upload_bytes", "bigint", v, "\(v)")) }
        if let v = env["DMS_TENANT_QUOTA_BYTES"].flatMap(Int64.init), v > 0 { out.append(("DMS_TENANT_QUOTA_BYTES", "default_quota_bytes", "bigint", v, "\(v)")) }
        if let v = env["DMS_DEFAULT_RETENTION_YEARS"].flatMap(Int.init), (0...100).contains(v) { out.append(("DMS_DEFAULT_RETENTION_YEARS", "default_retention_years", "integer", v, "\(v)")) }
        return out.sorted { $0.0 < $1.0 }
    }

    /// Namen der Variablen in dieser Umgebung, die noch nicht verarbeitet wurden (Betreiberzeile fehlt oder kennt sie nicht).
    static func pendingNames(_ env: [String: String], seen: [String]?) -> [String] {
        candidates(env).map(\.name).filter { !(seen ?? []).contains($0) }
    }

    /// Übernimmt gesetzte, gültige Werte, jede Variable höchstens einmal (Abnahme f-4fdf9c1a: kein Wert geht verloren, auch wenn zuerst ein Prozess zugreift,
    /// dem eine Variable fehlt, etwa der Worker). Je Variable entscheidet ein einzelnes `UPDATE ... WHERE NOT (Name = ANY(env_seen))`: genau ein Aufrufer gewinnt und warnt.
    /// Ist das Feld in der Oberfläche schon gesetzt, bleibt es, die Variable gilt trotzdem als verarbeitet (sie kehrt nie zurück, auch nicht nach „zurücksetzen“).
    /// Rückgabe: übernommene Namen (auch leer), wenn die Zeile angelegt oder eine Variable verarbeitet wurde; sonst `nil`.
    static func importEnvironment(_ env: [String: String], logger: Logger, on s: any SQLDatabase) async throws -> [String]? {
        let created = try await s.raw("INSERT INTO dms_operator_settings (singleton) VALUES (true) ON CONFLICT (singleton) DO NOTHING RETURNING singleton").first() != nil
        var taken: [String] = [], shown: [String] = [], ignored: [String] = [], touched = created
        for c in candidates(env) {
            let column = SQLRaw(c.column), type = SQLRaw(c.type)
            guard let row = try await s.raw("""
                UPDATE dms_operator_settings SET
                  env_imported = CASE WHEN \(column) IS NULL THEN env_imported || ARRAY[\(literal: c.name)]::text[] ELSE env_imported END,
                  env_imported_at = CASE WHEN \(column) IS NULL THEN now() ELSE env_imported_at END,
                  \(column) = CASE WHEN \(column) IS NULL THEN CAST(\(bind: c.value) AS \(type)) ELSE \(column) END,
                  env_seen = env_seen || ARRAY[\(literal: c.name)]::text[]
                WHERE NOT (\(literal: c.name) = ANY(env_seen))
                RETURNING (\(literal: c.name) = ANY(env_imported)) AS taken
                """).first() else { continue }
            touched = true
            if try row.decode(column: "taken", as: Bool.self) { taken.append(c.name); shown.append("\(c.name)=\(c.shown)") } else { ignored.append(c.name) }
        }
        guard touched else { return nil }
        if !shown.isEmpty {
            logger.warning("Dokument-Einstellungen aus der Umgebung einmalig als Betreiberwerte übernommen (\(shown.joined(separator: ", "))). Ab jetzt gelten die Werte in der Oberfläche (Einstellungen > Module); die Zeilen in der .env wirken nicht mehr und können entfernt werden.")
        }
        if !ignored.isEmpty {
            logger.warning("Dokument-Einstellungen: \(ignored.joined(separator: ", ")) aus der Umgebung nicht übernommen, der Wert ist in der Oberfläche schon gesetzt.")
        }
        return taken
    }

    /// Betreiberzeile lesen; fehlt sie oder kennt sie eine gesetzte Variable der Umgebung noch nicht, wird zuerst übernommen (nur wenn die Struktur eine Umgebung trägt).
    private static func currentOperator(base: DMSSourceLimits, logger: Logger, on s: any SQLDatabase) async throws -> Operator? {
        var op = try await readOperator(s)
        if let env = base.environment, op == nil || !pendingNames(env, seen: op?.seen).isEmpty {
            _ = try await importEnvironment(env, logger: logger, on: s)
            op = try await readOperator(s)
        }
        return op
    }

    // MARK: Lesen

    struct Operator: Sendable {
        var ocrEnabled: Bool?, maxUploadBytes: Int64?, quotaBytes: Int64?, retentionYears: Int?
        var imported: [String] = [], seen: [String] = [], importedAt: String?
    }
    struct Tenant: Sendable {
        var ocrEnabled: Bool?, maxUploadBytes: Int64?, quotaBytes: Int64?, retentionYears: Int?
    }
    struct Snapshot: Sendable {
        let op: Operator, tenant: Tenant, base: DMSSourceLimits
        /// Wirksame Betreiberwerte (Betreiberzeile, sonst Standard).
        var opOCR: Bool { op.ocrEnabled ?? base.ocrEnabled }
        var maxUploadLimit: Int64 { op.maxUploadBytes ?? base.maxUploadBytes }
        var quotaDefault: Int64 { op.quotaBytes ?? base.quotaBytes }
        var retentionDefault: Int { op.retentionYears ?? base.retentionYears }
        var limits: DMSSourceLimits {
            var l = base
            l.maxUploadBytes = min(tenant.maxUploadBytes ?? maxUploadLimit, maxUploadLimit)
            l.quotaBytes = tenant.quotaBytes ?? quotaDefault
            l.ocrEnabled = opOCR && (tenant.ocrEnabled ?? true)
            l.retentionYears = tenant.retentionYears ?? retentionDefault
            return l
        }
    }

    private static func readOperator(_ s: any SQLDatabase) async throws -> Operator? {
        guard let r = try await s.raw("""
            SELECT ocr_enabled, max_upload_bytes, default_quota_bytes, default_retention_years, env_imported, env_seen, env_imported_at::text AS at FROM dms_operator_settings
            """).first() else { return nil }
        return Operator(ocrEnabled: try r.decode(column: "ocr_enabled", as: Bool?.self), maxUploadBytes: try r.decode(column: "max_upload_bytes", as: Int64?.self),
                        quotaBytes: try r.decode(column: "default_quota_bytes", as: Int64?.self), retentionYears: try r.decode(column: "default_retention_years", as: Int?.self),
                        imported: try r.decode(column: "env_imported", as: [String].self), seen: try r.decode(column: "env_seen", as: [String].self), importedAt: try r.decode(column: "at", as: String.self))
    }

    private static func readTenant(_ tenant: UUID, _ s: any SQLDatabase) async throws -> Tenant {
        guard let r = try await s.raw("SELECT ocr_enabled, max_upload_bytes, quota_bytes, retention_years FROM dms_tenant_settings WHERE tenant_id = \(bind: tenant)").first() else { return Tenant() }
        return Tenant(ocrEnabled: try r.decode(column: "ocr_enabled", as: Bool?.self), maxUploadBytes: try r.decode(column: "max_upload_bytes", as: Int64?.self),
                      quotaBytes: try r.decode(column: "quota_bytes", as: Int64?.self), retentionYears: try r.decode(column: "retention_years", as: Int?.self))
    }

    /// Liest die Werte; gibt es die Betreiberzeile noch nicht, wird zuerst die Umgebung der Struktur übernommen (falls sie eine trägt).
    static func load(tenant: UUID, base: DMSSourceLimits, logger: Logger, on s: any SQLDatabase) async throws -> Snapshot {
        let op = try await currentOperator(base: base, logger: logger, on: s)
        return Snapshot(op: op ?? Operator(), tenant: try await readTenant(tenant, s), base: base)
    }

    // MARK: Ausgabe

    private static func v<T>(_ x: T?) -> Any { x.map { $0 as Any } ?? NSNull() }

    /// Lists only companies the operator belongs to: names and storage of others are none of their business (card 2197CF55).
    static func operatorJSON(for user: UUID, base: DMSSourceLimits, logger: Logger, on s: any SQLDatabase) async throws -> [String: Any] {
        let o = try await currentOperator(base: base, logger: logger, on: s) ?? Operator()
        let rows = try await s.raw("""
            SELECT t.id, t.name, ts.quota_bytes, COALESCE((SELECT sum(f.size_bytes) FROM files f WHERE f.tenant_id = t.id), 0)::bigint AS used
            FROM tenants t JOIN memberships m ON m.tenant_id = t.id AND m.user_id = \(bind: user) LEFT JOIN dms_tenant_settings ts ON ts.tenant_id = t.id ORDER BY lower(t.name), t.id
            """).all()
        let quotaDefault = o.quotaBytes ?? base.quotaBytes
        let tenants: [[String: Any]] = try rows.map { r in
            let own = try r.decode(column: "quota_bytes", as: Int64?.self)
            return ["id": try r.decode(column: "id", as: UUID.self).uuidString.lowercased(), "name": try r.decode(column: "name", as: String.self),
                    "quota_bytes": v(own), "effective_quota_bytes": own ?? quotaDefault, "used_bytes": try r.decode(column: "used", as: Int64.self)]
        }
        return ["ocr_enabled": v(o.ocrEnabled), "max_upload_bytes": v(o.maxUploadBytes), "default_quota_bytes": v(o.quotaBytes), "default_retention_years": v(o.retentionYears),
                "defaults": ["ocr_enabled": base.ocrEnabled, "max_upload_bytes": base.maxUploadBytes, "default_quota_bytes": base.quotaBytes, "default_retention_years": base.retentionYears],
                "env_import": ["names": o.imported, "at": v(o.importedAt)] as [String: Any], "tenants": tenants]
    }

    static func tenantJSON(_ snap: Snapshot, used: Int64) -> [String: Any] {
        let l = snap.limits
        return ["ocr_enabled": l.ocrEnabled, "ocr_allowed": snap.opOCR,
                "max_upload_bytes": l.maxUploadBytes, "max_upload_limit": snap.maxUploadLimit,
                "retention_years": l.retentionYears, "retention_default": snap.retentionDefault,
                "quota_bytes": l.quotaBytes, "used_bytes": used,
                "own": ["ocr_enabled": v(snap.tenant.ocrEnabled), "max_upload_bytes": v(snap.tenant.maxUploadBytes), "retention_years": v(snap.tenant.retentionYears)] as [String: Any]]
    }

    // MARK: Ändern

    /// Wert eines Felds im Body: fehlt = unverändert, `null` = zurücksetzen, sonst Zahl/Wahrheitswert.
    enum Field<T: Sendable>: Sendable { case absent, reset, value(T) }

    private static func field<T: Sendable>(_ body: [String: Any], _ name: String, _ cast: (Any) -> T?) throws -> Field<T> {
        guard let raw = body[name] else { return .absent }
        if raw is NSNull { return .reset }
        guard let v = cast(raw) else { throw HubError.invalid(name) }
        return .value(v)
    }
    private static func int64(_ raw: Any) -> Int64? {
        if let n = raw as? Int64, !(raw is Bool) { return n }
        if let d = raw as? Double, !(raw is Bool), d == d.rounded(), abs(d) < 9e15 { return Int64(d) }
        return nil
    }
    private static func bool(_ raw: Any) -> Bool? { raw as? Bool }

    /// Ein Wert des Bodys, wie JSON ihn schreibt. `JSONDecoder` unterscheidet `0`/`1` sauber von `false`/`true` (`JSONSerialization` liefert unter macOS NSNumber, das beides ist).
    private enum Scalar: Decodable {
        case null, bool(Bool), int(Int64), double(Double), other
        init(from decoder: any Decoder) throws {
            let c = try decoder.singleValueContainer()
            if c.decodeNil() { self = .null }
            else if let b = try? c.decode(Bool.self) { self = .bool(b) }
            else if let n = try? c.decode(Int64.self) { self = .int(n) }
            else if let d = try? c.decode(Double.self) { self = .double(d) }
            else { self = .other }
        }
        var any: Any {
            switch self { case .null: NSNull(); case .bool(let b): b; case .int(let n): n; case .double(let d): d; case .other: "" }
        }
    }

    private static func parse(_ req: Request) throws -> [String: Any] {
        guard let data = req.body.data.map({ Data(buffer: $0) }), !data.isEmpty,
              let obj = try? JSONDecoder().decode([String: Scalar].self, from: data) else { throw HubError.invalid("body") }
        return obj.mapValues(\.any)
    }

    /// Setzt (oder löscht) ein Feld in `UPDATE`-Teilen; `absent` ändert nichts.
    private static func positive(_ f: Field<Int64>, _ name: String, _ errors: inout [FieldError]) -> Field<Int64> {
        if case .value(let n) = f, n <= 0 { errors.append(FieldError(field: name, code: "invalid")); return .absent }
        return f
    }
    private static func years(_ f: Field<Int64>, _ name: String, _ errors: inout [FieldError]) -> Field<Int64> {
        if case .value(let n) = f, !(0...100).contains(n) { errors.append(FieldError(field: name, code: "invalid")); return .absent }
        return f
    }
    /// PUT durch den Betreiber: alle vier Werte; fehlend = unverändert, `null` = Standard.
    static func updateOperator(_ req: Request, base: DMSSourceLimits) async throws -> [String: Any] {
        let body = try parse(req)
        var errors: [FieldError] = []
        let ocr = try field(body, "ocr_enabled", bool)
        let maxUpload = positive(try field(body, "max_upload_bytes", int64), "max_upload_bytes", &errors)
        let quota = positive(try field(body, "default_quota_bytes", int64), "default_quota_bytes", &errors)
        let retention = years(try field(body, "default_retention_years", int64), "default_retention_years", &errors)
        guard errors.isEmpty else { throw HubError(.unprocessableEntity, "validation_failed", errors: errors) }
        let actor = try req.requireAuth().user.id, requestID = req.requestId, logger = req.logger
        let db = req.db
        try await dmsTransaction(db) { _, s in
            _ = try await currentOperator(base: base, logger: logger, on: s)
            _ = try await s.raw("INSERT INTO dms_operator_settings (singleton) VALUES (true) ON CONFLICT (singleton) DO NOTHING").run()
            let cur = try await s.raw("SELECT * FROM dms_operator_settings FOR UPDATE").first()!
            func pick<T: Decodable & Sendable>(_ f: Field<T>, _ column: String, as: T.Type) throws -> T? {
                switch f { case .absent: try cur.decode(column: column, as: T?.self); case .reset: nil; case .value(let x): x }
            }
            let o = try pick(ocr, "ocr_enabled", as: Bool.self)
            let m = try pick(maxUpload, "max_upload_bytes", as: Int64.self)
            let q = try pick(quota, "default_quota_bytes", as: Int64.self)
            let r = try pick(retention, "default_retention_years", as: Int64.self).map { Int($0) }
            try await s.raw("""
                UPDATE dms_operator_settings SET ocr_enabled = \(bind: o), max_upload_bytes = \(bind: m), default_quota_bytes = \(bind: q), default_retention_years = \(bind: r),
                  updated_at = now(), updated_by = \(bind: actor)
                """).run()
            try await AuditLog.record(AuditEvent(action: "dms.settings.operator_update", actor: actor, meta: [
                "ocr_enabled": .token(o.map { $0 ? "on" : "off" } ?? "default"), "max_upload_bytes": .number(m ?? 0), "default_quota_bytes": .number(q ?? 0),
                "default_retention_years": .number(Int64(r ?? -1))], requestID: requestID), on: s)
        }
        return try await operatorJSON(for: actor, base: base, logger: logger, on: try sql(req.db))
    }

    /// PUT durch den Betreiber: Speichergrenze eines Mandanten (`null` = Standard des Betreibers).
    static func updateTenantQuota(_ req: Request, tenant: UUID, base: DMSSourceLimits) async throws -> [String: Any] {
        let body = try parse(req)
        var errors: [FieldError] = []
        let quota = positive(try field(body, "quota_bytes", int64), "quota_bytes", &errors)
        if case .absent = quota, errors.isEmpty { errors.append(FieldError(field: "quota_bytes", code: "required")) }
        guard errors.isEmpty else { throw HubError(.unprocessableEntity, "validation_failed", errors: errors) }
        let actor = try req.requireAuth().user.id, requestID = req.requestId, logger = req.logger
        try await dmsTransaction(req.db) { _, s in
            guard try await s.raw("""
                SELECT 1 AS x FROM tenants t JOIN memberships m ON m.tenant_id = t.id AND m.user_id = \(bind: actor) WHERE t.id = \(bind: tenant) FOR SHARE OF t
                """).first() != nil else { throw HubError(.notFound, "not_found") }
            let value: Int64? = { if case .value(let n) = quota { return n }; return nil }()
            try await s.raw("""
                INSERT INTO dms_tenant_settings (tenant_id, quota_bytes, updated_by) VALUES (\(bind: tenant), \(bind: value), \(bind: actor))
                ON CONFLICT (tenant_id) DO UPDATE SET quota_bytes = EXCLUDED.quota_bytes, updated_at = now(), updated_by = EXCLUDED.updated_by
                """).run()
            try await AuditLog.record(AuditEvent(action: "dms.settings.quota_update", actor: actor, tenant: tenant, meta: ["quota_bytes": .number(value ?? 0)], requestID: requestID), on: s)
        }
        let snap = try await load(tenant: tenant, base: base, logger: logger, on: try sql(req.db))
        return ["tenant_id": tenant.uuidString.lowercased(), "quota_bytes": v(snap.tenant.quotaBytes), "effective_quota_bytes": snap.limits.quotaBytes]
    }

    /// PUT durch den Eigentümer des Mandanten: Aufbewahrungsjahre, Dateigröße (bis zur Obergrenze), Texterkennung (nur wenn erlaubt). Betreiberfelder werden abgelehnt.
    static func updateTenant(_ req: Request, tenant: UUID, base: DMSSourceLimits) async throws -> [String: Any] {
        let body = try parse(req)
        var errors: [FieldError] = []
        for name in ["quota_bytes", "default_quota_bytes", "default_retention_years"] where body[name] != nil { errors.append(FieldError(field: name, code: "operator_only")) }
        let ocr = try field(body, "ocr_enabled", bool)
        let maxUpload = positive(try field(body, "max_upload_bytes", int64), "max_upload_bytes", &errors)
        let retention = years(try field(body, "retention_years", int64), "retention_years", &errors)
        let actor = try req.requireAuth().user.id, requestID = req.requestId, logger = req.logger
        let formErrors = errors
        try await dmsTransaction(req.db) { _, s in
            let snap = try await load(tenant: tenant, base: base, logger: logger, on: s)
            var errors = formErrors
            if case .value(let n) = maxUpload, n > snap.maxUploadLimit { errors.append(FieldError(field: "max_upload_bytes", code: "exceeds_operator_limit")) }
            if case .value(true) = ocr, !snap.opOCR { errors.append(FieldError(field: "ocr_enabled", code: "disabled_by_operator")) }
            guard errors.isEmpty else { throw HubError(.unprocessableEntity, "validation_failed", errors: errors) }
            let own = snap.tenant
            func pick<T: Sendable>(_ f: Field<T>, _ current: T?) -> T? { switch f { case .absent: current; case .reset: nil; case .value(let x): x } }
            let o = pick(ocr, own.ocrEnabled), m = pick(maxUpload, own.maxUploadBytes), r = pick(retention, own.retentionYears.map(Int64.init)).map { Int($0) }
            try await s.raw("""
                INSERT INTO dms_tenant_settings (tenant_id, ocr_enabled, max_upload_bytes, retention_years, updated_by)
                VALUES (\(bind: tenant), \(bind: o), \(bind: m), \(bind: r), \(bind: actor))
                ON CONFLICT (tenant_id) DO UPDATE SET ocr_enabled = EXCLUDED.ocr_enabled, max_upload_bytes = EXCLUDED.max_upload_bytes,
                  retention_years = EXCLUDED.retention_years, updated_at = now(), updated_by = EXCLUDED.updated_by
                """).run()
            try await AuditLog.record(AuditEvent(action: "dms.settings.update", actor: actor, tenant: tenant, meta: [
                "ocr_enabled": .token(o.map { $0 ? "on" : "off" } ?? "default"), "max_upload_bytes": .number(m ?? 0), "retention_years": .number(Int64(r ?? -1))], requestID: requestID), on: s)
        }
        return try await readTenantJSON(tenant, base: base, logger: logger, on: try sql(req.db))
    }

    static func readTenantJSON(_ tenant: UUID, base: DMSSourceLimits, logger: Logger, on s: any SQLDatabase) async throws -> [String: Any] {
        let snap = try await load(tenant: tenant, base: base, logger: logger, on: s)
        let used = try await DMSUpload.usedBytes(tenant: tenant, on: s)
        return tenantJSON(snap, used: used)
    }
}

extension DMSModule {
    /// Wirksame Werte des Mandanten dieser Anfrage (Datenbank über den Standardwerten des Moduls).
    func limits(_ req: Request) async throws -> DMSSourceLimits {
        try await baseLimits.resolved(tenant: try req.requireTenant().tenantID, on: try sql(req.db), logger: req.logger)
    }

    func registerSettingsRoutes(_ routes: ModuleRoutes) {
        let module = self
        routes.on(.GET, "settings", permission: "dms.settings.read") { req in
            try jsonResponse(try await DMSSettings.readTenantJSON(try req.requireTenant().tenantID, base: module.baseLimits, logger: req.logger, on: try sql(req.db)))
        }
        routes.on(.PUT, "settings", permission: "dms.settings.manage") { req in
            try jsonResponse(try await DMSSettings.updateTenant(req, tenant: try req.requireTenant().tenantID, base: module.baseLimits))
        }
    }

    public func registerOperatorRoutes(_ routes: OperatorRoutes) throws {
        let module = self
        routes.on(.GET, "settings") { req in
            try jsonResponse(try await DMSSettings.operatorJSON(for: try req.requireAuth().user.id, base: module.baseLimits, logger: req.logger, on: try sql(req.db)))
        }
        routes.on(.PUT, "settings") { req in
            try jsonResponse(try await DMSSettings.updateOperator(req, base: module.baseLimits))
        }
        routes.on(.PUT, "settings", "tenants", ":tenant") { req in
            guard let id = req.parameters.get("tenant").flatMap(UUID.init(uuidString:)) else { throw HubError(.notFound, "not_found") }
            return try jsonResponse(try await DMSSettings.updateTenantQuota(req, tenant: id, base: module.baseLimits))
        }
    }
}
