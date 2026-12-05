import Vapor
import SQLKit

/// Gemeinsamer Teil der Änderungs-Feeds der Module (WP-R4c, WP-AB2): Cursor, Parameter, Seitenform, Cursor-Ablauf und Aufräumen der Löschmarker.
/// Jedes Modul führt sein eigenes Log (`log`: je Objekt nur der neueste Eintrag, Folgenummer erst beim COMMIT) und seine Zählerzeile je Mandant (`counters`);
/// die Tabellennamen sind feste Werte des Moduls, nie Eingabe.
package struct ChangeFeed: Sendable {
    package static let defaultLimit = 100, maxLimit = 200

    package let prefix: String
    let log: String
    let counters: String

    package init(prefix: String, log: String, counters: String) {
        self.prefix = prefix; self.log = log; self.counters = counters
    }

    /// Opaker Cursor, an Feed (`prefix`) und Mandant gebunden.
    package func encode(tenant: UUID, seq: Int64) -> String {
        Data("\(prefix):\(tenant.uuidString.lowercased()):\(seq)".utf8).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    package func decode(_ cursor: String, tenant: UUID) throws -> Int64 {
        let invalid = HubError(.badRequest, "invalid_cursor")
        var text = cursor.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while text.count % 4 != 0 { text += "=" }
        guard let data = Data(base64Encoded: text), let raw = String(data: data, encoding: .utf8) else { throw invalid }
        let parts = raw.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0] == Substring(prefix), parts[1] == Substring(tenant.uuidString.lowercased()), let seq = Int64(parts[2]), seq >= 0 else { throw invalid }
        return seq
    }

    package struct Query: Sendable {
        package let limit: Int
        package let kinds: [String]
        package let after: Int64
    }

    /// `limit`, `kinds`, `cursor`. Ohne `kinds` die lesbaren Arten; eine ausdrücklich verlangte, nicht lesbare Art ergibt 403 ohne Daten
    /// (ein Cursor deckt alle Arten ab, still ausgelassene Arten wären ein Datenloch).
    package func query(_ req: Request, tenant: UUID, all: [String], readable: [String]) throws -> Query {
        let limit: Int
        if let raw: String = req.query["limit"] {
            guard let n = Int(raw), (1...Self.maxLimit).contains(n) else { throw HubError(.badRequest, "invalid_limit") }
            limit = n
        } else { limit = Self.defaultLimit }
        let kinds: [String]
        if let raw: String = req.query["kinds"] {
            let parts = raw.split(separator: ",", omittingEmptySubsequences: false).map(String.init)
            guard !parts.isEmpty, parts.allSatisfy(all.contains) else { throw HubError(.badRequest, "invalid_kinds") }
            guard parts.allSatisfy(readable.contains) else { throw HubError(.forbidden, "forbidden") }
            kinds = parts
        } else { kinds = readable }
        let after: Int64 = try (req.query["cursor"] as String?).map { try decode($0, tenant: tenant) } ?? 0
        return Query(limit: limit, kinds: kinds, after: after)
    }

    /// Höchste Folgenummer eines entfernten Löschmarkers. Ein Cursor davor könnte Löschungen verpassen (410, Client beginnt ohne Cursor neu); Cursor 0 ist der Neubeginn.
    package func purged(tenant: UUID, after: Int64, on s: any SQLDatabase) async throws -> Int64 {
        let purged = try await s.raw("SELECT purged_seq FROM \(unsafeRaw: counters) WHERE tenant_id = \(bind: tenant)").first()?.decode(column: "purged_seq", as: Int64.self) ?? 0
        if after > 0, after < purged { throw HubError(.gone, "cursor_expired") }
        return purged
    }

    package struct Entry: Sendable {
        package let seq: Int64
        package let kind: String
        package let id: String
        package let rev: Int32
        package let op: String
        /// Nutzdaten als JSON, nur bei `upsert`.
        package let data: String?
        package init(seq: Int64, kind: String, id: String, rev: Int32, op: String, data: String?) {
            self.seq = seq; self.kind = kind; self.id = id; self.rev = rev; self.op = op; self.data = data
        }
    }

    /// Antwort aus bis zu `limit + 1` Einträgen in Folgenummern-Reihenfolge.
    package func body(tenant: UUID, query: Query, rows: [Entry], purged: Int64) -> String {
        var items: [String] = []
        var last = query.after
        for row in rows.prefix(query.limit) {
            last = row.seq
            var item = "{\"kind\":\"\(row.kind)\",\"id\":\"\(row.id)\",\"rev\":\(row.rev),\"op\":\"\(row.op)\""
            if let data = row.data { item += ",\"data\":\(data)" }
            items.append(item + "}")
        }
        let more = rows.count > query.limit
        // Ist nichts mehr übrig, steht der Cursor am Kopf des Logs: auch hinter entfernten Löschmarkern.
        let next = more ? last : max(last, purged)
        return "{\"items\":[\(items.joined(separator: ","))],\"next_cursor\":\"\(encode(tenant: tenant, seq: next))\",\"has_more\":\(more)}"
    }

    /// Aufbewahrung der Löschmarker in Tagen (7 bis 3650, Standard 90).
    package static func retentionDays(_ value: String?) -> Int {
        value.flatMap(Int.init).map { min(max($0, 7), 3650) } ?? 90
    }

    /// Entfernt Löschmarker, die älter als `retentionDays` sind, und merkt je Mandant die höchste entfernte Folgenummer (`purged_seq`). Sperrt die Zählerzeile des Mandanten
    /// vor dem Löschen (gleiche Reihenfolge wie die Schreiber beim COMMIT: erst Zähler, dann Log), damit kein Sperrzyklus entsteht. Rückgabe: Anzahl entfernter Marker.
    @discardableResult
    package func purgeDeleteMarkers(retentionDays: Int, on db: any SQLDatabase) async throws -> Int {
        let rows = try await db.raw("""
            WITH due AS MATERIALIZED (
              SELECT c.tenant_id FROM \(unsafeRaw: counters) c
              WHERE EXISTS (SELECT 1 FROM \(unsafeRaw: log) x WHERE x.tenant_id = c.tenant_id AND x.op = 'delete' AND x.changed_at < now() - make_interval(days => \(bind: retentionDays)::int))
              ORDER BY c.tenant_id FOR UPDATE OF c
            ), gone AS (
              DELETE FROM \(unsafeRaw: log) x USING due WHERE x.tenant_id = due.tenant_id AND x.op = 'delete' AND x.changed_at < now() - make_interval(days => \(bind: retentionDays)::int)
              RETURNING x.tenant_id, x.seq
            ), top AS (
              SELECT tenant_id, max(seq) AS seq FROM gone GROUP BY tenant_id
            ), marked AS (
              UPDATE \(unsafeRaw: counters) c SET purged_seq = greatest(c.purged_seq, top.seq) FROM top WHERE c.tenant_id = top.tenant_id RETURNING 1
            )
            SELECT (SELECT count(*) FROM gone)::int AS n, (SELECT count(*) FROM marked)::int AS m
            """).all()
        return Int(try rows.first?.decode(column: "n", as: Int32.self) ?? 0)
    }
}
