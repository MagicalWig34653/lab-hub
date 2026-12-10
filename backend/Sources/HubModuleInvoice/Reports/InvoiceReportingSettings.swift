import Vapor
import Fluent
import SQLKit
import HubCore

struct InvoiceReportingSettings: Content {
    var vat_basis: InvoiceVatReport.Basis = .accrual
    var vat_valid_from: String?
    var gwg_limit: String = "800.00"
    var pool_years: [Int] = []

    var cashFrom: String? { vat_basis == .cash ? vat_valid_from : nil }

    func smallAssetLimit(on date: String) -> Decimal {
        min(InvoiceDecimal.parse(gwg_limit) ?? 800, InvoiceReportCalculator.gwgLimit(on: date))
    }

    static func load(tenant: UUID, on s: any SQLDatabase) async throws -> Self {
        guard let row = try await s.raw("""
            SELECT vat_cash_from::text AS cash_from, gwg_limit::text AS gwg_limit, pool_years
            FROM invoice_reporting_settings WHERE tenant_id = \(bind: tenant)
            """).first() else { return Self() }
        let cashFrom = try row.decode(column: "cash_from", as: String?.self)
        return Self(vat_basis: cashFrom == nil ? .accrual : .cash, vat_valid_from: cashFrom,
                    gwg_limit: try row.decode(column: "gwg_limit", as: String.self),
                    pool_years: try row.decode(column: "pool_years", as: [Int32].self).map(Int.init))
    }

    private func response() throws -> Response {
        let response = Response(status: .ok)
        try response.content.encode(self)
        return response
    }

    static func read(_ req: Request) async throws -> Response {
        try await load(tenant: req.requireTenant().tenantID, on: sql(req.db)).response()
    }

    private struct Input: Content {
        let vat_basis: String
        var vat_valid_from: String?
        var gwg_limit: String?
        var pool_years: [Int]?
    }

    static func replace(_ req: Request) async throws -> Response {
        let tenant = try req.requireTenant().tenantID, actor = try req.requireAuth().user.id, requestID = req.requestId
        guard let input = try? req.content.decode(Input.self) else { throw InvoiceError.invalid("body") }
        guard let basis = InvoiceVatReport.Basis(rawValue: input.vat_basis) else { throw InvoiceError.invalid("vat_basis") }
        switch basis {
        case .accrual:
            guard input.vat_valid_from == nil else { throw InvoiceError.invalid("vat_valid_from") }
        case .cash:
            guard let date = input.vat_valid_from else { throw InvoiceError.invalid("vat_valid_from", "required") }
            guard InvoiceValidation.date(date), date.hasSuffix("-01-01") else { throw InvoiceError.invalid("vat_valid_from") }
        }

        let limit = input.gwg_limit ?? "800"
        guard let amount = InvoiceValidation.decimal(limit, intDigits: 3, min: 0, max: 800).flatMap(InvoiceDecimal.parse),
              InvoiceReportCalculator.cents(amount) == amount else { throw InvoiceError.invalid("gwg_limit") }
        let poolYears = Array(Set(input.pool_years ?? [])).sorted()
        guard poolYears.allSatisfy({ (1...9999).contains($0) }) else { throw InvoiceError.invalid("pool_years") }
        let settings = Self(vat_basis: basis, vat_valid_from: input.vat_valid_from, gwg_limit: InvoiceDecimal.string(amount, scale: 2), pool_years: poolYears)

        try await invoiceTransaction(req.db) { s in
            try await s.raw("""
                INSERT INTO invoice_reporting_settings (tenant_id, vat_cash_from, gwg_limit, pool_years)
                VALUES (\(bind: tenant), \(bind: settings.cashFrom)::text::date, \(bind: settings.gwg_limit)::text::numeric, \(bind: poolYears.map(Int32.init))::integer[])
                ON CONFLICT (tenant_id) DO UPDATE SET vat_cash_from = EXCLUDED.vat_cash_from,
                  gwg_limit = EXCLUDED.gwg_limit, pool_years = EXCLUDED.pool_years
                """).run()
            try await AuditLog.record(AuditEvent(action: "invoice.reporting_settings.updated", actor: actor, tenant: tenant,
                                                 subjectType: "invoice.reporting_settings", subjectID: tenant.uuidString,
                                                 meta: ["vat_basis": .safe(basis.rawValue), "vat_valid_from": .safe(settings.cashFrom ?? "none"),
                                                        "gwg_limit": .safe(settings.gwg_limit), "pool_years": .number(Int64(poolYears.count))],
                                                 requestID: requestID), on: s)
        }
        return try settings.response()
    }
}

enum InvoiceAssignedYear {
    static func validate(_ year: Int?, paidOn: String?) throws {
        guard let year else { return }
        guard (1...9999).contains(year), let paidOn, let paidYear = Int(paidOn.prefix(4)) else {
            throw InvoiceError.invalid("assigned_year")
        }
        let day = paidOn.suffix(5)
        guard (year == paidYear + 1 && day >= "12-22") || (year == paidYear - 1 && day <= "01-10") else {
            throw InvoiceError.invalid("assigned_year")
        }
    }

    static func date(paidOn: String, year: Int?) -> String {
        guard let year else { return paidOn }
        let suffix = year < (Int(paidOn.prefix(4)) ?? year) ? "-12-31" : "-01-01"
        return String(format: "%04d", year) + suffix
    }

    static func annotation(_ year: Int?) -> String {
        year.map { " Manuell dem Jahr \($0) zugeordnet (EÜR, § 11 EStG)." } ?? ""
    }
}
