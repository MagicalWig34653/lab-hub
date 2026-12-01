import Vapor
import HubCore

struct InvoiceImportManifest: Sendable {
    static let version = "invoice-sync/v1"
    static let maxBlobBytes = 16 * 1024 * 1024
    static let maxRunBytes = 128 * 1024 * 1024

    struct Series: Decodable, Sendable {
        struct Counter: Decodable, Sendable {
            let period: String
            let last_value: String
        }
        let source_id: UUID
        let name: String
        let number_format: String
        let scope: String
        let counters: [Counter]
    }

    struct Attachment: Decodable, Sendable {
        let role: String
        let sha256: String
        let size_bytes: Int
        let media_type: String
        let filename: String
        var isPDF: Bool { role == "final_pdf" }
    }

    struct Fields: Decodable, Sendable {
        struct Line: Decodable, Sendable {
            struct Discount: Decodable, Sendable { let kind: String, value: String }
            let quantity: String?, second_quantity: String?, unit_price: String?, tax_rate: String?
            let discount: Discount?
        }
        struct Charge: Decodable, Sendable { let amount: String, tax_rate: String }
        struct Totals: Codable, Equatable, Sendable {
            struct Rate: Codable, Equatable, Sendable { let rate: String, net: String, tax: String, gross: String }
            let net: String, tax: String, gross: String, discount: String
            let by_rate: [Rate]
            var values: [[Decimal]] {
                [[net, tax, gross, discount].map(Self.decimal)] + by_rate.map { [$0.rate, $0.net, $0.tax, $0.gross].map(Self.decimal) }
            }
            static func decimal(_ s: String) -> Decimal { InvoiceDecimal.parse(s)! }
        }
        let origin_ref: String, kind: String, status: String, issue_date: String
        let due_date: String?, delivery_date: String?, finalized_at: String?
        let created_at: String, updated_at: String
        let series_source_id: UUID?, number: String?, counter_value: String?
        let price_mode: String, rounding_mode: String
        let discount_percent: String, discount_amount: String?
        let lines: [Line], charges: [Charge], totals: Totals, attachments: [Attachment]

        var historical: Bool { status != "draft" }

        func computedTotals() -> Totals {
            let decimal = Totals.decimal
            let lines = lines.compactMap { line -> InvoiceCalculator.Line? in
                guard let rate = line.tax_rate, let price = line.unit_price, let quantity = line.quantity else { return nil }
                let discount = line.discount.map { d -> InvoiceCalculator.Discount in
                    d.kind == "percent" ? .percent(decimal(d.value)) : .amount(decimal(d.value))
                }
                return .init(taxRate: decimal(rate), unitPrice: decimal(price), quantity: decimal(quantity),
                             secondQuantity: line.second_quantity.map(decimal), discount: discount)
            }
            let result = InvoiceCalculator.calculate(.init(
                priceMode: InvoiceCalculator.PriceMode(rawValue: price_mode)!, lines: lines,
                charges: charges.map { .init(taxRate: decimal($0.tax_rate), amount: decimal($0.amount)) },
                documentDiscountPercent: decimal(discount_percent), documentDiscountAmount: discount_amount.map(decimal),
                rounding: .init(mode: InvoiceRounding.Mode(rawValue: rounding_mode)!, scale: 2)
            ))
            func value(_ d: Decimal) -> String { InvoiceDecimal.string(d, scale: 2) }
            return Totals(net: value(result.net), tax: value(result.tax), gross: value(result.gross),
                          discount: value(result.documentDiscount), by_rate: result.byRate.map {
                .init(rate: InvoiceDecimal.string($0.rate, scale: 4), net: value($0.net), tax: value($0.tax), gross: value($0.gross))
            })
        }
    }

    struct Document: Sendable {
        let fields: Fields
        let json: String
        let fingerprint: String
    }

    struct Blob: Sendable {
        var size: Int
        var pdf: Bool
    }

    private struct Header: Decodable {
        let tenant_id: UUID, snapshot_id: UUID
        let series: [Series]
    }

