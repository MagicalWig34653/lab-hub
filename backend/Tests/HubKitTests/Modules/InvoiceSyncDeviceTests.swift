import XCTVapor
import Crypto
import SQLKit
import Fluent
@testable import HubCore
@testable import HubKit
@testable import HubModuleInvoice

/// WP-R4 (Umschaltprobe, U-1 bis U-4 entschieden am 02.12.2026): Gerätebestätigung am Probelauf. Der Hub speichert je Lauf und Gerät Bezeichnung, Zeiten,
/// Schreibstopp und Prüfsumme (nie Belegdaten), wertet sie im Prüfbericht aus (`devices`, `devices_confirmed`, Meldungen) und erzwingt sie nur mit der Betreibereinstellung.
/// Nur synthetische Daten (`contracts/invoice-sync/v1/examples`).
class InvoiceSyncDeviceBase: InvoiceTestBase, @unchecked Sendable {
    private var contract: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../../../contracts/invoice-sync/v1")
    }

    func manifest(tenant: String) throws -> [String: Any] {
        let data = try Data(contentsOf: contract.appendingPathComponent("examples/tenant-a.json"))
        var body = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        body["tenant_id"] = tenant.lowercased()
        return body
    }

    /// Unabhängig vom Hub berechnet: SHA-256 über die sortierten Zeilen `origin_ref:updated_at` (durch Zeilenumbruch getrennt).
    func digest(_ manifest: [String: Any]) throws -> String {
        let docs = try XCTUnwrap(manifest["documents"] as? [[String: Any]])
        let lines = docs.map { "\($0["origin_ref"] as! String):\($0["updated_at"] as! String)" }.sorted()
        return SHA256.hash(data: Data(lines.joined(separator: "\n").utf8)).map { String(format: "%02x", $0) }.joined()
    }

    struct Run { let id: String; let path: String; let token: String; let manifest: [String: Any]; let tenant: String }

    /// Probelauf anlegen und die fehlenden Blobs hochladen (damit `can_commit` allein an den Geräten hängt).
    func startRun(_ w: World, upload: Bool = true) async throws -> Run {
        let token = try await device(w.alice, tenant: w.tenantA)
        let body = try manifest(tenant: w.tenantA)
        let path = base(w.tenantA) + "/sync/runs"
        let run = try await call(app1, .POST, path, json: body, token: token)
        XCTAssertEqual(run.status, .created)
        let id = try XCTUnwrap(run.json["run_id"] as? String)
        if upload {
            let bytes = try Data(contentsOf: contract.appendingPathComponent("examples/attachment.txt"))
            for hash in run.json["missing_blobs"] as? [String] ?? [] {
                try await app1.test(.PUT, path + "/\(id)/blobs/\(hash)", headers: ["Authorization": "Bearer \(token)", "Content-Type": "application/octet-stream"],
                                    body: ByteBuffer(data: bytes)) { response async throws in XCTAssertEqual(response.status, .noContent, response.body.string) }
            }
        }
        return Run(id: id, path: path + "/\(id)", token: token, manifest: body, tenant: w.tenantA)
    }

    func confirm(_ run: Run, ref: UUID = UUID(), name: String = "Synthetic phone", writeStop: Bool = true, digest: String? = nil,
                 via: Application? = nil, token: String? = nil) async throws -> Resp {
        try await call(via ?? app1, .PUT, run.path + "/devices/\(ref.uuidString.lowercased())", json: [
            "device_name": name, "icloud_synced_at": "2026-12-02T10:00:00Z", "last_local_write_at": "2026-12-02T09:58:12Z",
            "write_stop": writeStop, "store_digest": try digest ?? self.digest(run.manifest)
        ], token: token ?? run.token)
    }

    func check(_ run: Run, via: Application? = nil) async throws -> Resp {
        try await call(via ?? app1, .POST, run.path + "/check", token: run.token)
    }

    func issues(_ r: Resp) -> [[String: Any]] { r.json["issues"] as? [[String: Any]] ?? [] }
    func issue(_ r: Resp, _ code: String) -> [String: Any]? { issues(r).first { $0["code"] as? String == code } }
}

