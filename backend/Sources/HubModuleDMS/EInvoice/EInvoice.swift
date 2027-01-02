import Vapor
import Foundation
import HubCore

// Card 72A50AE1: content of a structured invoice (EN 16931) in the two syntaxes XRechnung and ZUGFeRD/Factur-X use, UBL and CII. Values are taken over as they
// stand in the file, never calculated or corrected. Amounts are decimal strings, dates `yyyy-MM-dd`; what is missing or unreadable stays empty.

struct EInvoice: Content, Sendable, Equatable {
    struct Party: Content, Sendable, Equatable {
        var name: String?, trading_name: String?
        var street: [String] = []
        var postal_code: String?, city: String?, region: String?, country: String?
        var vat_id: String?, tax_number: String?, registration: String?, customer_number: String?
        var contact_name: String?, phone: String?, email: String?
    }
    struct Payment: Content, Sendable, Equatable {
        var means_code: String?, means_text: String?
        var iban: String?, bic: String?, account_name: String?
        /// Direct debit: the account the amount is taken from, and the mandate.
        var debited_iban: String?, mandate: String?
    }
    struct TaxRow: Content, Sendable, Equatable { var category: String?, percent: String?, basis: String?, amount: String?, exemption: String? }
    struct AllowanceCharge: Content, Sendable, Equatable { var charge: Bool, reason: String?, percent: String?, amount: String? }
    struct Reference: Content, Sendable, Equatable { var kind: String, id: String }
    struct Line: Content, Sendable, Equatable {
        var id: String?, name: String?, description: String?, note: String?, item_number: String?
        var quantity: String?, unit: String?, unit_price: String?, price_quantity: String?
        var tax_category: String?, tax_percent: String?, net: String?
        var period_start: String?, period_end: String?
        var allowances: [AllowanceCharge] = []
        /// Nested line of the XRechnung extension (0 = ordinary line).
        var level = 0
    }
    struct Attachment: Content, Sendable, Equatable {
        let index: Int
        var id: String?, description: String?, filename: String?, mime: String?
        /// Size of the embedded file; missing when the invoice only names an address.
        var size_bytes: Int?
        var url: String?
    }

    /// `ubl` or `cii`.
    var syntax: String
    /// Readable name of the specification the file claims to follow, and its identifier.
    var profile: String, specification: String?
    var number: String?, type_code: String?, issue_date: String?, due_date: String?, currency: String?
    /// Codes of UNTDID 1001 that EN 16931 counts as credit notes. 389 (issued by the customer) is an invoice.
    var isCreditNote: Bool { ["81", "83", "261", "262", "296", "308", "381", "396", "420", "458", "502", "503", "532"].contains(type_code) }
    var buyer_reference: String?
    var delivery_date: String?, period_start: String?, period_end: String?
    var notes: [String] = []
    var seller = Party(), buyer = Party()
    var payee: String?
    var references: [Reference] = []
    var payments: [Payment] = []
    var payment_reference: String?, payment_terms: [String] = []
    var allowances: [AllowanceCharge] = []
    var taxes: [TaxRow] = []
    var lines_total: String?, allowance_total: String?, charge_total: String?, net: String?, tax: String?, gross: String?, prepaid: String?, rounding: String?, payable: String?
    var lines: [Line] = []
    var attachments: [Attachment] = []
}

/// Invoice plus the embedded files (Base64 as in the XML), which are never part of a JSON answer.
struct EInvoiceFile: Sendable {
    let invoice: EInvoice
    let payloads: [Int: String]

    func attachment(_ index: Int) -> Data? { payloads[index].flatMap { Data(base64Encoded: $0, options: .ignoreUnknownCharacters) } }
}

/// Why a file was not taken as an invoice. Codes and texts: `hubError`.
enum EInvoiceRejection: Error, Equatable {
    /// Well-formed XML that is something else; `code` for known kinds, otherwise `other` with the name of the root element.
    case notAnInvoice(code: String, name: String)
    case unsafe, tooLarge, malformed
    /// A web page or text that merely starts with `<`.
    case notXML

    var hubError: HubError {
        switch self {
        case .notAnInvoice(let code, let name): HubError(.unsupportedMediaType, "xml_unsupported", detail: "Erkannt: \(name)", errors: [FieldError(field: "recognized", code: code)])
        case .unsafe: HubError(.unprocessableEntity, "xml_unsafe")
        case .tooLarge: HubError(.payloadTooLarge, "xml_too_large")
        case .malformed: HubError(.unprocessableEntity, "xml_invalid")
        case .notXML: HubError(.unsupportedMediaType, "unsupported_media_type")
        }
    }
}

