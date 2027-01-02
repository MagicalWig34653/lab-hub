import SQLKit
import Vapor

/// A bounded list. Callers supply the filtered, ordered query without a limit.
package struct LimitedList<Item> {
    package let items: [Item]
    package let has_more: Bool

    package init(_ query: SQLQueryString, on database: any SQLDatabase, limit: Int = 1_000,
                 map: ([any SQLRow]) async throws -> [Item]) async throws {
        let rows = try await database.raw(query + " LIMIT \(bind: limit + 1)").all()
        has_more = rows.count > limit
        items = try await map(Array(rows.prefix(limit)))
    }
}

extension LimitedList: Encodable where Item: Encodable {}

extension LimitedList where Item == String {
    /// Preserves the rows already encoded as JSON by PostgreSQL.
    package static func jsonResponse(_ query: SQLQueryString, on database: any SQLDatabase,
                                     decorate: ([String]) async throws -> [String] = { $0 }) async throws -> Response {
        let list = try await Self(query, on: database) { rows in
            try await decorate(rows.map { try $0.decode(column: "j", as: String.self) })
        }
        let json = "{\"items\":[" + list.items.joined(separator: ",") + "],\"has_more\":\(list.has_more)}"
        var headers = HTTPHeaders()
        headers.contentType = .json
        return Response(status: .ok, headers: headers, body: .init(string: json))
    }
}
