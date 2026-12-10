import Vapor
import SQLKit
import HubCore

enum InvoiceListPage {
    enum Order { case expenseDate, paymentCreatedAt }

    static func fetch(_ query: SQLQueryString, projection: String, order: Order, request: Request) async throws -> Response {
        let page = try HubPageRequest(request)
        let fields: (key: String, cursor: String, type: String)
        switch order {
        case .expenseDate:
            fields = ("r.expense_date", "r.expense_date::text", "date")
        case .paymentCreatedAt:
            fields = ("r.created_at", "to_char(r.created_at AT TIME ZONE 'UTC', 'YYYY-MM-DD\"T\"HH24:MI:SS.US\"Z\"')", "timestamptz")
        }
        let s = try sql(request.db)
        let total: Int64?
        if page.wantsCount {
            total = try await s.raw("SELECT count(*)::bigint AS n \(query)").first()?.decode(column: "n", as: Int64.self)
        } else {
            total = nil
        }
        var q: SQLQueryString = "SELECT \(unsafeRaw: projection) AS j, r.id, \(unsafeRaw: fields.cursor) AS position \(query)"
        if let cursor = page.cursor {
            switch order {
            case .expenseDate:
                guard InvoiceValidation.date(cursor.createdAt) else { throw HubError(.badRequest, "invalid_cursor") }
            case .paymentCreatedAt:
                let parser = ISO8601DateFormatter()
                parser.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
                guard parser.date(from: cursor.createdAt) != nil else { throw HubError(.badRequest, "invalid_cursor") }
            }
            let key: SQLQueryString = "\(unsafeRaw: fields.key)"
            let value: SQLQueryString = "\(bind: cursor.createdAt)::text::\(unsafeRaw: fields.type)"
            q += " AND (\(key) < \(value) OR (\(key) = \(value) AND r.id > \(bind: cursor.id)))"
        }
        q += " ORDER BY \(unsafeRaw: fields.key) DESC, r.id LIMIT \(bind: page.limit + 1)"
        let rows = try await s.raw(q).all()
        let current = rows.prefix(page.limit)
        let items = try current.map { try $0.decode(column: "j", as: String.self) }
        var response = "{\"items\":[" + items.joined(separator: ",") + "]"
        if rows.count > page.limit, let last = current.last {
            let cursor = PageCursor(createdAt: try last.decode(column: "position", as: String.self), id: try last.decode(column: "id", as: UUID.self))
            response += ",\"next_cursor\":\"\(cursor.encoded())\""
        }
        if let total { response += ",\"total\":\(total)" }
        return invoiceJSONResponse(response + "}", status: .ok)
    }
}
