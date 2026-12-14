import XCTVapor
import Fluent
import SQLKit
import Logging
@testable import HubCore
@testable import HubKit
@testable import HubModuleDMS

/// Karte 22D52A15: Dokument-Einstellungen (Texterkennung, Speichergrenze, größte Datei, Aufbewahrung) in der Oberfläche statt in der .env.
/// Die .env-Werte werden beim ersten Gebrauch einmal als Betreiberwerte übernommen (mit Warnung); danach zählt nur die Datenbank.
/// Betreiber: Speichergrenze (je Mandant), Obergrenze der Dateigröße, Texterkennung insgesamt. Mandant: Aufbewahrung, Dateigröße bis zur Obergrenze, Texterkennung.
/// Alle Namen und Zahlen sind erfunden.
class DMSSettingsTestBase: DMSTestBase {
    static let envValues = ["DMS_MAX_UPLOAD_BYTES": "5000", "DMS_TENANT_QUOTA_BYTES": "20000", "DMS_DEFAULT_RETENTION_YEARS": "6", "DMS_OCR_ENABLED": "false"]
    var env: [String: String] { Self.envValues }
    override var testModules: [any HubModule] { [DMSModule(objectStore: ObjectStoreConfig(kind: .db), environment: env)] }

    var operatorPath: String { "api/v1/operator/dms/settings" }
    func tenantPath(_ t: String) -> String { base(t) + "/settings" }

    func put(_ path: String, _ json: [String: Any], _ s: TestSession, via: Application? = nil) async throws -> Resp {
        try await call(via ?? app1, .PUT, path, json: json, token: s.token)
    }
    func get(_ path: String, _ s: TestSession, via: Application? = nil) async throws -> Resp {
        try await call(via ?? app1, .GET, path, token: s.token)
    }
    /// Zweiter Mandant, in dem Alice Eigentümerin ist (Alice ist Betreiberin).
    func secondTenant(_ w: World) async throws -> String {
        let r = try await call(app1, .POST, "api/v1/tenants", json: ["name": "Zweite Firma GmbH"], token: w.alice.token)
        XCTAssertEqual(r.status, .created, "\(r.json)")
        let id = r.json["id"] as! String
        try await setModule(id, true, by: w.alice)
        return id
    }
}

/// AK-DS-1: einmalige Übernahme der .env-Werte mit Warnung.
final class DMSSettingsImportTests: DMSSettingsTestBase {
    /// Logger, der alle Meldungen sammelt (Teil der Prüfung „es wird gewarnt“).
    final class Sink: @unchecked Sendable {
        private let lock = NSLock(); private var items: [(Logger.Level, String)] = []
        func add(_ l: Logger.Level, _ m: String) { lock.lock(); items.append((l, m)); lock.unlock() }
        var all: [(Logger.Level, String)] { lock.lock(); defer { lock.unlock() }; return items }
    }
    struct SinkHandler: LogHandler {
        let sink: Sink
        var metadata: Logger.Metadata = [:]; var logLevel: Logger.Level = .trace
        subscript(metadataKey key: String) -> Logger.Metadata.Value? { get { metadata[key] } set { metadata[key] = newValue } }
        func log(level: Logger.Level, message: Logger.Message, metadata: Logger.Metadata?, source: String, file: String, function: String, line: UInt) { sink.add(level, "\(message)") }
    }

