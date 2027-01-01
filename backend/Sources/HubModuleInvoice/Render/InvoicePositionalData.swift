import Foundation

// Fills a positional layout with the frozen document. The template gets finished strings and coordinates only; amounts are `Decimal` strings, as in
// `InvoiceRenderData`. What the layout has no place for is not dropped: it is printed in a closing row.

struct InvoicePositionalData: Encodable, Sendable {
    struct Element: Encodable, Sendable {
        var kind: String, id: String
        var x, y, w, h: Double
        var follows: String?
        // text
        var text: String?, family: [String]?, weight: Int?, size: Double?, color: String?, align: String?, ascent: Double?, pitch: Double?, kern: Double?, underline: Bool?
        /// Pushes the table on the first page down when it grows. Shrinks to stay on one line.
        var push: Bool?, shrink: Bool?
        /// The number behind the title of a copy for another kind: it follows the title instead of standing at its fixed place.
        var trailing: [Element]?
        // picture, line, box
        var file: String?, stroke: String?, fill: String?, width: Double?
    }
    private static func attachNumber(_ number: String, to title: String, in elements: [Element]) -> [Element] {
        var out = elements
        guard let t = out.firstIndex(where: { $0.kind == "text" && $0.align == "left" && $0.text?.caseInsensitiveCompare(title) == .orderedSame }) else { return out }
        let head = out[t]
        guard let n = out.firstIndex(where: { $0.kind == "text" && $0.align == "left" && $0.text == number && abs($0.y - head.y) < 0.5
            && abs($0.x - head.x - head.w) <= (head.size ?? 0) }) else { return out }
        out[t].trailing = [out[n]]
        out.remove(at: n)
        return out
    }

    struct Table: Encodable, Sendable { let x, y, w, h: Double }
    struct Page: Encodable, Sendable { let width, height: Double; let table: Table; let elements: [Element] }
    /// `keep`: stays on one page with the next row.
    struct Row: Encodable, Sendable { let height: Double; let keep: Bool; let elements: [Element] }
    struct Prepared: Sendable { let data: InvoicePositionalData; let createdAt: Int }

    let title: String, number: String, senderName: String
    let attach: Bool, preview: Bool
    let pages: [Page]
    let header: Row?
    let rows: [Row]

    static let recipientPlaceholders: Set<String> = ["object.resolvedFormattedAddress", "object.contact.resolvedFormattedAddress", "object.address.resolvedFormattedAddress",
                                                     "object.client.resolvedFormattedAddress"]
    static let knownPlaceholders: Set<String> = recipientPlaceholders.union([
        "entry.nr", "object.nr", "entry.entryDate", "object.entryDate", "entry.dueDate", "object.dueDate", "entry.opening", "entry.closing", "entry.serviceText", "entry.taxNotice", "entry.net",
        "object.totalPriceExcludingTax", "entry.gross", "object.totalPriceIncludingTax", "entry.tax", "object.totalTax", "entry.discount", "object.totalDiscount", "entry.totalPaid", "object.totalPaid",
        "entry.openBalance", "object.openBalance", "entry.requestedPaymentText", "entry.paymentTermLabel", "entry.paymentTermText", "object.termOfPayment", "object.documentLabel", "object.label",
        "entry.documentLabel", "payment.amount", "payment.paymentDate", "item.title", "item.desc", "item.quantity", "item.unit", "item.price", "item.totalPrice", "item.taxRate", "item.amount",
        "me.company", "me.custom1", "me.streetNr", "me.zip", "me.city", "me.country", "me.phone", "me.mobile", "me.fax", "me.email", "me.website", "me.taxNumber", "me.vatId", "me.bankName", "me.iban", "me.bic"])

    static func fileName(sha256: String, contentType: String) -> String { "asset-" + sha256.prefix(16) + (contentType == "image/jpeg" ? ".jpg" : ".png") }

