import Vapor
import Fluent
import SQLKit
import HubCore

/// WP-AB2: `GET dms/sync/changes?cursor=&limit=&kinds=` für den Zwischenstand der App. Cursor, Seitenform und Aufräumen wie beim Rechnungs-Feed (`ChangeFeed`).
/// Alle Arten stehen unter `dms.document.read` (wie die Leserouten); Mandant und Modulschalter prüft die Modulroute.
/// Die Nutzdaten sind die der Leserouten. Der Korrespondent bleibt eine ID; Name und Rechte kommen aus der Kontaktroute (Umbenennen meldet das Dokument erneut).
enum DMSChangeFeed {
    static let feed = ChangeFeed(prefix: "d1", log: "dms_changes", counters: "dms_change_counters")
    /// Art -> Segment der Stammdatenroute (`DMSMasterSpec`).
    static let masterSegments = ["type": "types", "tag_group": "tag-groups", "tag": "tags", "storage_path": "storage-paths", "custom_field": "custom-fields"]
    static let allKinds = ["document", "type", "tag_group", "tag", "storage_path", "custom_field", "folder"]

    static func retentionDays(_ environment: [String: String]) -> Int { ChangeFeed.retentionDays(environment["DMS_CHANGE_RETENTION_DAYS"]) }

    static func list(_ req: Request) async throws -> Response {
        let tenant = try req.requireTenant().tenantID
        let query = try feed.query(req, tenant: tenant, all: allKinds, readable: allKinds)
        let out: String = try await dmsTransaction(req.db) { _, s in
            // Log und Nutzdaten aus demselben Datenbankstand: ein Eintrag kann nicht zwischen den Abfragen verschwinden.
            try await s.raw("SET TRANSACTION ISOLATION LEVEL REPEATABLE READ").run()
            let purged = try await feed.purged(tenant: tenant, after: query.after, on: s)
            let rows = try await s.raw("""
                SELECT seq, kind, object_id, rev, op FROM dms_changes
                WHERE tenant_id = \(bind: tenant) AND seq > \(bind: query.after) AND kind = ANY(\(bind: query.kinds)::text[])
                ORDER BY seq LIMIT \(bind: query.limit + 1)
                """).all()
            var entries: [ChangeFeed.Entry] = []
            for row in rows {
                let kind = try row.decode(column: "kind", as: String.self), id = try row.decode(column: "object_id", as: UUID.self)
                let op = try row.decode(column: "op", as: String.self)
                // shortcut: ein Dokument kostet mehrere Abfragen (Seite höchstens 200); wird der Erstabgleich zu langsam, `DMSDocuments.load` für mehrere IDs bauen.
                let data = op == "upsert" && entries.count < query.limit ? try await payload(kind: kind, id: id, tenant: tenant, on: s) : nil
                entries.append(.init(seq: try row.decode(column: "seq", as: Int64.self), kind: kind, id: id.uuidString,
                                     rev: try row.decode(column: "rev", as: Int32.self), op: op, data: data))
            }
            return feed.body(tenant: tenant, query: query, rows: entries, purged: purged)
        }
        return DMSMasterSpec.jsonResponse(out, status: .ok)
    }

    private static func payload(kind: String, id: UUID, tenant: UUID, on s: any SQLDatabase) async throws -> String? {
        if kind == "document" {
            return try await DMSDocuments.load(id, tenant: tenant, on: s).map { String(decoding: try JSONEncoder().encode($0), as: UTF8.self) }
        }
        if kind == "folder" { return try await DMSFolders.feedRow(id, tenant: tenant, on: s) }
        guard let spec = DMSMasterSpec.all.first(where: { $0.segment == masterSegments[kind] }) else { return nil }
        return try await spec.row(id, tenant: tenant, on: s)
    }
}