    func testFirstUseImportsEnvironmentOnceAndWarns() async throws {
        let w = try await world()
        try await aEq(try await count("dms_operator_settings"), 0, "vor dem ersten Gebrauch gibt es keine Zeile")
        let sink = Sink()
        let logger = Logger(label: "test") { _ in SinkHandler(sink: sink) }
        let first = try await DMSSettings.importEnvironment(env, logger: logger, on: try sql(app1.db))
        XCTAssertEqual(first?.sorted(), ["DMS_DEFAULT_RETENTION_YEARS", "DMS_MAX_UPLOAD_BYTES", "DMS_OCR_ENABLED", "DMS_TENANT_QUOTA_BYTES"])
        let warnings = sink.all.filter { $0.0 == .warning }.map(\.1)
        XCTAssertEqual(warnings.count, 1, "genau eine Warnung: \(warnings)")
        for name in ["DMS_MAX_UPLOAD_BYTES", "DMS_TENANT_QUOTA_BYTES", "DMS_DEFAULT_RETENTION_YEARS", "DMS_OCR_ENABLED"] {
            XCTAssertTrue(warnings.first?.contains(name) == true, "Warnung nennt \(name): \(warnings)")
        }
        // Zweiter Aufruf (auch mit anderen Werten) übernimmt nichts, warnt nicht und ändert nichts.
        let again = try await DMSSettings.importEnvironment(["DMS_MAX_UPLOAD_BYTES": "9"], logger: logger, on: try sql(app2.db))
        XCTAssertNil(again)
        XCTAssertEqual(sink.all.filter { $0.0 == .warning }.count, 1)
        let r = try await get(operatorPath, w.alice)
        XCTAssertEqual(r.status, .ok, "\(r.json)")
        XCTAssertEqual(r.json["max_upload_bytes"] as? Int, 5000)
        XCTAssertEqual(r.json["default_quota_bytes"] as? Int, 20000)
        XCTAssertEqual(r.json["default_retention_years"] as? Int, 6)
        XCTAssertEqual(r.json["ocr_enabled"] as? Bool, false)
        let imp = r.json["env_import"] as? [String: Any]
        XCTAssertEqual((imp?["names"] as? [String])?.count, 4, "\(String(describing: imp))")
        XCTAssertNotNil(imp?["at"] as? String)
        try await aEq(try await count("dms_operator_settings"), 1)
    }

    /// Zwei Instanzen, die gleichzeitig zum ersten Mal zugreifen: genau eine Zeile, genau eine Übernahme.
    func testParallelFirstUseImportsExactlyOnce() async throws {
        let w = try await world()
        let token = w.alice.token, a1 = app1!, a2 = app2!, path = operatorPath
        let results = try await parallel(8) { [self] i in try await raw(i % 2 == 0 ? a1 : a2, .GET, path, token: token) }
        XCTAssertTrue(results.allSatisfy { $0.status == .ok }, "\(results.map(\.status))")
        try await aEq(try await count("dms_operator_settings"), 1)
        let counts = Set(results.map { ($0.json["env_import"] as? [String: Any])?["at"] as? String ?? "" })
        XCTAssertEqual(counts.count, 1, "alle sehen denselben Übernahmezeitpunkt")
    }