enum EInvoiceReader {
    static let maxBytes = SafeXMLLimits().bytes

    static func read(_ data: Data) throws(EInvoiceRejection) -> EInvoiceFile {
        guard !isWebPage(data) else { throw .notXML }
        let root: SafeXMLElement
        do { root = try SafeXML.parse(data) } catch {
            switch error as? SafeXMLError {
            case .declaration, .limit: throw .unsafe
            case .tooLarge: throw .tooLarge
            default: throw .malformed
            }
        }
        let file: EInvoiceFile
        switch (root.namespace, root.name) {
        case ("urn:oasis:names:specification:ubl:schema:xsd:Invoice-2", "Invoice"), ("urn:oasis:names:specification:ubl:schema:xsd:CreditNote-2", "CreditNote"): file = UBLInvoice.read(root)
        case ("urn:un:unece:uncefact:data:standard:CrossIndustryInvoice:100", "CrossIndustryInvoice"): file = CIIInvoice.read(root)
        default:
            let kind = recognized(root)
            throw .notAnInvoice(code: kind.code, name: kind.name)
        }
        guard !hasTooManyEntries(file.invoice) else { throw .unsafe }
        // The right root element around nothing: neither who, when nor how much.
        if file.invoice.number == nil, file.invoice.issue_date == nil, file.invoice.gross == nil { throw .notAnInvoice(code: "empty_invoice", name: "Rechnung ohne Nummer, Datum und Betrag") }
        return file
    }

    /// Far above what real invoices carry; every entry costs memory in each answer and on the page.
    private static func hasTooManyEntries(_ v: EInvoice) -> Bool {
        v.lines.count > 10_000 || v.payments.count > 100 || v.taxes.count > 100 || v.attachments.count > 200 || v.notes.count > 200
            || v.payment_terms.count > 100 || v.references.count > 500 || v.allowances.count > 500
    }

