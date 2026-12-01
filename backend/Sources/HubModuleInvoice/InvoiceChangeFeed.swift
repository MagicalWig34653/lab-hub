import Vapor
import Fluent
import SQLKit
import HubCore

/// WP-R4c (Teil 1, AB2 für das Rechnungsmodul): `GET sync/changes?cursor=&limit=`. Pro Mandant geordnete Einträge (Art, Hub-ID, Revision, Operation) und ein opaker Cursor
/// (RECHNUNGS-SYNC.md Abschnitt 4). Der Cursor bindet an den Mandanten; Eintrag und Nutzdaten entstehen in einer einzigen Abfrage, also aus demselben Datenbankstand.
enum InvoiceChangeFeed {
    static let defaultLimit = 100, maxLimit = 200

    static func encode(tenant: UUID, seq: Int64) -> String {
        Data("c1:\(tenant.uuidString.lowercased()):\(seq)".utf8).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    static func decode(_ cursor: String, tenant: UUID) throws -> Int64 {
        var text = cursor.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while text.count % 4 != 0 { text += "=" }
        guard let data = Data(base64Encoded: text), let raw = String(data: data, encoding: .utf8) else { throw invalid }
        let parts = raw.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0] == "c1", parts[1] == Substring(tenant.uuidString.lowercased()), let seq = Int64(parts[2]), seq >= 0 else { throw invalid }
        return seq
    }

    private static var invalid: HubError { HubError(.badRequest, "invalid_cursor") }

    static func list(_ req: Request) async throws -> Response {
        let tenant = try req.requireTenant().tenantID
        let limit: Int
        if let raw: String = req.query["limit"] {
            guard let n = Int(raw), (1...maxLimit).contains(n) else { throw HubError(.badRequest, "invalid_limit") }
            limit = n
        } else { limit = defaultLimit }
        let after: Int64 = try (req.query["cursor"] as String?).map { try decode($0, tenant: tenant) } ?? 0
        let out: String = try await invoiceTransaction(req.db) { s in
            let rows = try await s.raw("""
                SELECT c.seq, upper(c.object_id::text) AS id, c.rev, c.op,
                  CASE WHEN c.op = 'upsert' THEN (SELECT \(unsafeRaw: InvoiceDocuments.fullJSON) FROM invoice_documents r WHERE r.tenant_id = c.tenant_id AND r.id = c.object_id) END AS data
                FROM invoice_changes c WHERE c.tenant_id = \(bind: tenant) AND c.seq > \(bind: after) ORDER BY c.seq LIMIT \(bind: limit + 1)
                """).all()
            var items: [String] = []
            var last = after
            for row in rows.prefix(limit) {
                last = try row.decode(column: "seq", as: Int64.self)
                let id = try row.decode(column: "id", as: String.self), rev = try row.decode(column: "rev", as: Int32.self), op = try row.decode(column: "op", as: String.self)
                var item = "{\"kind\":\"document\",\"id\":\"\(id)\",\"rev\":\(rev),\"op\":\"\(op)\""
                if let data = try row.decode(column: "data", as: String?.self) { item += ",\"data\":\(data)" }
                items.append(item + "}")
            }
            return "{\"items\":[\(items.joined(separator: ","))],\"next_cursor\":\"\(encode(tenant: tenant, seq: last))\",\"has_more\":\(rows.count > limit)}"
        }
        return invoiceJSONResponse(out, status: .ok)
    }

    /// Platzhalter (WP-R4c Teil 2, rot vor Umsetzung).
    @discardableResult
    static func purgeDeleteMarkers(retentionDays: Int, on db: any SQLDatabase) async throws -> Int { 0 }
}