    /// Abnahme f-4fdf9c1a, Befund 1: Greift zuerst ein Prozess zu, dem eine Variable fehlt (der Worker bekam `DMS_MAX_UPLOAD_BYTES` nicht),
    /// darf der Wert nicht verloren sein: der Prozess, der ihn kennt, übernimmt ihn später einmal nach. Ein in der Oberfläche gesetzter
    /// oder zurückgesetzter Wert wird dabei nie überschrieben, und spätere Änderungen der Umgebung wirken nicht.
    func testPartialEnvironmentFirstDoesNotLoseValue() async throws {
        let w = try await world()
        let sink = Sink()
        let logger = Logger(label: "test") { _ in SinkHandler(sink: sink) }
        var partial = env
        partial["DMS_MAX_UPLOAD_BYTES"] = ""   // Worker ohne diese Variable
        let worker = try await DMSSettings.importEnvironment(partial, logger: logger, on: try sql(app2.db))
        XCTAssertEqual(worker?.sorted(), ["DMS_DEFAULT_RETENTION_YEARS", "DMS_OCR_ENABLED", "DMS_TENANT_QUOTA_BYTES"])
        try await aEq(try await count("dms_operator_settings", where: "max_upload_bytes IS NULL"), 1, "der Wert fehlt noch (kein Aufruf der Seite, die diese Instanz mit vollständiger Umgebung bedient)")
        // Das Backend kennt den Wert und holt ihn nach (über den normalen Weg: eine Anfrage), mit eigener Warnung.
        let backend = try await DMSSettings.importEnvironment(env, logger: logger, on: try sql(app1.db))
        XCTAssertEqual(backend, ["DMS_MAX_UPLOAD_BYTES"], "der fehlende Wert wird nachgeholt")
        let r = try await get(operatorPath, w.alice)
        XCTAssertEqual(r.json["max_upload_bytes"] as? Int, 5000, "\(r.json)")
        XCTAssertEqual(r.json["default_quota_bytes"] as? Int, 20000)
        let warnings = sink.all.filter { $0.0 == .warning }.map(\.1)
        XCTAssertEqual(warnings.count, 2, "\(warnings)")
        XCTAssertTrue(warnings.last?.contains("DMS_MAX_UPLOAD_BYTES=5000") == true, "\(warnings)")
        // Danach nichts mehr: weder derselbe noch ein anderer Wert noch ein in der Oberfläche zurückgesetzter Wert kehrt zurück.
        let reset = try await put(operatorPath, ["max_upload_bytes": NSNull()], w.alice)
        XCTAssertEqual(reset.status, .ok, "\(reset.json)")
        let again = try await DMSSettings.importEnvironment(env, logger: logger, on: try sql(app2.db))
        XCTAssertNil(again)
        let after = try await get(operatorPath, w.alice)
        XCTAssertTrue(after.json["max_upload_bytes"] is NSNull, "zurückgesetzt bleibt zurückgesetzt: \(after.json)")
        XCTAssertEqual(sink.all.filter { $0.0 == .warning }.count, 2)
    }

    /// Ein in der Oberfläche schon gesetzter Wert wird von einer später auftauchenden Variable nicht überschrieben.
    func testLateVariableDoesNotOverwriteUiValue() async throws {
        let w = try await world()
        let logger = Logger(label: "test")
        var partial = env
        partial["DMS_MAX_UPLOAD_BYTES"] = ""
        _ = try await DMSSettings.importEnvironment(partial, logger: logger, on: try sql(app1.db))
        let set = try await put(operatorPath, ["max_upload_bytes": 7000], w.alice)
        XCTAssertEqual(set.status, .ok, "\(set.json)")
        _ = try await DMSSettings.importEnvironment(env, logger: logger, on: try sql(app2.db))
        let r = try await get(operatorPath, w.alice)
        XCTAssertEqual(r.json["max_upload_bytes"] as? Int, 7000, "\(r.json)")
    }

    /// Ein Upload (kein Aufruf der Einstellungsseite) löst die Übernahme ebenfalls aus; die .env-Werte gelten danach über die Datenbank.
    func testUploadTriggersImportAndUsesImportedLimit() async throws {
        let w = try await world()
        let big = try await upload(w.alice, w.tenantA, pdf("imp-big", padding: 6000))
        XCTAssertEqual(big.status, .payloadTooLarge, "\(big.json)")
        XCTAssertEqual(big.problemCode, "payload_too_large")
        try await aEq(try await count("dms_operator_settings"), 1)
        // Spätere Änderung der Umgebung wirkt nicht mehr: die Zeile gilt.
        let r = try await put(operatorPath, ["max_upload_bytes": 8000, "default_quota_bytes": NSNull(), "default_retention_years": NSNull(), "ocr_enabled": NSNull()], w.alice)
        XCTAssertEqual(r.status, .ok, "\(r.json)")
        let ok = try await upload(w.alice, w.tenantA, pdf("imp-big2", padding: 6000))
        XCTAssertEqual(ok.status, .created, "\(ok.json)")
    }
}

/// Keine .env-Werte gesetzt: nichts zu übernehmen, keine Warnung, Standardwerte aus dem Code.
final class DMSSettingsNoEnvTests: DMSSettingsTestBase {
    override var env: [String: String] { ["DMS_MAX_UPLOAD_BYTES": "", "DMS_TENANT_QUOTA_BYTES": "", "DMS_DEFAULT_RETENTION_YEARS": "", "DMS_OCR_ENABLED": "true"] }