    private static func isWebPage(_ data: Data) -> Bool {
        let head = String(decoding: data.prefix(200), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{FEFF}"))).lowercased()
        return head.hasPrefix("<!doctype html") || head.hasPrefix("<html")
    }

    private static func recognized(_ root: SafeXMLElement) -> (code: String, name: String) {
        if root.namespace.contains("iso:20022") {
            if root.namespace.contains("camt.") { return ("bank_statement", "Kontoauszug der Bank (CAMT)") }
            if root.namespace.contains("pain.") { return ("payment_order", "Zahlungsdatei für die Bank (SEPA)") }
        }
        switch root.name {
        case "Order", "OrderChange", "SCRDMCCBDACIOMessageStructure": return ("order", "Bestellung")
        case "OrderResponse", "OrderResponseSimple": return ("order_response", "Auftragsbestätigung")
        case "DespatchAdvice", "CrossIndustryDespatchAdvice", "SCRDMCCBDACIDAMessageStructure": return ("delivery_note", "Lieferschein")
        case "Reminder": return ("reminder", "Mahnung")
        case "Catalogue": return ("catalogue", "Artikelkatalog")
        case "CrossIndustryDocument": return ("zugferd_1", "Rechnung im alten Format ZUGFeRD 1.0")
        default: return ("other", String(root.name.prefix(60)))
        }
    }

    // MARK: Values

    static func text(_ e: SafeXMLElement?, max: Int = 2_000) -> String? {
        guard let t = e?.text.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
        // Code points, not characters: combining marks would make one character of any length.
        return t.unicodeScalars.count > max ? t.prefixScalars(max) + " …" : t
    }

    /// `1234.5` -> `1234.50`; more than two decimals stay as far as they say something. Anything that is no plain decimal is no value.
    static func number(_ raw: String?, decimals: Int = 2) -> String? {
        guard var t = raw?.trimmingCharacters(in: .whitespacesAndNewlines), t.range(of: "^[+-]?[0-9]{1,15}(\\.[0-9]{1,20})?$", options: .regularExpression) != nil else { return nil }
        let negative = t.hasPrefix("-")
        if negative || t.hasPrefix("+") { t.removeFirst() }
        let parts = t.split(separator: ".")
        var whole = String(parts[0].drop { $0 == "0" }), fraction = parts.count > 1 ? String(parts[1]) : ""
        if whole.isEmpty { whole = "0" }
        while fraction.count > decimals, fraction.hasSuffix("0") { fraction.removeLast() }
        while fraction.count < decimals { fraction += "0" }
        let value = fraction.isEmpty ? whole : whole + "." + fraction
        return negative && value.contains(where: { ("1"..."9").contains($0) }) ? "-" + value : value
    }
    static func amount(_ e: SafeXMLElement?) -> String? { number(e?.text) }
    static func plain(_ e: SafeXMLElement?) -> String? { number(e?.text, decimals: 0) }

    /// `yyyy-MM-dd` (UBL, with an optional time zone) or `yyyyMMdd` (CII).
    static func date(_ e: SafeXMLElement?) -> String? {
        guard let t = text(e) else { return nil }
        let digits = t.range(of: "^[0-9]{4}-[0-9]{2}-[0-9]{2}", options: .regularExpression).map { t[$0].replacingOccurrences(of: "-", with: "") }
            ?? (t.range(of: "^[0-9]{8}$", options: .regularExpression) != nil ? t : nil)
        guard let digits, let y = Int(digits.prefix(4)), let m = Int(digits.dropFirst(4).prefix(2)), let d = Int(digits.suffix(2)), ExtractionParsers.isValidDate(y, m, d) else { return nil }
        return ExtractionParsers.format(y, m, d)
    }

    static func country(_ e: SafeXMLElement?) -> String? { text(e).flatMap { $0.range(of: "^[A-Z]{2}$", options: .regularExpression) != nil ? $0 : nil } }
    static func account(_ e: SafeXMLElement?) -> String? { text(e, max: 50).map { $0.filter { !$0.isWhitespace } } }

    static func profile(_ id: String?) -> String {
        guard let id = id?.lowercased() else { return "EN 16931" }
        if id.contains("xrechnung") { return id.contains("extension") ? "XRechnung Extension" : "XRechnung" }
        if id.contains("factur-x") || id.contains("zugferd") {
            for (key, name) in [("minimum", "MINIMUM"), ("basicwl", "BASIC WL"), ("basic", "BASIC"), ("extended", "EXTENDED")] where id.contains(key) { return "ZUGFeRD/Factur-X \(name)" }
            return "ZUGFeRD/Factur-X"
        }
        if id.contains("peppol") { return "Peppol BIS Billing" }
        return "EN 16931"
    }

    /// Size of the decoded file without decoding it.
    static func decodedSize(_ base64: String) -> Int {
        var n = 0, padding = 0
        for c in base64.utf8 { if c == UInt8(ascii: "=") { padding += 1 } else if c > 0x20 { n += 1 } }
        return max(0, (n + padding) / 4 * 3 - padding)
    }

    static func attachment(_ index: Int, id: SafeXMLElement?, description: SafeXMLElement?, object: SafeXMLElement?, url: SafeXMLElement?, payloads: inout [Int: String]) -> EInvoice.Attachment? {
        var a = EInvoice.Attachment(index: index, id: text(id, max: 200), description: text(description))
        if let object, let data = text(object, max: .max) {
            a.filename = DMSSourceIngest.cleanName(object.attributes["filename"])
            a.mime = object.attributes["mimeCode"].map { $0.prefixScalars(100) }
            a.size_bytes = decodedSize(data)
            payloads[index] = data
        }
        // Shown as text only: the hub never opens an address from a stranger's file.
        a.url = text(url)
        return a.size_bytes == nil && a.url == nil ? nil : a
    }
}

// MARK: UBL

private enum UBLInvoice {
    typealias R = EInvoiceReader