final class InvoiceSyncDeviceTests: InvoiceSyncDeviceBase, @unchecked Sendable {
    /// U-2 (Standard): Ohne Gerätebestätigung nur Warnung `device_unconfirmed`; der Wechsel ist möglich, der Bericht nennt `devices_confirmed = 0`.
    func testAKR4Dev1_NoConfirmationIsOnlyAWarningByDefault() async throws {
        let w = try await world()
        let run = try await startRun(w)
        let report = try await check(run)
        XCTAssertEqual(report.json["can_commit"] as? Bool, true)
        XCTAssertEqual(issue(report, "device_unconfirmed")?["severity"] as? String, "warning")
        XCTAssertEqual(report.json["devices_confirmed"] as? Int, 0)
        XCTAssertEqual((report.json["devices"] as? [Any])?.count, 0)
    }

    /// Ein bestätigtes Gerät (Schreibstopp, passende Prüfsumme) entfernt die Warnung; der Bericht zeigt das Gerät. Ein zweiter Aufruf mit gleicher `device_ref` ersetzt den Stand.
    func testAKR4Dev2_ConfirmedDeviceClearsTheWarningAndIsIdempotent() async throws {
        let w = try await world()
        let run = try await startRun(w)
        let ref = UUID()
        for _ in 0..<2 { try await aEq((try await confirm(run, ref: ref)).status, .noContent) }
        let report = try await check(run, via: app2)
        XCTAssertNil(issue(report, "device_unconfirmed"))
        XCTAssertEqual(report.json["can_commit"] as? Bool, true)
        XCTAssertEqual(report.json["devices_confirmed"] as? Int, 1)
        let device = try XCTUnwrap((report.json["devices"] as? [[String: Any]])?.first)
        XCTAssertEqual(device["device_ref"] as? String, ref.uuidString.lowercased())
        XCTAssertEqual(device["write_stop"] as? Bool, true)
        XCTAssertEqual(device["digest_matches"] as? Bool, true)
        XCTAssertEqual(device["device_name"] as? String, "Synthetic phone")
        try await aEq(try await count("invoice_sync_devices"), 1)
    }

    /// U3: Ein zweites Gerät meldet keinen Schreibstopp: blockierend, kein `commit` (409 `sync_blocked`); nach der Bestätigung gelingt er.
    func testAKR4Dev3_DeviceWithoutWriteStopBlocksTheCommit() async throws {
        let w = try await world()
        let run = try await startRun(w)
        try await aEq((try await confirm(run, name: "First")).status, .noContent)
        let second = UUID()
        try await aEq((try await confirm(run, ref: second, name: "Second", writeStop: false)).status, .noContent)
        let report = try await check(run)
        XCTAssertEqual(issue(report, "device_write_stop_missing")?["severity"] as? String, "blocking")
        XCTAssertEqual(report.json["can_commit"] as? Bool, false)
        let blocked = try await call(app2, .POST, run.path + "/commit", json: [
            "manifest_sha256": report.json["manifest_sha256"] as! String, "report_sha256": report.json["report_sha256"] as! String
        ], token: run.token, headers: ["Idempotency-Key": "k-blocked"])
        XCTAssertEqual(blocked.status, .conflict)
        XCTAssertEqual(blocked.problemCode, "sync_blocked")
        try await aEq(try await count("invoice_documents"), 0)

        try await aEq((try await confirm(run, ref: second, name: "Second")).status, .noContent)
        let again = try await check(run)
        XCTAssertNil(issue(again, "device_write_stop_missing"))
        let done = try await call(app1, .POST, run.path + "/commit", json: [
            "manifest_sha256": again.json["manifest_sha256"] as! String, "report_sha256": again.json["report_sha256"] as! String
        ], token: run.token, headers: ["Idempotency-Key": "k-ok"])
        XCTAssertEqual(done.status, .ok, "\(done.json)")
        XCTAssertEqual(done.json["devices_confirmed"] as? Int, 2)
        try await aEq(try await count("invoice_documents"), 2)
        // Die Bestätigungen verfallen mit dem Lauf; der Abschlussbeleg hält nur die Zählung (U-4).
        try await aEq(try await count("invoice_sync_devices"), 0)
    }

    /// U4: Ein Gerät hat nach dem Einfrieren geschrieben (andere Prüfsumme): `device_store_differs` blockiert, auch bei gesetztem Schreibstopp.
    func testAKR4Dev4_DifferentStoreDigestBlocks() async throws {
        let w = try await world()
        let run = try await startRun(w)
        try await aEq((try await confirm(run, digest: String(repeating: "a", count: 64))).status, .noContent)
        let report = try await check(run)
        XCTAssertEqual(issue(report, "device_store_differs")?["severity"] as? String, "blocking")
        XCTAssertEqual(report.json["can_commit"] as? Bool, false)
        XCTAssertEqual(((report.json["devices"] as? [[String: Any]])?.first)?["digest_matches"] as? Bool, false)
    }