    func testEmptyEnvironmentImportsNothingAndDoesNotWarn() async throws {
        let w = try await world()
        let sink = DMSSettingsImportTests.Sink()
        let logger = Logger(label: "test") { _ in DMSSettingsImportTests.SinkHandler(sink: sink) }
        let imported = try await DMSSettings.importEnvironment(env, logger: logger, on: try sql(app1.db))
        XCTAssertEqual(imported, [], "nichts Abweichendes zu übernehmen (OCR an ist der Standard)")
        XCTAssertTrue(sink.all.filter { $0.0 == .warning }.isEmpty)
        let r = try await get(operatorPath, w.alice)
        XCTAssertEqual(r.status, .ok, "\(r.json)")
        XCTAssertTrue(r.json["max_upload_bytes"] is NSNull)
        XCTAssertEqual((r.json["defaults"] as? [String: Any])?["max_upload_bytes"] as? Int, 100 * 1024 * 1024)
        XCTAssertEqual((r.json["defaults"] as? [String: Any])?["default_quota_bytes"] as? Int, 1024 * 1024 * 1024 * 1024)
        XCTAssertEqual((r.json["defaults"] as? [String: Any])?["default_retention_years"] as? Int, 10)
        XCTAssertEqual(((r.json["env_import"] as? [String: Any])?["names"] as? [String]) ?? ["x"], [])
        let t = try await get(tenantPath(w.tenantA), w.alice)
        XCTAssertEqual(t.json["max_upload_bytes"] as? Int, 100 * 1024 * 1024)
        XCTAssertEqual(t.json["retention_years"] as? Int, 10)
        XCTAssertEqual(t.json["quota_bytes"] as? Int, 1024 * 1024 * 1024 * 1024)
    }
}

/// AK-DS-2: Rechte. Betreiberwerte nur durch den Betreiber, Mandantenwerte nur durch den Eigentümer, Grenzen des Betreibers gelten für Mandanten.
final class DMSSettingsRightsTests: DMSSettingsTestBase {
    func testOperatorRoutesNeedOperator() async throws {
        let w = try await world()
        let bob = try await addUser("owner", handle: "bob", tenant: w.tenantA, by: w.alice)   // Eigentümer im Mandanten, aber kein Betreiber
        for (method, path, body) in [(HTTPMethod.GET, operatorPath, nil as [String: Any]?),
                                      (.PUT, operatorPath, ["max_upload_bytes": 1]),
                                      (.PUT, operatorPath + "/tenants/\(w.tenantA)", ["quota_bytes": 1])] {
            let r = try await call(app1, method, path, json: body, token: bob.token)
            XCTAssertEqual(r.status, .forbidden, "\(method) \(path) \(r.json)")
        }
        let noToken = try await call(app1, .GET, operatorPath)
        XCTAssertEqual(noToken.status, .unauthorized)
        let ok = try await get(operatorPath, w.alice)
        XCTAssertEqual(ok.status, .ok)
        // nichts hat sich durch die abgewiesenen Aufrufe geändert
        XCTAssertEqual(ok.json["max_upload_bytes"] as? Int, 5000)
        try await aEq(try await count("dms_tenant_settings"), 0)
    }