    let tenant: UUID
    let snapshot: UUID
    let series: [Series]
    let documents: [Document]
    let blobs: [String: Blob]
    let raw: String
    let checksum: String

    init(_ data: Data) throws {
        guard let raw = String(data: data, encoding: .utf8), Data(raw.utf8) == data, let object = StrictJSON.object(data) else {
            throw InvoiceError.invalid("body")
        }
        if object["protocol"] as? String != Self.version {
            throw InvoiceError.invalid("protocol", "unsupported")
        }
        if let field = InvoiceImportSchema.invalidField(in: object) { throw InvoiceError.invalid(field) }
        let decoder = JSONDecoder()
        let header = try decoder.decode(Header.self, from: data)
        var seriesIDs = Set<UUID>()
        for item in header.series {
            guard seriesIDs.insert(item.source_id).inserted else { throw InvoiceError.invalid("series.source_id", "duplicate") }
            var periods = Set<String>()
            for counter in item.counters {
                guard Int64(counter.last_value) != nil, !counter.period.hasPrefix("0000") else { throw InvoiceError.invalid("series.counters") }
                guard periods.insert(counter.period).inserted else { throw InvoiceError.invalid("series.counters.period", "duplicate") }
            }
        }
        var references = Set<String>()
        var blobs = [String: Blob]()
        var documents = [Document]()
        for object in object["documents"] as! [[String: Any]] {
            let canonical = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
            let doc = try decoder.decode(Fields.self, from: canonical)
            guard references.insert(doc.origin_ref).inserted else { throw InvoiceError.invalid("documents.origin_ref", "duplicate") }
            guard [doc.issue_date, doc.due_date, doc.delivery_date].compactMap({ $0 }).allSatisfy(InvoiceValidation.date),
                  [doc.created_at, doc.updated_at, doc.finalized_at].compactMap({ $0 }).allSatisfy(Self.validTimestamp) else {
                throw InvoiceError.invalid("documents", "invalid_date")
            }
            if let counter = doc.counter_value, Int64(counter).map({ $0 > 0 }) != true { throw InvoiceError.invalid("documents.counter_value") }
            let rates = doc.totals.by_rate.map { Fields.Totals.decimal($0.rate) }
            guard zip(rates, rates.dropFirst()).allSatisfy({ $0 < $1 }) else { throw InvoiceError.invalid("documents.totals.by_rate") }
            let pdfs = doc.attachments.filter(\.isPDF)
            guard pdfs.count <= 1, doc.historical || pdfs.isEmpty else { throw InvoiceError.invalid("documents.attachments") }
            for attachment in doc.attachments {
                guard attachment.size_bytes <= Self.maxBlobBytes,
                      blobs[attachment.sha256].map({ $0.size == attachment.size_bytes }) ?? true else {
                    throw InvoiceError.invalid("documents.attachments.size_bytes")
                }
                blobs[attachment.sha256] = Blob(size: attachment.size_bytes, pdf: attachment.isPDF || (blobs[attachment.sha256]?.pdf ?? false))
            }
            documents.append(Document(fields: doc, json: String(decoding: canonical, as: UTF8.self),
                                      fingerprint: InvoiceValidation.sha256([canonical])))
        }
        guard blobs.values.reduce(0, { $0 + $1.size }) <= Self.maxRunBytes else { throw InvoiceError.invalid("documents.attachments", "limit") }

        self.tenant = header.tenant_id
        self.snapshot = header.snapshot_id
        self.series = header.series
        self.documents = documents
        self.blobs = blobs
        self.raw = raw
        self.checksum = InvoiceValidation.sha256([data])
    }

    private static func validTimestamp(_ value: String) -> Bool {
        InvoiceValidation.date(String(value.prefix(10)))
            && Int(value.dropFirst(11).prefix(2)).map { $0 < 24 } == true
            && Int(value.dropFirst(14).prefix(2)).map { $0 < 60 } == true
            && Int(value.dropFirst(17).prefix(2)).map { $0 < 60 } == true
    }
}
