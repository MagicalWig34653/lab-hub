import Vapor
import Fluent
import SQLKit
import HubCore

enum InvoiceAdvisorExport {
    private struct Evidence: Sendable {
        let type: String, entryID: UUID, documentID: UUID
    }

    static func create(_ req: Request) async throws -> Response {
        guard let archive = req.application.hubModules.module("dms") as? any DocumentArchiveExporting else {
            throw HubError(.notFound, "module_disabled")
        }
        let tenant = try req.requireTenant().tenantID
        guard let year: String = req.query["year"], year.count == 4, let yearNumber = Int(year),
              let period = InvoiceReportPeriod.parse(year) else { throw InvoiceError.invalid("year") }

        let (report, currency, evidence) = try await invoiceTransaction(req.db) { s in
            try await s.raw("SET TRANSACTION ISOLATION LEVEL REPEATABLE READ READ ONLY").run()
            let (input, currency) = try await InvoiceReportRoutes.load(tenant: tenant, period: period, includeAssignedYears: true, on: s)
            let report = InvoiceReportCalculator.euer(input, period: period)
            let expenses = Set(report.sources.filter { $0.kind == .expense }.compactMap { UUID(uuidString: $0.id) })
            let documents = Set(report.sources.compactMap { $0.documentID.flatMap(UUID.init(uuidString:)) })
            let links = try await s.raw("""
                SELECT item_type, item_id, doc_id FROM (
                    SELECT from_type AS item_type, from_id AS item_id, to_id AS doc_id
                    FROM links WHERE tenant_id = \(bind: tenant) AND removed_at IS NULL AND to_type = 'dms.document'
                      AND kind IN ('evidence', 'attachment', 'payment_proof')
                    UNION
                    SELECT to_type AS item_type, to_id AS item_id, from_id AS doc_id
                    FROM links WHERE tenant_id = \(bind: tenant) AND removed_at IS NULL AND from_type = 'dms.document'
                      AND kind IN ('evidence', 'attachment', 'payment_proof')
                ) refs WHERE (item_type = 'invoice.expense' AND item_id = ANY(\(bind: Array(expenses))::uuid[]))
                          OR (item_type = 'invoice.document' AND item_id = ANY(\(bind: Array(documents))::uuid[]))
                ORDER BY item_type, item_id, doc_id
                """).all()
            let evidence = try links.map { Evidence(type: try $0.decode(column: "item_type", as: String.self),
                                                     entryID: try $0.decode(column: "item_id", as: UUID.self),
                                                     documentID: try $0.decode(column: "doc_id", as: UUID.self)) }
            return (report, currency, evidence)
        }
        let index = [["entry_type", "entry_id", "dms_document_id"]] + evidence.map {
            [$0.type, $0.entryID.uuidString, $0.documentID.uuidString]
        }
        let register = [["expense_id", "acquisition_date", "reference", "cost", "currency"]] + report.smallAssets.map {
            [$0.id, $0.date, HubCSV.text($0.reference), InvoiceDecimal.string($0.cost, scale: 2), currency]
        }
        let files = ["euer.csv": InvoiceReportExport(report, currency: currency).csv,
                     "gwg.csv": HubCSV.data(register), "belegverknuepfungen.csv": HubCSV.data(index)]
        return try await archive.enqueueArchive(documentIDs: Array(Set(evidence.map(\.documentID))), reportYear: yearNumber,
                                                files: files, request: req)
    }
}