    func testTenantRolesReadAndManage() async throws {
        let w = try await world()
        let accountant = try await addUser("accountant", handle: "anna", tenant: w.tenantA, by: w.alice)
        let member = try await addUser("member", handle: "mia", tenant: w.tenantA, by: w.alice)
        let advisor = try await addUser("tax_advisor", handle: "tom", tenant: w.tenantA, by: w.alice)
        let read = try await get(tenantPath(w.tenantA), accountant)
        XCTAssertEqual(read.status, .ok, "\(read.json)")
        for (name, s) in [("member", member), ("tax_advisor", advisor)] {
            try await aEq((try await get(tenantPath(w.tenantA), s)).status, .forbidden, "\(name) liest nicht")
        }
        for (name, s) in [("accountant", accountant), ("member", member), ("tax_advisor", advisor)] {
            let r = try await put(tenantPath(w.tenantA), ["retention_years": 3], s)
            XCTAssertEqual(r.status, .forbidden, "\(name) ändert nicht: \(r.json)")
        }
        try await aEq(try await count("dms_tenant_settings"), 0)
        let owner = try await put(tenantPath(w.tenantA), ["retention_years": 3], w.alice)
        XCTAssertEqual(owner.status, .ok, "\(owner.json)")
        XCTAssertEqual(owner.json["retention_years"] as? Int, 3)
    }

    /// Der Mandant sieht seine Speichergrenze, ändert sie aber nie (auch nicht der Eigentümer, der selbst Betreiber ist, über diese Route).
    func testTenantCannotChangeOperatorValues() async throws {
        let w = try await world()
        for body in [["quota_bytes": 999_999] as [String: Any], ["default_quota_bytes": 5], ["ocr_enabled": true, "quota_bytes": 1]] {
            let r = try await put(tenantPath(w.tenantA), body, w.alice)
            XCTAssertEqual(r.status, .unprocessableEntity, "\(body) \(r.json)")
            let errors = r.json["errors"] as? [[String: Any]] ?? []
            XCTAssertTrue(errors.contains { $0["code"] as? String == "operator_only" }, "\(r.json)")
        }
        let t = try await get(tenantPath(w.tenantA), w.alice)
        XCTAssertEqual(t.json["quota_bytes"] as? Int, 20000)
        XCTAssertEqual(t.json["ocr_enabled"] as? Bool, false, "abgelehnte Anfrage ändert auch nicht die Texterkennung")
        try await aEq(try await count("dms_tenant_settings"), 0)
    }

    /// Grenzen des Betreibers: Dateigröße höchstens bis zur Obergrenze, Texterkennung nur wenn der Betreiber sie erlaubt.
    func testTenantBoundedByOperator() async throws {
        let w = try await world()
        let tooBig = try await put(tenantPath(w.tenantA), ["max_upload_bytes": 5001], w.alice)
        XCTAssertEqual(tooBig.status, .unprocessableEntity, "\(tooBig.json)")
        XCTAssertTrue((tooBig.json["errors"] as? [[String: Any]] ?? []).contains { $0["field"] as? String == "max_upload_bytes" && $0["code"] as? String == "exceeds_operator_limit" }, "\(tooBig.json)")
        let ocrOn = try await put(tenantPath(w.tenantA), ["ocr_enabled": true], w.alice)
        XCTAssertEqual(ocrOn.status, .unprocessableEntity, "\(ocrOn.json)")
        XCTAssertTrue((ocrOn.json["errors"] as? [[String: Any]] ?? []).contains { $0["code"] as? String == "disabled_by_operator" }, "\(ocrOn.json)")
        let ok = try await put(tenantPath(w.tenantA), ["max_upload_bytes": 5000, "retention_years": 0, "ocr_enabled": false], w.alice)
        XCTAssertEqual(ok.status, .ok, "\(ok.json)")
        // Betreiber senkt die Obergrenze unter den Mandantenwert: wirksam ist der kleinere Wert.
        let lower = try await put(operatorPath, ["max_upload_bytes": 3000, "default_quota_bytes": 20000, "default_retention_years": 6, "ocr_enabled": false], w.alice)
        XCTAssertEqual(lower.status, .ok, "\(lower.json)")
        let t = try await get(tenantPath(w.tenantA), w.alice)
        XCTAssertEqual(t.json["max_upload_bytes"] as? Int, 3000)
        XCTAssertEqual(t.json["max_upload_limit"] as? Int, 3000)
        XCTAssertEqual((t.json["own"] as? [String: Any])?["max_upload_bytes"] as? Int, 5000, "der eigene Wert bleibt sichtbar")
    }