    static func read(_ root: SafeXMLElement) -> EInvoiceFile {
        let credit = root.name == "CreditNote"
        let specification = R.text(root.first("CustomizationID"), max: 300)
        var v = EInvoice(syntax: "ubl", profile: R.profile(specification), specification: specification)
        v.number = R.text(root.first("ID"), max: 200)
        v.type_code = R.text(root.first(credit ? "CreditNoteTypeCode" : "InvoiceTypeCode"), max: 10) ?? (credit ? "381" : nil)
        v.issue_date = R.date(root.first("IssueDate"))
        v.due_date = R.date(root.first("DueDate") ?? root.first("PaymentMeans", "PaymentDueDate"))
        v.currency = R.text(root.first("DocumentCurrencyCode"), max: 3)
        v.buyer_reference = R.text(root.first("BuyerReference"), max: 200)
        v.notes = root.all("Note").compactMap { R.text($0, max: 20_000)?.replacingOccurrences(of: "^#[A-Z]{3}#", with: "", options: .regularExpression) }
        v.delivery_date = R.date(root.first("Delivery", "ActualDeliveryDate"))
        v.period_start = R.date(root.first("InvoicePeriod", "StartDate")); v.period_end = R.date(root.first("InvoicePeriod", "EndDate"))
        if let p = root.first("AccountingSupplierParty", "Party") { v.seller = party(p) }
        if let p = root.first("AccountingCustomerParty", "Party") { v.buyer = party(p) }
        v.payee = R.text(root.first("PayeeParty", "PartyName", "Name"))

        func reference(_ kind: String, _ path: SafeXMLElement?) { if let id = R.text(path, max: 200) { v.references.append(.init(kind: kind, id: id)) } }
        reference("order", root.first("OrderReference", "ID"))
        reference("sales_order", root.first("OrderReference", "SalesOrderID"))
        for r in root.all("ContractDocumentReference") { reference("contract", r.first("ID")) }
        for r in root.all("BillingReference") { reference("invoice", r.first("InvoiceDocumentReference", "ID")) }
        reference("delivery_note", root.first("DespatchDocumentReference", "ID"))
        reference("project", root.first("ProjectReference", "ID"))

        for m in root.all("PaymentMeans") {
            let code = m.first("PaymentMeansCode")
            v.payment_reference = v.payment_reference ?? R.text(m.first("PaymentID"), max: 300)
            v.payments.append(.init(means_code: R.text(code, max: 10), means_text: code?.attributes["name"].map { $0.prefixScalars(200) }, iban: R.account(m.first("PayeeFinancialAccount", "ID")),
                                    bic: R.account(m.first("PayeeFinancialAccount", "FinancialInstitutionBranch", "ID")), account_name: R.text(m.first("PayeeFinancialAccount", "Name"), max: 300),
                                    debited_iban: R.account(m.first("PaymentMandate", "PayerFinancialAccount", "ID")), mandate: R.text(m.first("PaymentMandate", "ID"), max: 100)))
        }
        v.payment_terms = root.all("PaymentTerms").compactMap { R.text($0.first("Note"), max: 5_000) }
        v.allowances = root.all("AllowanceCharge").map(allowance)

        // A second total only repeats the tax in the accounting currency.
        let totals = root.all("TaxTotal")
        let total = totals.first { !$0.all("TaxSubtotal").isEmpty } ?? totals.first { $0.first("TaxAmount")?.attributes["currencyID"] == v.currency } ?? totals.first
        v.tax = R.amount(total?.first("TaxAmount"))
        v.taxes = (total?.all("TaxSubtotal") ?? []).map {
            .init(category: R.text($0.first("TaxCategory", "ID"), max: 10), percent: R.plain($0.first("TaxCategory", "Percent")), basis: R.amount($0.first("TaxableAmount")), amount: R.amount($0.first("TaxAmount")),
                  exemption: R.text($0.first("TaxCategory", "TaxExemptionReason")))
        }
        if let m = root.first("LegalMonetaryTotal") {
            v.lines_total = R.amount(m.first("LineExtensionAmount")); v.allowance_total = R.amount(m.first("AllowanceTotalAmount")); v.charge_total = R.amount(m.first("ChargeTotalAmount"))
            v.net = R.amount(m.first("TaxExclusiveAmount")); v.gross = R.amount(m.first("TaxInclusiveAmount")); v.prepaid = R.amount(m.first("PrepaidAmount"))
            v.rounding = R.amount(m.first("PayableRoundingAmount")); v.payable = R.amount(m.first("PayableAmount"))
        }
        let names = credit ? (line: "CreditNoteLine", sub: "SubCreditNoteLine", quantity: "CreditedQuantity") : (line: "InvoiceLine", sub: "SubInvoiceLine", quantity: "InvoicedQuantity")
        func add(_ l: SafeXMLElement, level: Int) {
            v.lines.append(line(l, quantity: names.quantity, level: level))
            for sub in l.all(names.sub) { add(sub, level: level + 1) }   // the nesting is bounded by the depth limit of the reader
        }
        for l in root.all(names.line) { add(l, level: 0) }

        var payloads: [Int: String] = [:]
        for (index, r) in root.all("AdditionalDocumentReference").enumerated() {
            if let a = R.attachment(index, id: r.first("ID"), description: r.first("DocumentDescription"), object: r.first("Attachment", "EmbeddedDocumentBinaryObject"),
                                    url: r.first("Attachment", "ExternalReference", "URI"), payloads: &payloads) { v.attachments.append(a) }
        }
        return EInvoiceFile(invoice: v, payloads: payloads)
    }

