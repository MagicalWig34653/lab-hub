import SQLKit
import Vapor

/// One page of a sorted and filtered table over all entries, with the number of hits behind every filter value (card 841EB776).
/// Callers describe the rows and the filters; the database does the rest in one statement, so items, total and counts belong together.
package struct TableQuery {
    /// Which part of the table the caller wants. Routes read it from the query string, tools from their arguments.
    package struct Page: Sendable {
        package static let defaultLimit = 1_000, maxLimit = 1_000
        package var sort: String?
        package var descending: Bool?
        package var limit: Int
        package var offset: Int
        package var facets: Bool

        package init(sort: String? = nil, descending: Bool? = nil, limit: Int? = nil, offset: Int? = nil, facets: Bool = false) throws {
            let limit = limit ?? Self.defaultLimit, offset = offset ?? 0
            guard (1...Self.maxLimit).contains(limit) else { throw HubError.invalid("limit") }
            guard (0...1_000_000).contains(offset) else { throw HubError.invalid("offset") }
            self.sort = sort; self.descending = descending; self.limit = limit; self.offset = offset; self.facets = facets
        }

        /// `sort`, `order` (asc, desc), `limit`, `offset`, `facets`.
        package init(_ req: Request) throws {
            func number(_ name: String) throws -> Int? {
                guard let raw: String = req.query[name] else { return nil }
                guard let value = Int(raw) else { throw HubError.invalid(name) }
                return value
            }
            var descending: Bool?
            if let order: String = req.query["order"] {
                guard order == "asc" || order == "desc" else { throw HubError.invalid("order") }
                descending = order == "desc"
            }
            try self.init(sort: req.query["sort"], descending: descending, limit: try number("limit"), offset: try number("offset"),
                          facets: req.query[String.self, at: "facets"] == "true")
        }
    }

    /// A filter the caller set. `facet` names the value list it belongs to: its counts leave this filter out, so a second value can still be chosen.
    package struct Filter {
        package let facet: String?
        package let condition: SQLQueryString
        package init(_ facet: String?, _ condition: SQLQueryString) { self.facet = facet; self.condition = condition }
    }

    /// A value list: `value` and `label` are columns of the rows.
    package struct Facet {
        package let name: String, value: String, label: String
        package init(_ name: String, value: String, label: String? = nil) { self.name = name; self.value = value; self.label = label ?? value }
    }

    package var rows: SQLQueryString
    package var filters: [Filter]
    /// Sort keys of the API mapped to expressions over the columns of `rows`.
    package let sorts: [String: String]
    package let defaultSort: (key: String, descending: Bool)
    /// Order between equal values; must end in `id`.
    package let tiebreak: String
    package let facets: [Facet]

    package init(rows: SQLQueryString, filters: [Filter], sorts: [String: String], defaultSort: (String, Bool), tiebreak: String, facets: [Facet]) {
        self.rows = rows; self.filters = filters; self.sorts = sorts; self.defaultSort = defaultSort; self.tiebreak = tiebreak; self.facets = facets
    }

    /// `{"items":[…],"total":n,"has_more":b,"next_offset":n,"facets":{…}}`. `item` is a JSON expression over the alias `r` of `table`.
    package func json(page: Page, item: SQLQueryString, table: String, on s: any SQLDatabase) async throws -> String {
        let key = page.sort ?? defaultSort.key
        guard let column = sorts[key] else { throw HubError.invalid("sort") }
        let descending = page.descending ?? (page.sort == nil ? defaultSort.descending : false)
        let order = "\(column) \(descending ? "DESC" : "ASC") NULLS LAST, \(tiebreak)"

        var q: SQLQueryString = "WITH base AS MATERIALIZED (SELECT r.*"
        for (index, filter) in filters.enumerated() {
            q += ", coalesce(("
            q += filter.condition
            q += "), false) AS f\(unsafeRaw: String(index))"
        }
        q += " FROM ("
        q += rows
        q += ") r), "
        let flags = filters.indices.map { "f\($0)" }
        q += """
            hit AS (SELECT * FROM base WHERE \(unsafeRaw: flags.isEmpty ? "TRUE" : flags.joined(separator: " AND "))),
            paged AS (SELECT id, row_number() OVER (ORDER BY \(unsafeRaw: order)) AS n FROM hit ORDER BY n LIMIT \(bind: page.limit) OFFSET \(bind: page.offset))
            SELECT json_build_object('total', (SELECT count(*) FROM hit),
              'items', (SELECT coalesce(jsonb_agg((
            """
        q += item
        q += ")::jsonb ORDER BY p.n), '[]'::jsonb) FROM paged p JOIN \(unsafeRaw: table) r ON r.id = p.id)"
        if page.facets, !facets.isEmpty {
            q += ", 'facets', json_build_object("
            for (index, facet) in facets.enumerated() {
                let others = filters.indices.filter { filters[$0].facet != facet.name }.map { "f\($0)" }
                if index > 0 { q += ", " }
                q += """
                    '\(unsafeRaw: facet.name)', (SELECT coalesce(json_agg(json_build_object('value', v, 'label', l, 'count', c) ORDER BY lower(l) COLLATE "und-x-icu", v), '[]'::json)
                      FROM (SELECT \(unsafeRaw: facet.value)::text AS v, \(unsafeRaw: facet.label)::text AS l, count(*) AS c FROM base
                            WHERE \(unsafeRaw: others.isEmpty ? "TRUE" : others.joined(separator: " AND ")) AND \(unsafeRaw: facet.value) IS NOT NULL GROUP BY 1, 2) x)
                    """
            }
            q += ")"
        }
        q += ")::text AS j"
        guard let row = try await s.raw(q).first() else { throw Abort(.internalServerError) }
        let raw = try row.decode(column: "j", as: String.self)
        // `has_more` and `next_offset` follow from the total; appended so the database statement stays one.
        guard let object = try JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any], let total = object["total"] as? Int else { throw Abort(.internalServerError) }
        let next = page.offset + page.limit
        return String(raw.dropLast()) + (next < total ? ",\"has_more\":true,\"next_offset\":\(next)}" : ",\"has_more\":false}")
    }

    /// `%text%` for ILIKE with the wildcards of the input taken literally.
    package static func pattern(_ text: String?) -> String? {
        guard let text, !text.isEmpty else { return nil }
        return "%" + text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "%", with: "\\%").replacingOccurrences(of: "_", with: "\\_") + "%"
    }
}

extension Request {
    /// Every value of a repeated query parameter. Unlike the array decoding of Vapor, a comma stays part of the value ("Frankfurt, Oder").
    package func queryValues(_ name: String) -> [String] {
        guard let query = url.query, let parts = URLComponents(string: "?" + query.replacingOccurrences(of: "+", with: "%20"))?.queryItems else { return [] }
        return parts.filter { $0.name == name }.compactMap { $0.value }.filter { !$0.isEmpty }
    }
}