    /// Eingabeprüfung: unbekannte Felder, falsche Typen, ungültige Referenz, Prüfsumme und Zeiten sind 4xx ohne Speicherung.
    func testAKR4Dev5_InvalidInputIsRejectedWithoutStoring() async throws {
        let w = try await world()
        let run = try await startRun(w)
        let ref = UUID().uuidString.lowercased()
        let good: [String: Any] = ["device_name": "Synthetic", "icloud_synced_at": "2026-12-02T10:00:00Z", "last_local_write_at": "2026-12-02T09:58:12Z",
                                   "write_stop": true, "store_digest": try digest(run.manifest)]
        var bad: [[String: Any]] = [
            good.merging(["extra": 1]) { $1 }, good.merging(["write_stop": "yes"]) { $1 }, good.merging(["store_digest": "XYZ"]) { $1 },
            good.merging(["icloud_synced_at": "gestern"]) { $1 }, good.merging(["device_name": String(repeating: "x", count: 101)]) { $1 },
            good.merging(["device_name": ""]) { $1 }
        ]
        var missing = good; missing.removeValue(forKey: "store_digest"); bad.append(missing)
        for body in bad {
            let r = try await call(app1, .PUT, run.path + "/devices/\(ref)", json: body, token: run.token)
            XCTAssertTrue((400..<500).contains(Int(r.status.code)), "\(body) -> \(r.status)")
        }
        let notUUID = try await call(app1, .PUT, run.path + "/devices/not-a-uuid", json: good, token: run.token)
        XCTAssertEqual(notUUID.status, .notFound)
        try await aEq(try await count("invoice_sync_devices"), 0)
    }

    /// U7: Mitglied 403, Sitzung statt Gerätetoken `sync_device_required`, fremder Mandant und unbekannter Lauf 404, widerrufenes Token 401.
    func testAKR4Dev6_OnlyTheRightDeviceTokenMayConfirm() async throws {
        let w = try await world()
        let run = try await startRun(w)
        let member = try await addUser("member", handle: "member", tenant: w.tenantA, by: w.alice)
        let memberToken = try await device(member, tenant: w.tenantA)
        try await aEq((try await confirm(run, token: memberToken)).status, .forbidden)
        try await aEq((try await confirm(run, token: w.alice.token)).problemCode, "sync_device_required")
        let second = try await call(app1, .POST, "api/v1/tenants", json: ["name": "Synthetic other tenant"], token: w.alice.token)
        let other = try XCTUnwrap(second.json["id"] as? String)
        try await setModule(other, true, by: w.alice)
        let otherToken = try await device(w.alice, tenant: other)
        let foreign = try await call(app2, .PUT, base(other) + "/sync/runs/\(run.id)/devices/\(UUID().uuidString.lowercased())", json: [
            "device_name": "x", "icloud_synced_at": "2026-12-02T10:00:00Z", "last_local_write_at": "2026-12-02T09:58:12Z",
            "write_stop": true, "store_digest": try digest(run.manifest)
        ], token: otherToken)
        XCTAssertEqual(foreign.status, .notFound)
        let unknown = try await call(app1, .PUT, base(w.tenantA) + "/sync/runs/\(UUID())/devices/\(UUID())", json: [
            "device_name": "x", "icloud_synced_at": "2026-12-02T10:00:00Z", "last_local_write_at": "2026-12-02T09:58:12Z",
            "write_stop": true, "store_digest": try digest(run.manifest)
        ], token: run.token)
        XCTAssertEqual(unknown.status, .notFound)
        try await aEq(try await count("invoice_sync_devices"), 0)
        _ = try await call(app1, .DELETE, "api/v1/auth/device-tokens/current", token: run.token)
        try await aEq((try await confirm(run)).status, .unauthorized)
    }

