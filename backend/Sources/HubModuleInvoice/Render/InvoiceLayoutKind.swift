import Foundation

// The document kind of a layout (card 22D650B1). An imported layout carries its title in its own artwork, so it belongs to exactly one kind:
// `options.documentKind` inside the layout (travels with the exported file), otherwise the title of the file, otherwise „invoice“.
// Parameter layouts (schema 1) and the standard layout take the title from the document and serve every kind.

/// One change a copy made; reported to the caller, so nothing disappears silently.
struct InvoiceLayoutAdjustment: Sendable, Equatable { let element, action, text: String }

enum InvoiceLayoutKind {
    /// Placeholders that ask for or report a payment: only an invoice prints them.
    static let payment: Set<String> = ["entry.requestedPaymentText", "entry.paymentTermLabel", "entry.paymentTermText", "object.termOfPayment", "entry.dueDate", "object.dueDate",
                                       "payment.amount", "payment.paymentDate", "entry.totalPaid", "object.totalPaid"]
    /// Placeholders with a price or an amount: a delivery note prints none of them.
    static let prices: Set<String> = ["item.price", "item.totalPrice", "item.taxRate", "item.amount", "entry.net", "object.totalPriceExcludingTax", "entry.gross", "object.totalPriceIncludingTax",
                                      "entry.tax", "object.totalTax", "entry.discount", "object.totalDiscount", "entry.openBalance", "object.openBalance", "payment.amount", "entry.totalPaid", "object.totalPaid"]
    private static let paymentWords = "zahlung|zahlbar|zahlen|bezahl|überweis|fällig|skonto"
    private static let priceWords = "preis|summe|betrag|mwst|\\bust\\b|umsatzsteuer|netto|brutto|rabatt|gesamt|€|\\beur\\b"

    static func matches(_ text: String, _ words: String) -> Bool { text.lowercased().range(of: words, options: .regularExpression) != nil }

    /// A text of a parameter layout that a document of this kind must not print.
    static func fits(_ text: String, _ kind: String) -> Bool {
        kind == "invoice" || !(matches(text, paymentWords + "|rechnung") || (kind == "delivery_note" && matches(text, priceWords)))
    }

    /// The kind whose title a text is, if it is nothing but that title.
    static func titleKind(_ literal: String) -> String? {
        let text = literal.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        return InvoiceRenderData.titles.first { $0.value.0.uppercased() == text }?.key
    }
}

extension InvoicePositionalLayout {
    private static func literal(_ style: TextStyle) -> String { style.tokens.compactMap(\.literal).joined() }

    var documentKind: String {
        if let kind = document["options"]?["documentKind"]?.text, InvoiceRenderData.titles[kind] != nil { return kind }
        return "invoice"
    }

    /// On import: a file without a kind whose title names another one belongs to that kind. Stored layouts are never reinterpreted.
    func stampingKind() throws -> InvoicePositionalLayout {
        guard document["options"]?["documentKind"] == nil else { return self }
        for element in layout.pages.flatMap(\.elements) where element.kind == "text" {
            guard let style = options.text?[element.id], style.placeholders.isEmpty, let kind = InvoiceLayoutKind.titleKind(Self.literal(style)), kind != "invoice" else { continue }
            var copy = document
            var options = copy["options"] ?? .object([:])
            options["documentKind"] = .string(kind)
            copy["options"] = options
            return try Self.parse(copy)
        }
        return self
    }

    /// Texts the layout does not print (element id and its words).
    var hiddenTexts: [(element: String, text: String)] {
        (layout.pages + layout.rowTemplates).flatMap(\.elements).compactMap { element in
            guard element.visibility?.hidden == true, let style = options.text?[element.id] else { return nil }
            return (element.id, Self.words(style))
        }
    }

    private static func words(_ style: TextStyle) -> String { style.tokens.map { $0.literal ?? "{\($0.placeholder ?? "")}" }.joined() }

    /// The layout for documents of another kind: its title rewritten, what does not fit hidden (and what an earlier copy hid shown again).
    func adapted(to kind: String) throws -> (layout: InvoicePositionalLayout, adjustments: [InvoiceLayoutAdjustment]) {
        guard let title = InvoiceRenderData.titles[kind]?.0 else { throw InvoiceError.invalid("document_kind") }
        var copy = document
        var options = copy["options"] ?? .object([:])
        var texts = options["text"] ?? .object([:])
        let hiddenBefore = Set(options["hiddenForKind"]?.items.compactMap(\.text) ?? [])
        var hidden: [String] = [], out: [InvoiceLayoutAdjustment] = []

        // Columns of the price cells, to hide a heading above them whatever it is called
        let priceColumns: [Rect] = kind != "delivery_note" ? [] : layout.rowTemplates.flatMap(\.elements)
            .filter { self.options.text?[$0.id]?.placeholders.contains { $0 == "item.price" || $0 == "item.totalPrice" } == true }.compactMap(\.frame)

        func sheet(_ raw: JSONValue, _ parsed: Sheet) -> JSONValue {
            var raw = raw
            raw["elements"] = .array(zip(raw["elements"]?.items ?? [], parsed.elements).map { item, element in
                var item = item
                var isHidden = element.visibility?.hidden == true
                if isHidden, hiddenBefore.contains(element.id) {
                    var visibility = item["visibility"] ?? .object([:])
                    visibility["hidden"] = .bool(false)
                    item["visibility"] = visibility
                    isHidden = false
                }
                guard element.kind == "text", let style = self.options.text?[element.id] else { return item }
                let literal = Self.literal(style), names = Set(style.placeholders)
                if names.isEmpty, let old = InvoiceLayoutKind.titleKind(literal) {
                    let new = literal == literal.uppercased() ? title.uppercased() : title
                    if old != kind {
                        var entry = texts[element.id] ?? .object([:])
                        entry["tokens"] = .array([.object(["literal": .object(["_0": .string(new)])])])
                        texts[element.id] = entry
                        out.append(.init(element: element.id, action: "retitled", text: new))
                    }
                    return item
                }
                guard !isHidden, kind != "invoice" else { return item }
                // The sender's own name or number is never taken for a price word
                let letterhead = !names.isEmpty && names.allSatisfy { $0.hasPrefix("me.") }
                var fits = letterhead || (InvoiceLayoutKind.fits(literal, kind) && names.isDisjoint(with: InvoiceLayoutKind.payment))
                if kind == "delivery_note" {
                    if !names.isDisjoint(with: InvoiceLayoutKind.prices) { fits = false }
                    if parsed.identifier == "_$(EntryHeader)", let f = element.frame, priceColumns.contains(where: { f.x < $0.x + $0.width && $0.x < f.x + f.width }) { fits = false }
                }
                if !fits {
                    var visibility = item["visibility"] ?? .object([:])
                    visibility["hidden"] = .bool(true)
                    item["visibility"] = visibility
                    hidden.append(element.id)
                    out.append(.init(element: element.id, action: "hidden", text: Self.words(style)))
                }
                return item
            })
            return raw
        }

        var inner = copy["layout"] ?? .object([:])
        inner["pages"] = .array(zip(inner["pages"]?.items ?? [], layout.pages).map { sheet($0, $1) })
        inner["rowTemplates"] = .array(zip(inner["rowTemplates"]?.items ?? [], layout.rowTemplates).map { sheet($0, $1) })
        options["text"] = texts
        options["documentKind"] = .string(kind)
        options["hiddenForKind"] = .array(hidden.map { .string($0) })
        copy["layout"] = inner
        copy["options"] = options
        return (try Self.parse(copy), out)
    }
}