    private static func party(_ p: SafeXMLElement) -> EInvoice.Party {
        var out = EInvoice.Party()
        let legal = R.text(p.first("PartyLegalEntity", "RegistrationName")), trading = R.text(p.first("PartyName", "Name"))
        out.name = legal ?? trading
        out.trading_name = legal == trading ? nil : (legal == nil ? nil : trading)
        if let a = p.first("PostalAddress") {
            out.street = [a.first("StreetName"), a.first("AdditionalStreetName"), a.first("AddressLine", "Line")].compactMap { R.text($0) }
            out.postal_code = R.text(a.first("PostalZone"), max: 50); out.city = R.text(a.first("CityName")); out.region = R.text(a.first("CountrySubentity")); out.country = R.country(a.first("Country", "IdentificationCode"))
        }
        for t in p.all("PartyTaxScheme") {
            let id = R.text(t.first("CompanyID"), max: 100)
            if R.text(t.first("TaxScheme", "ID"))?.uppercased() == "VAT" { out.vat_id = out.vat_id ?? id } else { out.tax_number = out.tax_number ?? id }
        }
        out.registration = R.text(p.first("PartyLegalEntity", "CompanyID"), max: 200)
        out.customer_number = R.text(p.first("PartyIdentification", "ID"), max: 200)
        out.contact_name = R.text(p.first("Contact", "Name")); out.phone = R.text(p.first("Contact", "Telephone"), max: 100); out.email = R.text(p.first("Contact", "ElectronicMail"), max: 320)
        return out
    }

    private static func allowance(_ a: SafeXMLElement) -> EInvoice.AllowanceCharge {
        .init(charge: R.text(a.first("ChargeIndicator"))?.lowercased() == "true", reason: R.text(a.first("AllowanceChargeReason")), percent: R.plain(a.first("MultiplierFactorNumeric")), amount: R.amount(a.first("Amount")))
    }

    private static func line(_ l: SafeXMLElement, quantity: String, level: Int) -> EInvoice.Line {
        let item = l.first("Item"), q = l.first(quantity), tax = item?.first("ClassifiedTaxCategory")
        return .init(id: R.text(l.first("ID"), max: 200), name: R.text(item?.first("Name")), description: R.text(item?.first("Description"), max: 5_000), note: R.text(l.first("Note"), max: 5_000),
                     item_number: R.text(item?.first("SellersItemIdentification", "ID"), max: 200), quantity: R.plain(q), unit: q?.attributes["unitCode"].map { $0.prefixScalars(20) },
                     unit_price: R.amount(l.first("Price", "PriceAmount")), price_quantity: R.plain(l.first("Price", "BaseQuantity")), tax_category: R.text(tax?.first("ID"), max: 10), tax_percent: R.plain(tax?.first("Percent")),
                     net: R.amount(l.first("LineExtensionAmount")), period_start: R.date(l.first("InvoicePeriod", "StartDate")), period_end: R.date(l.first("InvoicePeriod", "EndDate")),
                     allowances: l.all("AllowanceCharge").map(allowance), level: level)
    }
}

// MARK: CII

private enum CIIInvoice {
    typealias R = EInvoiceReader