    /// U13/U-4: Läuft der Lauf ab, antwortet die Route `410 sync_expired`, der Sweep entfernt die Bestätigungen, und ein neues Einreichen startet ohne alte Bestätigung.
    func testAKR4Dev7_ConfirmationsExpireWithTheRun() async throws {
        let w = try await world()
        let run = try await startRun(w)
        try await aEq((try await confirm(run)).status, .noContent)
        try await db.raw("UPDATE invoice_sync_runs SET expires_at = now() - interval '1 second' WHERE id = \(bind: UUID(uuidString: run.id)!)").run()
        try await aEq((try await confirm(run)).status, .gone)
        try await InvoiceImportRoutes.sweepExpired(on: db)
        try await aEq(try await count("invoice_sync_devices"), 0)

        // Auch ohne Sweep: erneutes Einreichen eines abgelaufenen Laufs verwirft die alte Bestätigung.
        let again = try await call(app2, .POST, run.path.replacingOccurrences(of: "/\(run.id)", with: ""), json: run.manifest, token: run.token)
        XCTAssertEqual(again.json["devices_confirmed"] as? Int, 0)
        try await aEq((try await confirm(run, via: app2)).status, .noContent)
        try await db.raw("UPDATE invoice_sync_runs SET expires_at = now() - interval '1 second' WHERE id = \(bind: UUID(uuidString: run.id)!)").run()
        let resubmit = try await call(app1, .POST, run.path.replacingOccurrences(of: "/\(run.id)", with: ""), json: run.manifest, token: run.token)
        XCTAssertEqual(resubmit.json["devices_confirmed"] as? Int, 0)
        try await aEq(try await count("invoice_sync_devices"), 0)
    }

    /// Nach dem Commit nimmt der Lauf keine Bestätigung mehr an (409 `sync_committed`).
    func testAKR4Dev8_CommittedRunRejectsConfirmations() async throws {
        let w = try await world()
        let run = try await startRun(w)
        try await aEq((try await confirm(run)).status, .noContent)
        let report = try await check(run)
        let done = try await call(app1, .POST, run.path + "/commit", json: [
            "manifest_sha256": report.json["manifest_sha256"] as! String, "report_sha256": report.json["report_sha256"] as! String
        ], token: run.token, headers: ["Idempotency-Key": "k-1"])
        XCTAssertEqual(done.status, .ok, "\(done.json)")
        let late = try await confirm(run)
        XCTAssertEqual(late.status, .conflict)
        XCTAssertEqual(late.problemCode, "sync_committed")
    }

    /// Die Migration `invoice_040_sync_devices` lässt sich zurücknehmen und wieder anwenden.
    func testAKR4Dev9_MigrationRevertsAndPreparesAgain() async throws {
        let m = try XCTUnwrap(InvoiceModule().migrations.first { $0.name == "invoice_040_sync_devices" } as? any AsyncMigration), database = app1.db(.psql)
        try await m.revert(on: database)
        try await aEq(try await scalar("SELECT to_regclass('invoice_sync_devices') IS NULL AS v", as: Bool.self), true)
        try await m.prepare(on: database)
        try await aEq(try await scalar("SELECT to_regclass('invoice_sync_devices') IS NOT NULL AS v", as: Bool.self), true)
    }
}

/// U-2 (Pflicht per Betreibereinstellung `INVOICE_SYNC_REQUIRE_DEVICE_CONFIRMATION`).
final class InvoiceSyncDeviceRequiredTests: InvoiceSyncDeviceBase, @unchecked Sendable {
    override var testModules: [any HubModule] {
        [InvoiceModule(environment: ["INVOICE_SYNC_REQUIRE_DEVICE_CONFIRMATION": "true"])]
    }

    func testAKR4Dev10_RequiredSettingMakesMissingConfirmationBlocking() async throws {
        let w = try await world()
        let run = try await startRun(w)
        let report = try await check(run)
        XCTAssertEqual(issue(report, "device_unconfirmed")?["severity"] as? String, "blocking")
        XCTAssertEqual(report.json["can_commit"] as? Bool, false)
        try await aEq((try await confirm(run)).status, .noContent)
        let after = try await check(run, via: app2)
        XCTAssertNil(issue(after, "device_unconfirmed"))
        XCTAssertEqual(after.json["can_commit"] as? Bool, true)
    }

    func testAKR4Dev11_SettingParsing() {
        XCTAssertTrue(InvoiceModule(environment: ["INVOICE_SYNC_REQUIRE_DEVICE_CONFIRMATION": "1"]).requireDeviceConfirmation)
        XCTAssertTrue(InvoiceModule(environment: ["INVOICE_SYNC_REQUIRE_DEVICE_CONFIRMATION": "TRUE"]).requireDeviceConfirmation)
        XCTAssertFalse(InvoiceModule(environment: ["INVOICE_SYNC_REQUIRE_DEVICE_CONFIRMATION": "no"]).requireDeviceConfirmation)
        XCTAssertFalse(InvoiceModule(environment: [:]).requireDeviceConfirmation)
    }
}
