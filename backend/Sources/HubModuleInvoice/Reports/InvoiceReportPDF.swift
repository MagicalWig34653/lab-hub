import Vapor
import Fluent
import SQLKit
import HubCore

enum InvoiceReportPDF {
    static let kind = "invoice.report_pdf"
    private static let maxRows = 10_000

    static func createEuer(_ req: Request) async throws -> Response {
        try await create(InvoiceReportRoutes.euerExport(req), request: req)
    }

    static func createVat(_ req: Request) async throws -> Response {
        let (report, currency) = try await InvoiceReportRoutes.vatReport(req)
        return try await create(InvoiceReportExport(report, currency: currency), request: req)
    }

    private struct Ticket: Content {
        let id: UUID
        let status: String
        let expires_at: String
    }

    private static func create(_ report: InvoiceReportExport, request: Request) async throws -> Response {
        let tenant = try request.requireTenant().tenantID, actor = try request.requireAuth().user.id
        guard report.sources.count <= maxRows else { throw HubError(.payloadTooLarge, "export_too_large") }
        let input = String(decoding: try JSONEncoder().encode(report.pdf), as: UTF8.self)
        let id = UUID(), filename = report.filename
        let ticket = try await invoiceTransaction(request.db) { s in
            try await InvoicePreviewJob.reserve(tenant: tenant, on: s)
            let payload = InvoicePreviewJob.Payload(tenant_id: tenant, preview_id: id)
            let jobID = try await JobService(s).enqueue(kind: kind, payload: String(decoding: try JSONEncoder().encode(payload), as: UTF8.self),
                                                        priority: InvoicePreviewJob.priority)
            guard let row = try await s.raw("""
                INSERT INTO invoice_previews (id, tenant_id, input, job_id, requested_by, expires_at, report_filename)
                VALUES (\(bind: id), \(bind: tenant), \(bind: input), \(bind: jobID), \(bind: actor),
                        now() + make_interval(secs => \(bind: InvoicePreviewJob.ttlSeconds)), \(bind: filename))
                RETURNING expires_at
                """).first() else { throw Abort(.internalServerError) }
            return Ticket(id: id, status: "pending", expires_at: ISO8601DateFormatter().string(from: try row.decode(column: "expires_at", as: Date.self)))
        }
        let response = Response(status: .accepted)
        try response.content.encode(ticket)
        return response
    }

    static func get(_ req: Request) async throws -> Response {
        let tenant = try req.requireTenant().tenantID, id = try InvoiceValidation.id(req)
        let (pdf, filename) = try await InvoicePreviewJob.loadPDF(id, tenant: tenant, report: true, on: sql(req.db))
        guard let filename else { throw InvoiceError.notFound }
        return InvoiceReportExport.download(pdf, filename: filename + ".pdf", mime: "application/pdf")
    }

    static func render(_ input: String, tools: InvoiceRenderTools) async throws -> Data {
        guard InvoiceRenderer.requiredFonts.allSatisfy({ FileManager.default.fileExists(atPath: tools.fontDirectory + "/" + $0) })
        else { throw PermanentJobError(code: "render_tool_missing") }
        let dir = URL(fileURLWithPath: tools.tempRoot, isDirectory: true).appendingPathComponent("lh-report-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: dir) }
        try Data(input.utf8).write(to: dir.appendingPathComponent("data.json"))
        try Data(template.utf8).write(to: dir.appendingPathComponent("main.typ"))
        do {
            try await InvoiceRenderer(tools: tools).compilePDF(in: dir, createdAt: 0)
        } catch InvoiceRenderError.toolMissing {
            throw PermanentJobError(code: "render_tool_missing")
        }
        return try Data(contentsOf: dir.appendingPathComponent("out.pdf"))
    }

    private static let template = """
        #let data = json("data.json")
        #set page(paper: "a4", margin: 18mm, numbering: "1")
        #set text(font: "Inter", size: 9pt, lang: "de")
        #set par(leading: 0.5em)
        #set table(inset: (x: 4pt, y: 3pt), stroke: 0.45pt + luma(125))
        #heading(level: 1, data.title)
        #text(data.from + " – " + data.to + " · " + data.currency)
        #let basis = data.at("basis", default: none)
        #if basis != none { par(text(basis)) }

        #let wrapped(value) = text(value.clusters().chunks(10).map(part => part.join()).join("\u{200B}"))
        #table(
          columns: (1fr, 28mm, 15mm, 24mm), align: (left, left, right, right),
          table.header([*Kennzahl*], [*Kategorie*], [*Satz*], [*Betrag*]),
          ..data.figures.map(row => (text(row.at(0)), text(row.at(1)), text(row.at(2)), wrapped(row.at(3)))).flatten(),
        )

        #if data.sources.len() > 0 {
          heading(level: 2, "Herkunft der Beträge")
          table(
            columns: (23mm, 31mm, 30mm, 1fr), align: (left, left, right, left),
            table.header([*Datum*], [*Beleg*], [*Betrag*], [*Rechenweg*]),
            ..data.sources.map(row => (text(row.at(0)), wrapped(row.at(1)), wrapped(row.at(2)), text(row.at(3)))).flatten(),
          )
        }

        #heading(level: 2, "Hinweise")
        #for note in data.notes { block(breakable: false, width: 100%, text(note)) }
        """
}