    static func prepare(_ documentJSON: Data, attach: Bool, layout: InvoicePositionalLayout, assets: [String: InvoiceRenderLayout.Asset]) throws -> Prepared {
        typealias Base = InvoiceRenderData
        let doc: Base.Document
        do { doc = try JSONDecoder().decode(Base.Document.self, from: documentJSON) } catch { throw InvoiceRenderError.invalidDocument("json") }
        guard doc.status != "draft", let number = doc.number, let finalized = doc.finalized_at, let sender = doc.sender, let recipient = doc.recipient else { throw InvoiceRenderError.notFinal }
        // The layout says its title in its own words, so only documents of its kind may use it
        guard doc.kind == layout.documentKind, let title = Base.titles[doc.kind]?.0 else { throw InvoiceRenderError.invalidDocument("kind") }
        /// A delivery note names no price anywhere, whatever the layout shows; only an invoice asks for payment.
        let priced = doc.kind != "delivery_note", invoicing = doc.kind == "invoice"
        guard let createdAt = Base.timestamp(finalized) else { throw InvoiceRenderError.invalidDocument("finalized_at") }

        func money(_ s: String) -> String { InvoiceRenderFormat.money(s, currency: doc.currency).replacingOccurrences(of: " ", with: "\u{A0}") }
        func plain(_ s: String?) throws -> String { InvoiceRenderFormat.number(try Base.validated(s ?? "0")) }
        let short = layout.options.shortDates == true
        func date(_ iso: String) -> String {
            let full = InvoiceRenderFormat.date(iso)
            return short && full.count == 10 ? String(full.prefix(6) + full.suffix(2)) : full
        }
        let rounding = InvoiceRounding(mode: InvoiceRounding.Mode(rawValue: doc.rounding_mode) ?? .halfAwayFromZero, scale: 2)
        func amount(_ d: Decimal) -> String { money(InvoiceDecimal.string(d, scale: 2)) }
        let gross = doc.price_mode == "gross"
        let hasTax = try doc.tax_totals.contains { try Base.decimal($0.tax) != 0 }
        let smallBusiness = doc.tax_regime == "small_business" && !hasTax
        let mixedRates = doc.tax_totals.count > 1

        // MARK: Texts of the document

        let dueDate = invoicing ? doc.due_date : nil
        let days = dueDate.flatMap { due in Self.days(from: doc.issue_date, to: due) }
        let skonto = try Base.skontoNote(doc)
        var notes: [String] = []
        if smallBusiness { notes.append(Base.smallBusinessNote) }
        if gross, !smallBusiness { notes.append("Einzelpreise und Positionsbeträge enthalten die Umsatzsteuer.") }
        if mixedRates, !smallBusiness { notes.append("Nettobeträge je Steuersatz: " + (try doc.tax_totals.map { "\(try plain($0.rate)) % auf \(money(try Base.validated($0.net)))" }.joined(separator: ", ")) + ".") }
        if let skonto { notes.append(skonto) }
        if !priced { notes = [] }
        if Base.present(sender.tax_number).isEmpty { notes += Base.present(sender.vat_id).map { "USt-IdNr.: " + $0 } }
        let supplyLabel = ["quote", "delivery_note"].contains(doc.kind) ? "Lieferdatum: " : "Liefer-/Leistungsdatum: "
        let service = Base.present(doc.corrected_invoice.map { "Zu Rechnung \($0.number) vom \(InvoiceRenderFormat.date($0.issue_date))" },
                                   doc.supplied(date).map { supplyLabel + $0 }, doc.kind == "quote" ? doc.due_date.map { "Gültig bis " + date($0) } : nil,
                                   priced ? recipient.vat_id.flatMap { $0.isEmpty ? nil : "Ihre USt-IdNr.: " + $0 } : nil,
                                   doc.buyer_reference.flatMap { $0.isEmpty ? nil : "Ihre Referenz: " + $0 })
        let iban = (sender.iban ?? "").filter { !$0.isWhitespace }
        let total = money(try Base.validated(doc.gross_total)), net = money(try Base.validated(doc.net_total))
        let discountTotal = try Base.decimal(doc.discount_total)
        let recipientText = Base.recipientLines(recipient, sender: sender).joined(separator: "\n")
        var values: [String: String] = [
            "entry.nr": number, "object.nr": number, "entry.entryDate": date(doc.issue_date), "object.entryDate": date(doc.issue_date), "entry.dueDate": dueDate.map(date) ?? "",
            "object.dueDate": dueDate.map(date) ?? "", "entry.opening": doc.header_text ?? "", "entry.closing": doc.footer_text ?? "", "entry.serviceText": service.joined(separator: "\n"),
            "entry.taxNotice": notes.joined(separator: "\n"), "entry.net": net, "object.totalPriceExcludingTax": net, "entry.gross": total, "object.totalPriceIncludingTax": total,
            "entry.openBalance": total, "object.openBalance": total, "entry.discount": amount(-discountTotal), "object.totalDiscount": amount(discountTotal),
            "entry.tax": amount(try Base.decimal(doc.gross_total) - Base.decimal(doc.net_total)), "object.totalTax": amount(try Base.decimal(doc.gross_total) - Base.decimal(doc.net_total)),
            "entry.paymentTermLabel": days == nil ? "" : "ZAHLUNGSZIEL",
            "entry.paymentTermText": days.map { ($0 == 0 ? "SOFORT" : $0 == 1 ? "1 TAG" : "\($0) TAGE") + (skonto == nil ? " OHNE ABZUG" : "") } ?? "", "object.termOfPayment": days.map(String.init) ?? "",
            "object.documentLabel": title, "object.label": title, "entry.documentLabel": title,
            "me.company": sender.sender_name ?? "", "me.custom1": sender.sender_addition ?? "", "me.streetNr": sender.street ?? "", "me.zip": sender.postal_code ?? "", "me.city": sender.city ?? "",
            "me.country": sender.country ?? "", "me.phone": sender.phone ?? "", "me.mobile": sender.mobile ?? "", "me.fax": sender.fax ?? "", "me.email": sender.email ?? "",
            "me.website": sender.website ?? "", "me.taxNumber": sender.tax_number ?? "", "me.vatId": sender.vat_id ?? "", "me.bankName": sender.bank_name ?? "", "me.bic": sender.bic ?? "",
            "me.iban": stride(from: 0, to: iban.count, by: 4).map { String(iban.dropFirst($0).prefix(4)) }.joined(separator: " ")]
        for name in recipientPlaceholders { values[name] = recipientText }
        if !priced { for name in InvoiceLayoutKind.prices { values[name] = "" } }

        // MARK: Rows

        var printed = Set<String>()
        func fill(_ element: InvoicePositionalLayout.Element, _ values: [String: String], onPage: Bool) -> Element? {
            guard element.visibility?.hidden != true, let f = element.frame else { return nil }
            if let needed = layout.options.hideWithout?[element.id], (values[needed] ?? "").isEmpty { return nil }
            var out = Element(kind: element.kind, id: element.id, x: f.x, y: f.y, w: f.width, h: f.height, follows: layout.options.follows?[element.id])
            switch element.kind {
            case "text":
                guard let style = layout.options.text?[element.id] else { return nil }
                let names = style.placeholders
                printed.formUnion(names)
                var text = style.tokens.map { $0.literal ?? values[$0.placeholder ?? ""] ?? "" }.joined()
                if !names.isEmpty, names.allSatisfy({ (values[$0] ?? "").isEmpty }) { text = "" }
                let lines = InvoiceFontSubstitute.lines(style.fontName, size: style.fontSize, lineHeight: style.lineHeight)
                let use = InvoicePositionalLayout.FontUse(area: layout.area(element, style, onPage: onPage), name: style.fontName)
                let substitute = InvoiceFontSubstitute(for: style.fontName, area: use.area)
                let own = layout.font(use).flatMap { assets[$0.sha256] == nil ? nil : InvoiceLayoutFont.family($0.sha256) }
                out.text = text
                out.family = [own, substitute.family, "Inter"].compactMap { $0 }
                out.weight = substitute.weight
                out.size = style.fontSize; out.ascent = lines.ascent; out.pitch = lines.pitch
                // The layout's letter spacing makes up for the width of Helvetica Neue; an uploaded font keeps its own
                out.kern = own != nil ? 0 : substitute.kern(size: style.fontSize) ?? style.kern ?? 0
                out.color = color(layout.options.textColors?[element.id]) ?? "#000000"
                out.align = ["center", "right"].contains(style.alignment) ? style.alignment : "left"
                out.underline = style.underline == true
                out.push = onPage && names.contains("entry.opening")
                // Frames for one line stay one line: a second one would run into the element below
                out.shrink = onPage && out.push == false && f.height < 1.9 * lines.pitch
            case "image":
                guard let id = element.mediaIDs?.first, let sha = layout.layout.media?.first(where: { $0.id == id })?.sha256, let asset = assets[sha] else { return nil }
                out.file = fileName(sha256: sha, contentType: asset.contentType)
            case "shape":
                guard let d = layout.options.decorations?[element.id] else { return nil }
                out.kind = d.isLine == true ? "line" : "rect"
                out.stroke = color(d.stroke); out.fill = color(d.fill); out.width = d.width ?? 0
            default: return nil
            }
            return out
        }
        let templates = Dictionary(layout.layout.rowTemplates.compactMap { r in r.identifier.map { ($0, r) } }, uniquingKeysWith: { a, _ in a })
        func row(_ name: String, _ extra: [String: String] = [:], keep: Bool = false) -> Row? {
            guard let t = templates["_$(Entry\(name))"], let bounds = t.bounds else { return nil }
            let all = values.merging(extra) { _, new in new }
            return Row(height: bounds.height, keep: keep, elements: t.elements.compactMap { fill($0, all, onPage: false) })
        }

        var rows: [Row] = [], missing: [String] = []
        /// A sum the layout has no row for goes to the closing row.
        func sumRow(_ name: String, _ label: String, _ value: String, _ extra: [String: String] = [:], keep: Bool = true) {
            if let r = row(name, ["item.title": label, "item.totalPrice": value].merging(extra) { _, new in new }, keep: keep) { rows.append(r) } else { missing.append(label + ": " + value) }
        }

        var sum = Decimal(0)
        for (i, line) in doc.lines.enumerated() {
            guard line.kind == "item" else {
                let heading = line.kind == "heading"
                let texts = heading ? ["item.title": line.description] : ["item.title": "", "item.desc": line.description]
                if let r = row(heading ? "Title" : "Note", texts, keep: heading && i + 1 < doc.lines.count) ?? row("Item", texts, keep: heading && i + 1 < doc.lines.count) { rows.append(r) } else { missing.append(line.description) }
                continue
            }
            guard let quantity = line.quantity, let price = line.unit_price, let rate = line.tax_rate else { throw InvoiceRenderError.invalidDocument("line") }
            var discount: InvoiceCalculator.Discount?
            var parts = line.description.components(separatedBy: "\n")
            let title = parts.removeFirst()
            if let kind = line.discount_kind, let value = line.discount_value {
                discount = kind == "percent" ? .percent(try Base.decimal(value)) : .amount(try Base.decimal(value))
                if priced { parts.append("Rabatt " + (kind == "percent" ? try plain(value) + " %" : money(value))) }
            }
            if priced, mixedRates, !smallBusiness { parts.append("USt \(try plain(rate)) %") }
            let value = rounding.apply(InvoiceCalculator.Line(taxRate: try Base.decimal(rate), unitPrice: try Base.decimal(price), quantity: try Base.decimal(quantity),
                                                              secondQuantity: try line.second_quantity.map(Base.decimal), discount: discount).value)
            sum += value
            let count = try plain(quantity) + (try line.second_quantity.map { " × " + (try plain($0)) } ?? "")
            let cells = ["item.title": title, "item.desc": parts.joined(separator: "\n"), "item.quantity": count, "item.unit": line.unit ?? "", "item.price": priced ? money(try Base.validated(price)) : "",
                         "item.totalPrice": priced ? amount(value) : "", "item.taxRate": priced ? try plain(rate) : ""]
            if let r = row("Item", cells) { rows.append(r) } else { missing.append([count, line.unit ?? "", title, priced ? amount(value) : ""].filter { !$0.isEmpty }.joined(separator: " ")) }
        }

        let charges = try doc.charges.reduce(Decimal(0)) { try $0 + Base.decimal($1.amount) }
        // Rounded per tax rate, printed per position: a difference is shown so that the column adds up (as in the standard layout)
        let difference = try Base.decimal(gross ? doc.gross_total : doc.net_total) - (sum - discountTotal + charges)
        if priced {
            if discountTotal != 0 || !doc.charges.isEmpty || difference != 0 { sumRow("Subtotal", "Zwischensumme", amount(sum)) }
            if discountTotal != 0 { sumRow("Discount", "Rabatt", amount(-discountTotal)) }
            for charge in doc.charges { sumRow("AdditionalCost", charge.description + (mixedRates ? " (USt \(try plain(charge.tax_rate)) %)" : ""), money(try Base.validated(charge.amount))) }
            if difference != 0 { sumRow("AdditionalCost", "Rundungsdifferenz", money(InvoiceDecimal.string(difference, scale: 4))) }
            if !smallBusiness {
                sumRow("NetTotal", "Nettobetrag", net)
                for t in doc.tax_totals {
                    let rate = try plain(t.rate), tax = money(try Base.validated(t.tax))
                    sumRow("Tax", "MwSt.", tax, ["item.taxRate": rate, "item.amount": tax])
                }
            }
            if invoicing { sumRow("OpenBalance", "Zu zahlender Betrag", total, keep: false) } else { sumRow("Total", "Gesamtbetrag", total, keep: false) }
        }
        if let end = row("EndNote") { rows.append(end) }

        // MARK: Pages

        var pages: [Page] = []
        for page in layout.layout.pages {
            guard let bounds = page.bounds, let table = page.elements.first(where: { $0.kind == "table" })?.frame else { continue }
            let before = printed
            var elements = page.elements.compactMap { fill($0, values, onPage: true) }
            // Only copies for another kind: invoices keep the places of their layout
            if layout.documentKind != "invoice" { elements = Self.attachNumber(values["entry.nr"] ?? "", to: title, in: elements) }
            pages.append(Page(width: bounds.width, height: bounds.height, table: Table(x: table.x, y: table.y, w: table.width, h: table.height),
                              elements: elements))
            // A one-page invoice never shows the sheet for following pages, so what stands only there does not count as printed
            if pages.count > 1 { printed = before }
        }
        let header = row("Header")

        // Closing row for everything the layout has no place for
        for (names, text) in [(["entry.closing"], doc.footer_text ?? ""), (["entry.paymentTermText", "object.termOfPayment", "entry.dueDate", "object.dueDate"], dueDate.map { "Fällig am " + date($0) } ?? ""),
                              (["entry.serviceText"], service.joined(separator: "\n")), (["entry.taxNotice"], notes.joined(separator: "\n"))]
        where !text.isEmpty && printed.isDisjoint(with: names) { missing.append(text) }
        if !printed.contains("entry.opening"), let opening = doc.header_text, !opening.isEmpty, let note = row("Note", ["item.desc": opening]) { rows.insert(note, at: 0) }
        if !missing.isEmpty, let page = pages.first {
            let column = templates["_$(EntryItem)"]?.elements.first { layout.options.text?[$0.id]?.placeholders.contains("item.title") == true }?.frame
            let x = column?.x ?? 60, lines = InvoiceFontSubstitute.lines("HelveticaNeue-Light", size: 10, lineHeight: 13)
            rows.append(Row(height: 0, keep: false, elements: [Element(kind: "text", id: "closing-row", x: x, y: 13, w: max(200, min(440, page.table.w - x - 40)), h: 0, text: missing.joined(separator: "\n"),
                                                                       family: ["Roboto", "Inter"], weight: 300, size: 10, color: "#000000", align: "left", ascent: lines.ascent, pitch: lines.pitch,
                                                                       kern: 0, underline: false, push: false, shrink: false)]))
        }
        return Prepared(data: InvoicePositionalData(title: title, number: number, senderName: sender.sender_name ?? "", attach: attach, preview: doc.status == "preview", pages: pages,
                                                    header: header, rows: rows), createdAt: createdAt)
    }

    static func days(from start: String, to end: String) -> Int? {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withFullDate]
        guard let a = f.date(from: start), let b = f.date(from: end), b >= a else { return nil }
        return Int((b.timeIntervalSince(a) / 86400).rounded())
    }

    /// The invoice app writes colours in the "Generic RGB" space of macOS (gamma 1.8), PDF/A here is sRGB. Without the conversion the accent colour comes out
    /// clearly darker than on the template. Matrix taken from the system's own conversion; it agrees with it within one step of 255.
    static func color(_ c: [Double]?) -> String? {
        guard let c, c.count >= 3 else { return nil }
        let linear = c.prefix(3).map { pow(min(max($0, 0), 1), 1.8) }
        let matrix = [[1.0252417, -0.0265452, 0.0013036], [0.0194008, 0.9480088, 0.0325904], [-0.0017621, -0.0014345, 1.0031966]]
        return "#" + matrix.map { row in
            let v = min(max(zip(row, linear).reduce(0) { $0 + $1.0 * $1.1 }, 0), 1)
            return String(format: "%02X", Int((255 * (v <= 0.0031308 ? 12.92 * v : 1.055 * pow(v, 1 / 2.4) - 0.055)).rounded()))
        }.joined()
    }
}