    func testValidation() async throws {
        let w = try await world()
        for body in [["max_upload_bytes": 0], ["max_upload_bytes": -5], ["retention_years": 101], ["retention_years": -1], ["retention_years": "zehn"]] as [[String: Any]] {
            let r = try await put(tenantPath(w.tenantA), body, w.alice)
            XCTAssertEqual(r.status, .unprocessableEntity, "\(body) \(r.json)")
        }
        let op: [String: Any] = ["max_upload_bytes": 0, "default_quota_bytes": 1, "default_retention_years": 1, "ocr_enabled": true]
        for (key, bad) in [("max_upload_bytes", 0), ("default_quota_bytes", -1), ("default_retention_years", 101)] {
            var body = op; body[key] = bad; if key != "max_upload_bytes" { body["max_upload_bytes"] = 1 }
            let r = try await put(operatorPath, body, w.alice)
            XCTAssertEqual(r.status, .unprocessableEntity, "\(key) \(r.json)")
        }
        let unknownTenant = try await put(operatorPath + "/tenants/\(UUID().uuidString)", ["quota_bytes": 1000], w.alice)
        XCTAssertEqual(unknownTenant.status, .notFound)
    }

    /// Mandantentrennung: Einstellungen eines Mandanten wirken nicht auf einen anderen und sind dort nicht lesbar.
    func testTenantIsolation() async throws {
        let w = try await world()
        let other = try await secondTenant(w)
        let bob = try await addUser("owner", handle: "bob", tenant: w.tenantA, by: w.alice)
        try await aEq((try await get(tenantPath(other), bob)).status, .notFound, "fremder Mandant")
        try await aEq((try await put(tenantPath(other), ["retention_years": 1], bob)).status, .notFound)
        let set = try await put(tenantPath(w.tenantA), ["retention_years": 2, "max_upload_bytes": 2000], w.alice)
        XCTAssertEqual(set.status, .ok, "\(set.json)")
        let b = try await get(tenantPath(other), w.alice)
        XCTAssertEqual(b.json["retention_years"] as? Int, 6, "Betreiberstandard, nicht der Wert von Mandant A")
        XCTAssertEqual(b.json["max_upload_bytes"] as? Int, 5000)
        let quotaOnA = try await put(operatorPath + "/tenants/\(w.tenantA)", ["quota_bytes": 7000], w.alice)
        XCTAssertEqual(quotaOnA.status, .ok, "\(quotaOnA.json)")
        try await aEq((try await get(tenantPath(other), w.alice)).json["quota_bytes"] as? Int, 20000)
        try await aEq((try await get(tenantPath(w.tenantA), w.alice)).json["quota_bytes"] as? Int, 7000)
        // Protokoll: jede Änderung steht im Audit-Log, ohne Werte-Inhalte außer Zahlen
        try await aEq(try await count("audit_log", where: "action = 'dms.settings.update' AND tenant_id = '\(w.tenantA)'"), 1)
        try await aEq(try await count("audit_log", where: "action = 'dms.settings.quota_update'"), 1)
    }
}

/// AK-DS-3: Die Werte wirken im Backend (Upload, Quota, Texterkennung, Aufbewahrung) und gelten sofort auf allen Instanzen.
final class DMSSettingsEffectTests: DMSSettingsTestBase {
    func testMaxUploadPerTenantWithinOperatorCap() async throws {
        let w = try await world()
        let ok = try await upload(w.alice, w.tenantA, pdf("eff-1", padding: 3000))
        XCTAssertEqual(ok.status, .created, "\(ok.json)")
        let set = try await put(tenantPath(w.tenantA), ["max_upload_bytes": 2000], w.alice)
        XCTAssertEqual(set.status, .ok, "\(set.json)")
        // Instanz 2 sieht den neuen Wert sofort (kein Zwischenspeicher im Prozess).
        let tooBig = try await upload(w.alice, w.tenantA, pdf("eff-2", padding: 3000), via: app2)
        XCTAssertEqual(tooBig.status, .payloadTooLarge, "\(tooBig.json)")
        XCTAssertEqual(tooBig.problemCode, "payload_too_large")
        let reset = try await put(tenantPath(w.tenantA), ["max_upload_bytes": NSNull()], w.alice)
        XCTAssertEqual(reset.status, .ok)
        XCTAssertEqual(reset.json["max_upload_bytes"] as? Int, 5000, "null = Betreiberwert")
        let again = try await upload(w.alice, w.tenantA, pdf("eff-3", padding: 3000), via: app2)
        XCTAssertEqual(again.status, .created, "\(again.json)")
    }

