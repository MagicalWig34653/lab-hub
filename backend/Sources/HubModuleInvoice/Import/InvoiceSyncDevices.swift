import Vapor
import Fluent
import SQLKit
import HubCore

// WP-R4 (Umschaltprobe, U-1..U-4 entschieden am 02.12.2026, docs/UMSCHALTPROBE-ENTWURF.md): Gerätebestätigung am Probelauf.
// Der Hub weiß nicht, ob ein anderes Gerät noch über iCloud schreibt. Die App meldet je beteiligtem Gerät Schreibstopp und Prüfsumme des lokalen Bestands;
// der Hub speichert nur Bezeichnung, Zeiten, Flag und Prüfsumme (nie Belegdaten), wertet sie im Prüfbericht aus und erzwingt sie nur mit der Betreibereinstellung
// `INVOICE_SYNC_REQUIRE_DEVICE_CONFIRMATION`. Die Bestätigungen verfallen mit dem Lauf (24 h) und werden beim Commit entfernt.

/// Modulmigration (`schema_version` unverändert), Expand-only, Revert vorhanden.
struct CreateInvoiceSyncDevices: AsyncMigration {
    let name = "invoice_040_sync_devices"

    func prepare(on db: any Database) async throws {
        try await run(db, [
            """
            CREATE TABLE invoice_sync_devices (
              tenant_id uuid NOT NULL, run_id uuid NOT NULL, device_ref uuid NOT NULL,
              device_name text NOT NULL CHECK (char_length(device_name) BETWEEN 1 AND 100),
              icloud_synced_at text NOT NULL, last_local_write_at text NOT NULL,
              write_stop boolean NOT NULL, store_digest text NOT NULL CHECK (store_digest ~ '^[0-9a-f]{64}$'),
              updated_at timestamptz NOT NULL DEFAULT now(),
              PRIMARY KEY (tenant_id, run_id, device_ref),
              FOREIGN KEY (tenant_id, run_id) REFERENCES invoice_sync_runs (tenant_id, id) ON DELETE CASCADE)
            """
        ])
    }

    func revert(on db: any Database) async throws {
        try await run(db, ["DROP TABLE invoice_sync_devices"])
    }
}

enum InvoiceSyncDevices {
    static let maxDevicesPerRun = 20

    struct Device: Codable, Equatable, Sendable {
        let device_ref: String
        let device_name: String
        let icloud_synced_at: String
        let last_local_write_at: String
        let write_stop: Bool
        let digest_matches: Bool
    }

    /// SHA-256 über die sortierten Zeilen `origin_ref:updated_at` des Manifests (durch Zeilenumbruch getrennt): der Bestand, den jedes Gerät nach vollständigem iCloud-Abgleich hat.
    static func expectedDigest(_ manifest: InvoiceImportManifest) -> String {
        let lines = manifest.documents.map { "\($0.fields.origin_ref):\($0.fields.updated_at)" }.sorted()
        return InvoiceValidation.sha256([Data(lines.joined(separator: "\n").utf8)])
    }

    static func load(_ manifest: InvoiceImportManifest, run: UUID, on db: any SQLDatabase) async throws -> [Device] {
        let expected = expectedDigest(manifest)
        return try await db.raw("""
            SELECT device_ref, device_name, icloud_synced_at, last_local_write_at, write_stop, store_digest FROM invoice_sync_devices
            WHERE tenant_id = \(bind: manifest.tenant) AND run_id = \(bind: run) ORDER BY device_ref
            """).all().map { row in
            Device(device_ref: try row.decode(column: "device_ref", as: UUID.self).uuidString.lowercased(),
                   device_name: try row.decode(column: "device_name", as: String.self),
                   icloud_synced_at: try row.decode(column: "icloud_synced_at", as: String.self),
                   last_local_write_at: try row.decode(column: "last_local_write_at", as: String.self),
                   write_stop: try row.decode(column: "write_stop", as: Bool.self),
                   digest_matches: try row.decode(column: "store_digest", as: String.self) == expected)
        }
    }

