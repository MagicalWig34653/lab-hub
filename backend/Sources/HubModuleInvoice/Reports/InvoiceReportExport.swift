import Vapor
import HubCore

/// Readable representations of the same calculation and source rows as the JSON report.
struct InvoiceReportExport {
    enum Format: String {
        case json, csv

        init(_ req: Request) throws {
            let raw: String = req.query["format"] ?? Self.json.rawValue
            guard let format = Self(rawValue: raw) else { throw InvoiceError.invalid("format") }
            self = format
        }
    }

    struct PDFInput: Codable, Sendable {
        let title: String, from: String, to: String, currency: String
        let basis: String?
        let figures: [[String]], sources: [[String]], notes: [String]
    }

    let key: String
    let title: String
    let period: InvoiceReportPeriod
    let basis: InvoiceVatReport.Basis?
    let currency: String
    let steps: [InvoiceReportStep]
    let sources: [InvoiceReportSource]

    init(_ report: InvoiceEuerReport, currency: String) {
        key = "euer"
        title = "Einnahmenüberschussrechnung"
        period = report.period
        basis = nil
        self.currency = currency
        steps = report.calculation
        sources = report.sources
    }

    init(_ report: InvoiceVatReport, currency: String) {
        key = "ust"
        title = "Umsatzsteuerbericht"
        period = report.period
        basis = report.basis
        self.currency = currency
        steps = report.calculation
        sources = report.sources
    }

    var filename: String { "\(key)-\(period.from)-\(period.to)" }

    private func money(_ amount: Decimal) -> String { InvoiceDecimal.string(amount, scale: 2) }

    var csv: Data {
        let columns = ["record", "report", "period_from", "period_to", "currency", "basis", "key", "category", "rate", "date",
                       "assigned_year", "id", "document_id", "number", "supplier", "net", "tax", "amount", "detail"]
        let context = [key, period.from, period.to, currency, basis?.rawValue ?? ""]
        var rows = [columns]
        for step in steps {
            var row = ["figure"] + context
            let rate = step.rate.map { "\($0)" } ?? ""
            row += [step.figure, step.category?.rawValue ?? "", rate, "", "", "", "", "", "", "", "", money(step.value), ""]
            rows.append(row)
        }
        for source in sources {
            var row = ["source"] + context
            let rate = source.rate.map { "\($0)" } ?? ""
            let year = source.assignedYear.map(String.init) ?? ""
            row += [source.bucket, source.category?.rawValue ?? "", rate, source.date, year, source.id, source.documentID ?? ""]
            row += [HubCSV.text(source.number), HubCSV.text(source.supplier), money(source.net), money(source.tax), money(source.amount), HubCSV.text(source.method)]
            rows.append(row)
        }
        for note in InvoiceReportRoutes.notes(currency, vatBasis: basis) {
            var row = ["note"] + context
            row += Array(repeating: "", count: 12)
            row.append(HubCSV.text(note))
            rows.append(row)
        }
        return HubCSV.data(rows)
    }

    var pdf: PDFInput {
        PDFInput(title: title, from: period.from, to: period.to, currency: currency,
                 basis: basis.map { $0 == .accrual ? "Soll-Versteuerung" : "Ist-Versteuerung" },
                 figures: steps.map { step in
                     [Self.labels[step.figure] ?? step.figure, step.category?.rawValue ?? "", step.rate.map { "\($0) %" } ?? "", money(step.value)]
                 },
                 sources: sources.map { source in
                     [source.date, source.number ?? source.id, money(source.amount), source.method]
                 }, notes: InvoiceReportRoutes.notes(currency, vatBasis: basis))
    }

    private static let labels: [String: String] = [
        "income.net": "Einnahmen netto", "income.vat": "Vereinnahmte Umsatzsteuer", "income.tax_refunds": "Erstattungen des Finanzamts",
        "income.total": "Einnahmen gesamt", "expenses.net": "Ausgaben netto", "expenses.input_vat": "Gezahlte Vorsteuer",
        "expenses.vat_payments": "Umsatzsteuerzahlungen", "expenses.depreciation": "Abschreibungen", "expenses.total": "Ausgaben gesamt",
        "expense_categories.net": "Ausgabenkategorie netto", "expense_categories.tax": "Ausgabenkategorie Steuer",
        "expense_categories.total": "Ausgabenkategorie gesamt", "profit": "Gewinn",
        "outputs.net": "Steuerpflichtige Umsätze netto", "outputs.tax": "Steuerpflichtige Umsätze Umsatzsteuer",
        "output_tax": "Umsatzsteuer", "reverse_charge.net": "§ 13b Bemessungsgrundlage", "reverse_charge.tax": "§ 13b Umsatzsteuer",
        "input_tax": "Vorsteuer", "payable": "Zahllast", "small_business_revenue": "Kleinunternehmerumsatz",
        "zero_rate_undecided": "Umsatz zu 0 % ohne Fallzuordnung"
    ]

    func csvResponse() -> Response { Self.download(csv, filename: filename + ".csv", mime: "text/csv; charset=utf-8") }

    static func download(_ data: Data, filename: String, mime: String) -> Response {
        var headers = HTTPHeaders()
        headers.replaceOrAdd(name: .contentType, value: mime)
        headers.replaceOrAdd(name: .contentDisposition, value: "attachment; filename=\"\(filename)\"")
        headers.replaceOrAdd(name: .cacheControl, value: "private, no-store")
        headers.replaceOrAdd(name: "X-Content-Type-Options", value: "nosniff")
        return Response(status: .ok, headers: headers, body: .init(data: data))
    }
}