    func testQuotaPerTenantFromOperator() async throws {
        let w = try await world()
        let other = try await secondTenant(w)
        let set = try await put(operatorPath + "/tenants/\(w.tenantA)", ["quota_bytes": 3000], w.alice)
        XCTAssertEqual(set.status, .ok, "\(set.json)")
        let one = try await upload(w.alice, w.tenantA, pdf("q-1", padding: 2000))
        XCTAssertEqual(one.status, .created, "\(one.json)")
        let two = try await upload(w.alice, w.tenantA, pdf("q-2", padding: 2000), via: app2)
        XCTAssertEqual(two.status, .payloadTooLarge, "\(two.json)")
        XCTAssertEqual(two.problemCode, "storage_quota_exceeded")
        // anderer Mandant: Betreiberstandard
        let o = try await upload(w.alice, other, pdf("q-3", padding: 2000))
        XCTAssertEqual(o.status, .created, "\(o.json)")
        // Betreiber hebt die Grenze an, Zurücksetzen (null) fällt auf den Betreiberstandard zurück
        try await aEq((try await put(operatorPath + "/tenants/\(w.tenantA)", ["quota_bytes": 100_000], w.alice)).status, .ok)
        try await aEq((try await upload(w.alice, w.tenantA, pdf("q-4", padding: 2000))).status, .created)
        let back = try await put(operatorPath + "/tenants/\(w.tenantA)", ["quota_bytes": NSNull()], w.alice)
        XCTAssertEqual(back.json["quota_bytes"] is NSNull, true, "\(back.json)")
        try await aEq((try await get(tenantPath(w.tenantA), w.alice)).json["quota_bytes"] as? Int, 20000)
        // Standardwert des Betreibers senken: gilt für alle ohne eigene Grenze
        let lowered = try await put(operatorPath, ["max_upload_bytes": 5000, "default_quota_bytes": 100, "default_retention_years": 6, "ocr_enabled": false], w.alice)
        XCTAssertEqual(lowered.status, .ok, "\(lowered.json)")
        try await aEq((try await upload(w.alice, other, pdf("q-5", padding: 2000))).problemCode, "storage_quota_exceeded")
    }

    func testOcrSwitchOperatorAndTenant() async throws {
        let w = try await world()
        func ocrJobs() async throws -> Int64 { try await count("jobs", where: "kind = 'dms.ocr'") }
        // Betreiber: aus (.env false) -> kein Auftrag
        try await aEq((try await upload(w.alice, w.tenantA, pdf("ocr-1"))).status, .created)
        try await aEq(try await ocrJobs(), 0)
        // Betreiber schaltet ein: Mandant ohne eigenen Wert bekommt Texterkennung, sofort auch auf Instanz 2
        let on = try await put(operatorPath, ["max_upload_bytes": 5000, "default_quota_bytes": 20000, "default_retention_years": 6, "ocr_enabled": true], w.alice)
        XCTAssertEqual(on.status, .ok, "\(on.json)")
        try await aEq((try await upload(w.alice, w.tenantA, pdf("ocr-2"), via: app2)).status, .created)
        try await aEq(try await ocrJobs(), 1)
        // Mandant schaltet für sich aus
        try await aEq((try await put(tenantPath(w.tenantA), ["ocr_enabled": false], w.alice)).status, .ok)
        try await aEq((try await upload(w.alice, w.tenantA, pdf("ocr-3"))).status, .created)
        try await aEq(try await ocrJobs(), 1)
        // Anderer Mandant ist nicht betroffen
        let other = try await secondTenant(w)
        try await aEq((try await upload(w.alice, other, pdf("ocr-4"))).status, .created)
        try await aEq(try await ocrJobs(), 2)
        // Betreiber schaltet alles aus: auch ein Mandant mit eigenem „an“ bekommt keine Texterkennung
        try await aEq((try await put(tenantPath(w.tenantA), ["ocr_enabled": true], w.alice)).status, .ok)
        try await aEq((try await put(operatorPath, ["max_upload_bytes": 5000, "default_quota_bytes": 20000, "default_retention_years": 6, "ocr_enabled": false], w.alice)).status, .ok)
        try await aEq((try await upload(w.alice, w.tenantA, pdf("ocr-5"))).status, .created)
        try await aEq((try await upload(w.alice, other, pdf("ocr-6"))).status, .created)
        try await aEq(try await ocrJobs(), 2)
        try await aEq((try await get(tenantPath(w.tenantA), w.alice)).json["ocr_enabled"] as? Bool, false)
    }