    /// Meldungen und Zählung. Ohne gemeldetes Gerät: `device_unconfirmed` (Warnung, mit Betreibereinstellung blockierend). Ein Gerät ohne Schreibstopp oder mit abweichendem Bestand blockiert immer.
    static func evaluate(_ devices: [Device], required: Bool) -> (issues: [InvoiceImportIssue], confirmed: Int) {
        var issues = [InvoiceImportIssue]()
        if devices.isEmpty {
            issues.append(.init(severity: required ? "blocking" : "warning", code: "device_unconfirmed", field: "devices"))
        }
        for device in devices {
            if !device.write_stop {
                issues.append(.init(severity: "blocking", code: "device_write_stop_missing", field: "devices.\(device.device_ref)"))
            }
            if !device.digest_matches {
                issues.append(.init(severity: "blocking", code: "device_store_differs", field: "devices.\(device.device_ref)"))
            }
        }
        return (issues, devices.filter { $0.write_stop && $0.digest_matches }.count)
    }

    /// `PUT sync/runs/{id}/devices/{device_ref}`: ersetzt den Stand dieses Geräts am Lauf (idempotent).
    static func confirm(_ req: Request) async throws -> Response {
        let access = try InvoiceImportRoutes.Access(req)
        let id = try InvoiceValidation.id(req)
        guard let ref = req.parameters.get("device_ref", as: UUID.self) else { throw InvoiceError.notFound }
        let input = try InvoiceValidation.body(req)
        let keys: Set<String> = ["device_name", "icloud_synced_at", "last_local_write_at", "write_stop", "store_digest"]
        guard Set(input.keys) == keys else { throw InvoiceError.invalid("body") }
        guard case .string(let name) = input["device_name"], (1...100).contains(name.unicodeScalars.count) else { throw InvoiceError.invalid("device_name") }
        guard case .string(let synced) = input["icloud_synced_at"], isTimestamp(synced) else { throw InvoiceError.invalid("icloud_synced_at") }
        guard case .string(let wrote) = input["last_local_write_at"], isTimestamp(wrote) else { throw InvoiceError.invalid("last_local_write_at") }
        guard case .bool(let stop) = input["write_stop"] else { throw InvoiceError.invalid("write_stop") }
        guard case .string(let digest) = input["store_digest"], digest.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil else {
            throw InvoiceError.invalid("store_digest")
        }
        return try await invoiceTransaction(req.db) { db in
            try await access.recheck(on: db)
            let run = try await InvoiceImportRoutes.requireRun(access.tenant, id: id, lock: true, on: db)
            _ = try run.pendingManifest()   // 409 sync_committed, 410 sync_expired
            let known = try await db.raw("""
                SELECT 1 FROM invoice_sync_devices WHERE tenant_id = \(bind: access.tenant) AND run_id = \(bind: id) AND device_ref = \(bind: ref)
                """).first() != nil
            if !known {
                let count = try await db.raw("SELECT count(*)::int AS n FROM invoice_sync_devices WHERE tenant_id = \(bind: access.tenant) AND run_id = \(bind: id)")
                    .first()?.decode(column: "n", as: Int.self) ?? 0
                guard count < maxDevicesPerRun else { throw InvoiceError.invalid("device_ref", "too_many_devices") }
            }
            try await db.raw("""
                INSERT INTO invoice_sync_devices (tenant_id, run_id, device_ref, device_name, icloud_synced_at, last_local_write_at, write_stop, store_digest)
                VALUES (\(bind: access.tenant), \(bind: id), \(bind: ref), \(bind: name), \(bind: synced), \(bind: wrote), \(bind: stop), \(bind: digest))
                ON CONFLICT (tenant_id, run_id, device_ref) DO UPDATE SET device_name = EXCLUDED.device_name, icloud_synced_at = EXCLUDED.icloud_synced_at,
                  last_local_write_at = EXCLUDED.last_local_write_at, write_stop = EXCLUDED.write_stop, store_digest = EXCLUDED.store_digest, updated_at = now()
                """).run()
            return Response(status: .noContent)
        }
    }

    private static func isTimestamp(_ value: String) -> Bool {
        value.count <= 40 && value.range(of: "^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(\\.[0-9]{1,9})?Z$", options: .regularExpression) != nil
            && InvoiceImportManifest.validTimestamp(value)
    }
}