    static func read(_ root: SafeXMLElement) -> EInvoiceFile {
        let specification = R.text(root.first("ExchangedDocumentContext", "GuidelineSpecifiedDocumentContextParameter", "ID"), max: 300)
        var v = EInvoice(syntax: "cii", profile: R.profile(specification), specification: specification)
        let document = root.first("ExchangedDocument"), trade = root.first("SupplyChainTradeTransaction")
        let agreement = trade?.first("ApplicableHeaderTradeAgreement"), delivery = trade?.first("ApplicableHeaderTradeDelivery"), settlement = trade?.first("ApplicableHeaderTradeSettlement")
        v.number = R.text(document?.first("ID"), max: 200)
        v.type_code = R.text(document?.first("TypeCode"), max: 10)
        v.issue_date = R.date(document?.first("IssueDateTime", "DateTimeString"))
        v.notes = (document?.all("IncludedNote") ?? []).compactMap { R.text($0.first("Content"), max: 20_000) }
        v.currency = R.text(settlement?.first("InvoiceCurrencyCode"), max: 3)
        v.buyer_reference = R.text(agreement?.first("BuyerReference"), max: 200)
        if let p = agreement?.first("SellerTradeParty") { v.seller = party(p) }
        if let p = agreement?.first("BuyerTradeParty") { v.buyer = party(p) }
        v.payee = R.text(settlement?.first("PayeeTradeParty", "Name"))
        v.delivery_date = R.date(delivery?.first("ActualDeliverySupplyChainEvent", "OccurrenceDateTime", "DateTimeString"))
        (v.period_start, v.period_end) = period(settlement)

        func reference(_ kind: String, _ e: SafeXMLElement?) { if let id = R.text(e, max: 200) { v.references.append(.init(kind: kind, id: id)) } }
        reference("order", agreement?.first("BuyerOrderReferencedDocument", "IssuerAssignedID"))
        reference("sales_order", agreement?.first("SellerOrderReferencedDocument", "IssuerAssignedID"))
        reference("contract", agreement?.first("ContractReferencedDocument", "IssuerAssignedID"))
        for r in settlement?.all("InvoiceReferencedDocument") ?? [] { reference("invoice", r.first("IssuerAssignedID")) }
        reference("delivery_note", delivery?.first("DespatchAdviceReferencedDocument", "IssuerAssignedID"))
        reference("project", agreement?.first("SpecifiedProcuringProject", "ID"))

        let terms = settlement?.all("SpecifiedTradePaymentTerms") ?? []
        let mandate = terms.lazy.compactMap { R.text($0.first("DirectDebitMandateID"), max: 100) }.first
        v.payment_reference = R.text(settlement?.first("PaymentReference"), max: 300)
        v.payments = (settlement?.all("SpecifiedTradeSettlementPaymentMeans") ?? []).map { m in
            let account = m.first("PayeePartyCreditorFinancialAccount")
            return .init(means_code: R.text(m.first("TypeCode"), max: 10), means_text: R.text(m.first("Information"), max: 200), iban: R.account(account?.first("IBANID") ?? account?.first("ProprietaryID")),
                         bic: R.account(m.first("PayeeSpecifiedCreditorFinancialInstitution", "BICID")), account_name: R.text(account?.first("AccountName"), max: 300),
                         debited_iban: R.account(m.first("PayerPartyDebtorFinancialAccount", "IBANID")), mandate: mandate)
        }
        v.payment_terms = terms.compactMap { R.text($0.first("Description"), max: 5_000) }
        v.due_date = terms.lazy.compactMap { R.date($0.first("DueDateDateTime", "DateTimeString")) }.first
        v.allowances = (settlement?.all("SpecifiedTradeAllowanceCharge") ?? []).map(allowance)
        v.taxes = (settlement?.all("ApplicableTradeTax") ?? []).map {
            .init(category: R.text($0.first("CategoryCode"), max: 10), percent: R.plain($0.first("RateApplicablePercent")), basis: R.amount($0.first("BasisAmount")), amount: R.amount($0.first("CalculatedAmount")),
                  exemption: R.text($0.first("ExemptionReason")))
        }
        if let m = settlement?.first("SpecifiedTradeSettlementHeaderMonetarySummation") {
            v.lines_total = R.amount(m.first("LineTotalAmount")); v.allowance_total = R.amount(m.first("AllowanceTotalAmount")); v.charge_total = R.amount(m.first("ChargeTotalAmount"))
            let taxes = m.all("TaxTotalAmount")
            v.tax = R.amount(taxes.first { $0.attributes["currencyID"] == v.currency } ?? taxes.first)
            v.net = R.amount(m.first("TaxBasisTotalAmount")); v.gross = R.amount(m.first("GrandTotalAmount")); v.prepaid = R.amount(m.first("TotalPrepaidAmount"))
            v.rounding = R.amount(m.first("RoundingAmount")); v.payable = R.amount(m.first("DuePayableAmount"))
        }
        v.lines = (trade?.all("IncludedSupplyChainTradeLineItem") ?? []).map(line)

        var payloads: [Int: String] = [:]
        for (index, r) in (agreement?.all("AdditionalReferencedDocument") ?? []).enumerated() {
            if let a = R.attachment(index, id: r.first("IssuerAssignedID"), description: r.first("Name"), object: r.first("AttachmentBinaryObject"), url: r.first("URIID"), payloads: &payloads) { v.attachments.append(a) }
        }
        return EInvoiceFile(invoice: v, payloads: payloads)
    }