    func testRetentionYearsFromTenantSetting() async throws {
        let w = try await world()
        let id = (try await newDoc(w.alice, w.tenantA, seed: "ret-1"))["id"] as! String
        let year = Calendar(identifier: .gregorian).component(.year, from: Date())
        let r6 = try await get(base(w.tenantA) + "/documents/\(id)/retention", w.alice)
        XCTAssertEqual(r6.json["retention_until"] as? String, "\(year + 6)-12-31", "Betreiberstandard aus der Übernahme: \(r6.json)")
        try await aEq((try await put(tenantPath(w.tenantA), ["retention_years": 3], w.alice)).status, .ok)
        let r3 = try await get(base(w.tenantA) + "/documents/\(id)/retention", w.alice)
        XCTAssertEqual(r3.json["retention_until"] as? String, "\(year + 3)-12-31", "\(r3.json)")
        XCTAssertEqual(r3.json["retention_source"] as? String, "default")
        try await aEq((try await put(tenantPath(w.tenantA), ["retention_years": 0], w.alice)).status, .ok)
        let none = try await get(base(w.tenantA) + "/documents/\(id)/retention", w.alice)
        try await aTrue(none.json["retention_until"] is NSNull || none.json["retention_until"] == nil, "0 = keine Frist")
        XCTAssertEqual(none.json["retention_source"] as? String, "none")
    }

    /// Operatorübersicht: je Mandant Name, eigene Speichergrenze, wirksame Grenze und belegter Speicher.
    func testOperatorOverviewListsTenants() async throws {
        let w = try await world()
        let other = try await secondTenant(w)
        try await aEq((try await upload(w.alice, w.tenantA, pdf("ov-1", padding: 1000))).status, .created)
        try await aEq((try await put(operatorPath + "/tenants/\(other)", ["quota_bytes": 9000], w.alice)).status, .ok)
        let r = try await get(operatorPath, w.alice)
        let tenants = r.json["tenants"] as? [[String: Any]] ?? []
        XCTAssertEqual(tenants.count, 2, "\(r.json)")
        let a = tenants.first { ($0["id"] as? String)?.lowercased() == w.tenantA.lowercased() }, b = tenants.first { ($0["id"] as? String)?.lowercased() == other.lowercased() }
        XCTAssertTrue(a?["quota_bytes"] is NSNull); XCTAssertEqual(a?["effective_quota_bytes"] as? Int, 20000)
        XCTAssertGreaterThan(a?["used_bytes"] as? Int ?? 0, 1000)
        XCTAssertEqual(b?["quota_bytes"] as? Int, 9000); XCTAssertEqual(b?["effective_quota_bytes"] as? Int, 9000)
        XCTAssertEqual(b?["used_bytes"] as? Int, 0)
        XCTAssertNotNil(a?["name"] as? String)
    }
}