    private static func period(_ e: SafeXMLElement?) -> (String?, String?) {
        let p = e?.first("BillingSpecifiedPeriod")
        return (R.date(p?.first("StartDateTime", "DateTimeString")), R.date(p?.first("EndDateTime", "DateTimeString")))
    }

    private static func party(_ p: SafeXMLElement) -> EInvoice.Party {
        var out = EInvoice.Party()
        out.name = R.text(p.first("Name"))
        let trading = R.text(p.first("SpecifiedLegalOrganization", "TradingBusinessName"))
        out.trading_name = trading == out.name ? nil : trading
        if let a = p.first("PostalTradeAddress") {
            out.street = [a.first("LineOne"), a.first("LineTwo"), a.first("LineThree")].compactMap { R.text($0) }
            out.postal_code = R.text(a.first("PostcodeCode"), max: 50); out.city = R.text(a.first("CityName")); out.region = R.text(a.first("CountrySubDivisionName")); out.country = R.country(a.first("CountryID"))
        }
        for t in p.all("SpecifiedTaxRegistration") {
            guard let id = t.first("ID") else { continue }
            if id.attributes["schemeID"] == "VA" { out.vat_id = out.vat_id ?? R.text(id, max: 100) } else { out.tax_number = out.tax_number ?? R.text(id, max: 100) }
        }
        out.registration = R.text(p.first("SpecifiedLegalOrganization", "ID"), max: 200)
        out.customer_number = R.text(p.first("ID") ?? p.first("GlobalID"), max: 200)
        let contact = p.first("DefinedTradeContact")
        out.contact_name = R.text(contact?.first("PersonName") ?? contact?.first("DepartmentName"))
        out.phone = R.text(contact?.first("TelephoneUniversalCommunication", "CompleteNumber"), max: 100); out.email = R.text(contact?.first("EmailURIUniversalCommunication", "URIID"), max: 320)
        return out
    }

    private static func allowance(_ a: SafeXMLElement) -> EInvoice.AllowanceCharge {
        .init(charge: R.text(a.first("ChargeIndicator", "Indicator"))?.lowercased() == "true", reason: R.text(a.first("Reason")), percent: R.plain(a.first("CalculationPercent")), amount: R.amount(a.first("ActualAmount")))
    }

    private static func line(_ l: SafeXMLElement) -> EInvoice.Line {
        let product = l.first("SpecifiedTradeProduct"), settlement = l.first("SpecifiedLineTradeSettlement"), tax = settlement?.first("ApplicableTradeTax")
        let quantity = l.first("SpecifiedLineTradeDelivery", "BilledQuantity"), price = l.first("SpecifiedLineTradeAgreement", "NetPriceProductTradePrice")
        let (start, end) = period(settlement)
        return .init(id: R.text(l.first("AssociatedDocumentLineDocument", "LineID"), max: 200), name: R.text(product?.first("Name")), description: R.text(product?.first("Description"), max: 5_000),
                     note: R.text(l.first("AssociatedDocumentLineDocument", "IncludedNote", "Content"), max: 5_000), item_number: R.text(product?.first("SellerAssignedID"), max: 200),
                     quantity: R.plain(quantity), unit: quantity?.attributes["unitCode"].map { $0.prefixScalars(20) }, unit_price: R.amount(price?.first("ChargeAmount")), price_quantity: R.plain(price?.first("BasisQuantity")),
                     tax_category: R.text(tax?.first("CategoryCode"), max: 10), tax_percent: R.plain(tax?.first("RateApplicablePercent")), net: R.amount(settlement?.first("SpecifiedTradeSettlementLineMonetarySummation", "LineTotalAmount")),
                     period_start: start, period_end: end, allowances: (settlement?.all("SpecifiedTradeAllowanceCharge") ?? []).map(allowance))
    }
}
