import Foundation

// WP-R5: E-Rechnung (CII D16B, `CrossIndustryInvoice`) aus den eingefrorenen Daten eines finalen Belegs (MODUL-RECHNUNG.md Abschnitt 18).
// Rein und deterministisch: keine Datenbank, keine Uhr, kein Gleitkomma; gleiche Eingabe ergibt gleiche Bytes. Beträge und Sätze sind die
// gespeicherten des Belegs; die Prüfung im Server ist strukturell (Pflichtfelder, Rechenregeln, F-26). Fehlt etwas oder ist eine Steuerfrage
// offen, entsteht keine E-Rechnung, sondern eine Liste der Gründe; nichts wird ersetzt oder erfunden.

/// `en16931` wird als `factur-x.xml` ins PDF eingebettet; `xrechnung` ist die eigenständige XML-Datei nach XRechnung 3.0.
enum InvoiceEInvoiceProfile: String, CaseIterable, Sendable {
    case en16931, xrechnung

    var guideline: String {
        switch self {
        case .en16931: "urn:cen.eu:en16931:2017"
        case .xrechnung: "urn:cen.eu:en16931:2017#compliant#urn:xeinkauf.de:kosit:xrechnung_3.0"
        }
    }
}

/// Steuerkategorien, die sich aus den Belegdaten nicht ergeben. Das ist eine steuerliche Entscheidung (docs/OFFENE-FRAGEN.md F-40):
/// solange sie offen ist, bleibt der Wert leer und der Beleg erhält keine E-Rechnung.
struct InvoiceEInvoiceTaxPolicy: Sendable, Equatable {
    enum Category: Sendable, Equatable { case zeroRated, exempt(reason: String) }
    /// Belege mit Steuerregime `small_business`.
    var smallBusiness: Category?
    /// Positionen mit 0 % in der Regelbesteuerung.
    var zeroRate: Category?
    static let undecided = InvoiceEInvoiceTaxPolicy()

    /// Befreiungsgrund (BT-120) für Belege nach § 19 UStG, Einschätzung „Opus als Steuerberater“ vom 02.12.2026 (docs/EINVOICE-STEUERKATEGORIEN.md).
    /// Keine Steuerberatung im Rechtssinn; vor dem Produktivbetrieb vom Nutzer bzw. der Steuerberatung zu bestätigen.
    static let smallBusinessReason = "Steuerfrei nach § 19 Abs. 1 UStG (Kleinunternehmerregelung)"

    /// Produktstandard: § 19 UStG als Kategorie E mit Hinweistext und ohne Befreiungscode (nicht O). 0 % in der Regelbesteuerung bleibt offen, bis es je Position eine Fallauswahl gibt
    /// (K, G, O, Z sind gesperrt und werden nie geraten).
    static let current = InvoiceEInvoiceTaxPolicy(smallBusiness: .exempt(reason: smallBusinessReason))
}

struct InvoiceEInvoiceIssue: Codable, Sendable, Equatable, Hashable { let field: String; let code: String }

/// Vorausgegangene Rechnung einer Gutschrift (BG-3).
struct InvoiceEInvoiceReference: Sendable, Equatable { let number: String; let issueDate: String }

enum InvoiceEInvoiceOutcome: Sendable, Equatable {
    case xml(Data)
    case unavailable([InvoiceEInvoiceIssue])
    var data: Data? { if case .xml(let d) = self { d } else { nil } }
    var issues: [InvoiceEInvoiceIssue] { if case .unavailable(let i) = self { i } else { [] } }
}

enum InvoiceEInvoice {
    /// Bei jeder Änderung der Ausgabe erhöhen; steht neben dem gespeicherten XML.
    static let generatorVersion = 1

    static func build(_ documentJSON: Data, profile: InvoiceEInvoiceProfile, preceding: InvoiceEInvoiceReference? = nil,
                      policy: InvoiceEInvoiceTaxPolicy = .current) -> InvoiceEInvoiceOutcome {
        func stop(_ field: String, _ code: String) -> InvoiceEInvoiceOutcome { .unavailable([.init(field: field, code: code)]) }
        guard let doc = try? JSONDecoder().decode(Document.self, from: documentJSON) else { return stop("document", "invalid") }
        guard doc.kind == "invoice" || doc.kind == "credit_note" else { return stop("kind", "not_supported") }
        guard doc.status != "draft", doc.status != "preview" else { return stop("status", "not_final") }
        guard let model = Model(doc) else { return stop("totals", "inconsistent") }
        // Die Gutschrift ist im Hub negativ; als Typ 381 stehen die Beträge positiv.
        let creditNote = doc.kind == "credit_note"
        if creditNote, model.gross >= 0 { return stop("lines", "credit_must_be_negative") }

        var issues: [InvoiceEInvoiceIssue] = []
        func issue(_ field: String, _ code: String = "required") {
            let new = InvoiceEInvoiceIssue(field: field, code: code)
            if !issues.contains(new) { issues.append(new) }
        }
        func require(_ field: String, _ value: String?) { if text(value) == nil { issue(field) } }

        // Pflichtfelder
        let sender = doc.sender, buyer = doc.recipient, address = buyer?.address
        require("number", doc.number)
        if date(doc.issue_date) == nil { issue("issue_date") }
        require("sender.sender_name", sender?.sender_name)
        require("sender.country", sender?.country)
        require("sender.vat_id", sender?.vat_id)
        let buyerName = text(buyer?.company_name) ?? text(buyer?.display_name)
        require("recipient.display_name", buyerName)
        require("recipient.address.country", address?.country)
        for (field, value) in [("sender.country", sender?.country), ("recipient.address.country", address?.country)] {
            if let value = text(value), value.uppercased().range(of: "^[A-Z]{2}$", options: .regularExpression) == nil { issue(field, "invalid") }
        }
        if profile == .xrechnung {
            require("buyer_reference", doc.buyer_reference)
            require("sender.postal_code", sender?.postal_code)
            require("sender.city", sender?.city)
            require("sender.phone", sender?.phone)
            require("sender.email", sender?.email)
            require("sender.iban", sender?.iban)
            require("recipient.address.postal_code", address?.postal_code)
            require("recipient.address.city", address?.city)
            require("recipient.email", buyer?.email)
        }
        // BR-CO-09: USt-IdNr. beginnt mit dem Länderkürzel
        for (field, value) in [("sender.vat_id", sender?.vat_id), ("recipient.vat_id", buyer?.vat_id)] {
            if let value = text(value), value.range(of: "^[A-Z]{2}", options: .regularExpression) == nil { issue(field, "invalid") }
        }
        if model.lines.isEmpty { issue("lines") }

        // Steuerkategorien
        let smallBusiness = doc.tax_regime == "small_business"
        var categories: [Decimal: InvoiceEInvoiceTaxPolicy.Category] = [:]  // ohne Eintrag: Regelsatz „S“
        if smallBusiness, model.taxes.contains(where: { $0.rate != 0 || $0.tax != 0 }) {
            issue("tax_regime", "small_business_with_tax")
        } else {
            for tax in model.taxes {
                if smallBusiness {
                    if let c = policy.smallBusiness { categories[tax.rate] = c } else { issue("tax_regime", "tax_category_undecided") }
                } else if tax.rate == 0 {
                    if let c = policy.zeroRate { categories[tax.rate] = c } else { issue("tax_rate", "tax_category_undecided") }
                } else if tax.rate < 0 {
                    issue("tax_rate", "invalid")
                }
            }
        }

        // Zahlungsbedingungen
        var skonto: String?
        if !creditNote, let percent = text(doc.skonto_percent), let days = doc.skonto_days {
            if let value = InvoiceDecimal.parse(percent), rounded(value, 2) == value {
                skonto = "#SKONTO#TAGE=\(days)#PROZENT=\(InvoiceDecimal.string(value, scale: 2))#\n"
            } else {
                issue("skonto_percent", "too_many_decimals")
            }
        }
        let due = doc.due_date.flatMap(date)
        // BR-CO-25: offener Betrag braucht Fälligkeit oder Zahlungsbedingung; den Skontotext gibt es nur auf der Rechnung
        if model.gross * model.sign > 0, due == nil, creditNote || text(doc.skonto_percent) == nil { issue("due_date") }

        guard issues.isEmpty else { return .unavailable(issues) }

        // Ausgabe
        let sign = model.sign
        func money(_ d: Decimal) -> String { InvoiceDecimal.string(d, scale: 2) }
        var x = XMLWriter()
        func tax(_ w: inout XMLWriter, _ name: String, _ rate: Decimal, basis: Decimal? = nil, amount: Decimal? = nil) {
            var code = "S", reason: String?
            switch categories[rate] {
            case .zeroRated?: code = "Z"
            case .exempt(let r)?: code = "E"; reason = r
            case nil: break
            }
            w.element(name) { w in
                if let amount { w.leaf("ram:CalculatedAmount", money(amount)) }
                w.leaf("ram:TypeCode", "VAT")
                // Der Befreiungsgrund gehört nur in die Steueraufschlüsselung (BG-23)
                if basis != nil { w.leaf("ram:ExemptionReason", reason) }
                if let basis { w.leaf("ram:BasisAmount", money(basis)) }
                w.leaf("ram:CategoryCode", code)
                w.leaf("ram:RateApplicablePercent", plain(rate))
            }
        }
        func allowanceCharge(_ w: inout XMLWriter, charge: Bool, amount: Decimal, reason: String, categoryRate: Decimal?) {
            w.element("ram:SpecifiedTradeAllowanceCharge") { w in
                w.element("ram:ChargeIndicator") { $0.leaf("udt:Indicator", charge ? "true" : "false") }
                w.leaf("ram:ActualAmount", money(amount))
                w.leaf("ram:Reason", reason)
                if let categoryRate { tax(&w, "ram:CategoryTradeTax", categoryRate) }
            }
        }

        let monthly = doc.delivery_period == "month"
        x.element("rsm:CrossIndustryInvoice", [
            ("xmlns:rsm", "urn:un:unece:uncefact:data:standard:CrossIndustryInvoice:100"),
            ("xmlns:ram", "urn:un:unece:uncefact:data:standard:ReusableAggregateBusinessInformationEntity:100"),
            ("xmlns:udt", "urn:un:unece:uncefact:data:standard:UnqualifiedDataType:100"),
            ("xmlns:qdt", "urn:un:unece:uncefact:data:standard:QualifiedDataType:100")]) { x in
            x.element("rsm:ExchangedDocumentContext") { x in
                if profile == .xrechnung {
                    x.element("ram:BusinessProcessSpecifiedDocumentContextParameter") { $0.leaf("ram:ID", "urn:fdc:peppol.eu:2017:poacc:billing:01:1.0") }
                }
                x.element("ram:GuidelineSpecifiedDocumentContextParameter") { $0.leaf("ram:ID", profile.guideline) }
            }
            x.element("rsm:ExchangedDocument") { x in
                x.leaf("ram:ID", doc.number)
                x.leaf("ram:TypeCode", creditNote ? "381" : "380")
                x.element("ram:IssueDateTime") { $0.leaf("udt:DateTimeString", date(doc.issue_date), [("format", "102")]) }
                for note in [doc.header_text] + doc.lines.filter({ $0.kind != "item" }).map(\.description) + [doc.footer_text] {
                    if let note = text(note) { x.element("ram:IncludedNote") { $0.leaf("ram:Content", note) } }
                }
            }
            x.element("rsm:SupplyChainTradeTransaction") { x in
                for (index, line) in model.lines.enumerated() {
                    x.element("ram:IncludedSupplyChainTradeLineItem") { x in
                        x.element("ram:AssociatedDocumentLineDocument") { $0.leaf("ram:LineID", String(index + 1)) }
                        x.element("ram:SpecifiedTradeProduct") { x in
                            let description = text(line.description)
                            let name = description?.split(whereSeparator: \.isNewline).first.map(String.init)
                            x.leaf("ram:Name", text(name) ?? "Position \(index + 1)")
                            if description != name { x.leaf("ram:Description", description) }
                        }
                        x.element("ram:SpecifiedLineTradeAgreement") { x in
                            x.element("ram:NetPriceProductTradePrice") { $0.leaf("ram:ChargeAmount", price(line.netPrice)) }
                        }
                        x.element("ram:SpecifiedLineTradeDelivery") { $0.leaf("ram:BilledQuantity", plain(line.quantity), [("unitCode", line.unitCode)]) }
                        x.element("ram:SpecifiedLineTradeSettlement") { x in
                            tax(&x, "ram:ApplicableTradeTax", line.rate)
                            if let allowance = line.allowance {
                                allowanceCharge(&x, charge: allowance < 0, amount: abs(allowance), reason: "Rabatt", categoryRate: nil)
                            }
                            x.element("ram:SpecifiedTradeSettlementLineMonetarySummation") { $0.leaf("ram:LineTotalAmount", money(line.net)) }
                        }
                    }
                }
                x.element("ram:ApplicableHeaderTradeAgreement") { x in
                    x.leaf("ram:BuyerReference", text(doc.buyer_reference))
                    x.element("ram:SellerTradeParty") { x in
                        x.leaf("ram:Name", text(sender?.sender_name))
                        if text(sender?.phone) != nil || text(sender?.email) != nil {
                            x.element("ram:DefinedTradeContact") { x in
                                // Annahme: Kontaktstelle ist der Absendername (es gibt kein eigenes Feld)
                                x.leaf("ram:PersonName", text(sender?.sender_name))
                                if let phone = text(sender?.phone) { x.element("ram:TelephoneUniversalCommunication") { $0.leaf("ram:CompleteNumber", phone) } }
                                if let email = text(sender?.email) { x.element("ram:EmailURIUniversalCommunication") { $0.leaf("ram:URIID", email) } }
                            }
                        }
                        x.address(postcode: text(sender?.postal_code), street: text(sender?.street), city: text(sender?.city), country: text(sender?.country))
                        x.electronicAddress(text(sender?.email))
                        x.registration("VA", text(sender?.vat_id))
                        x.registration("FC", text(sender?.tax_number))
                    }
                    x.element("ram:BuyerTradeParty") { x in
                        x.leaf("ram:Name", buyerName)
                        x.address(postcode: text(address?.postal_code), street: text(address?.street), city: text(address?.city), country: text(address?.country))
                        x.electronicAddress(text(buyer?.email))
                        x.registration("VA", text(buyer?.vat_id))
                    }
                }
                // Das Element ist Pflicht, auch ohne Lieferdatum
                x.element("ram:ApplicableHeaderTradeDelivery", keepEmpty: true) { x in
                    if !monthly, let delivered = doc.delivery_date.flatMap(date) {
                        x.element("ram:ActualDeliverySupplyChainEvent") { x in
                            x.element("ram:OccurrenceDateTime") { $0.leaf("udt:DateTimeString", delivered, [("format", "102")]) }
                        }
                    }
                }
                x.element("ram:ApplicableHeaderTradeSettlement") { x in
                    x.leaf("ram:PaymentReference", doc.number)
                    x.leaf("ram:InvoiceCurrencyCode", doc.currency)
                    if let iban = text(sender?.iban)?.filter({ !$0.isWhitespace }) {
                        x.element("ram:SpecifiedTradeSettlementPaymentMeans") { x in
                            // 58 SEPA-Überweisung, 30 Überweisung
                            x.leaf("ram:TypeCode", doc.currency == "EUR" ? "58" : "30")
                            x.element("ram:PayeePartyCreditorFinancialAccount") { x in
                                x.leaf("ram:IBANID", iban)
                                x.leaf("ram:AccountName", text(sender?.sender_name))
                            }
                            if let bic = text(sender?.bic) { x.element("ram:PayeeSpecifiedCreditorFinancialInstitution") { $0.leaf("ram:BICID", bic) } }
                        }
                    }
                    for total in model.taxes { tax(&x, "ram:ApplicableTradeTax", total.rate, basis: total.net * sign, amount: total.tax * sign) }
                    // BG-14: a supply named by its month is the period from its first to its last day
                    if monthly, let end = doc.delivery_date.flatMap(date) {
                        x.element("ram:BillingSpecifiedPeriod") { x in
                            x.element("ram:StartDateTime") { $0.leaf("udt:DateTimeString", String(end.prefix(6)) + "01", [("format", "102")]) }
                            x.element("ram:EndDateTime") { $0.leaf("udt:DateTimeString", end, [("format", "102")]) }
                        }
                    }
                    for a in model.adjustments { allowanceCharge(&x, charge: a.charge, amount: a.amount, reason: a.reason, categoryRate: a.rate) }
                    if skonto != nil || due != nil {
                        x.element("ram:SpecifiedTradePaymentTerms") { x in
                            x.leaf("ram:Description", skonto, trim: false)
                            if let due { x.element("ram:DueDateDateTime") { $0.leaf("udt:DateTimeString", due, [("format", "102")]) } }
                        }
                    }
                    x.element("ram:SpecifiedTradeSettlementHeaderMonetarySummation") { x in
                        x.leaf("ram:LineTotalAmount", money(model.lines.reduce(0) { $0 + $1.net }))
                        x.leaf("ram:ChargeTotalAmount", money(model.adjustments.filter(\.charge).reduce(0) { $0 + $1.amount }))
                        x.leaf("ram:AllowanceTotalAmount", money(model.adjustments.filter { !$0.charge }.reduce(0) { $0 + $1.amount }))
                        x.leaf("ram:TaxBasisTotalAmount", money(model.net * sign))
                        x.leaf("ram:TaxTotalAmount", money(model.tax * sign), [("currencyID", doc.currency)])
                        x.leaf("ram:GrandTotalAmount", money(model.gross * sign))
                        x.leaf("ram:DuePayableAmount", money(model.gross * sign))
                    }
                    if creditNote, let preceding {
                        x.element("ram:InvoiceReferencedDocument") { x in
                            x.leaf("ram:IssuerAssignedID", preceding.number)
                            if let issued = date(preceding.issueDate) {
                                x.element("ram:FormattedIssueDateTime") { $0.leaf("qdt:DateTimeString", issued, [("format", "102")]) }
                            }
                        }
                    }
                }
            }
        }
        return .xml(Data(x.output.utf8))
    }

    // MARK: Eingabe (Teilmenge von `InvoiceDocuments.fullJSON`)

    private struct Document: Decodable {
        struct Line: Decodable {
            let kind, description: String
            let unit, quantity, second_quantity, unit_price, tax_rate, discount_kind, discount_value: String?
        }
        struct Charge: Decodable { let description, tax_rate, amount: String }
        struct TaxTotal: Decodable { let rate, net, tax, gross: String }
        struct Sender: Decodable { let sender_name, street, postal_code, city, country, tax_number, vat_id, email, phone, bank_name, iban, bic: String? }
        struct Address: Decodable { let street, postal_code, city, country: String? }
        struct Recipient: Decodable { let display_name, company_name, vat_id, email: String?; let address: Address? }

        let kind, status, issue_date, currency, price_mode, rounding_mode, net_total, tax_total, gross_total, discount_total: String
        let number, due_date, delivery_date, discount_percent, discount_amount, header_text, footer_text, tax_regime, skonto_percent, buyer_reference, delivery_period: String?
        let skonto_days: Int?
        let lines: [Line]
        let charges: [Charge]
        let tax_totals: [TaxTotal]
        let sender: Sender?
        let recipient: Recipient?
    }

    // MARK: Beträge

    /// Werte so, wie sie im XML stehen (Gutschrift gespiegelt), bis auf `net`/`tax`/`gross` und `taxes` (gespeicherte Vorzeichen).
    private struct Model {
        struct Line { let description: String; let rate, quantity, netPrice, net: Decimal; let allowance: Decimal?; let unitCode: String }
        struct Adjustment { let charge: Bool; let amount: Decimal; let reason: String; let rate: Decimal }
        struct Tax { let rate, net, tax: Decimal }

        let sign: Decimal
        let lines: [Line]
        let adjustments: [Adjustment]
        let taxes: [Tax]
        let net, tax, gross: Decimal

        /// `nil`: Zahlen fehlen, sind keine Dezimalzahlen oder die gespeicherten Summen passen nicht zusammen.
        init?(_ doc: Document) {
            func dec(_ s: String?) -> Decimal? { s.flatMap(InvoiceDecimal.parse) }
            guard let mode = InvoiceRounding.Mode(rawValue: doc.rounding_mode), let priceMode = InvoiceCalculator.PriceMode(rawValue: doc.price_mode),
                  let net = dec(doc.net_total), let tax = dec(doc.tax_total), let gross = dec(doc.gross_total), let discountTotal = dec(doc.discount_total)
            else { return nil }
            let rounding = InvoiceRounding(mode: mode, scale: 2)
            let sign: Decimal = doc.kind == "credit_note" ? -1 : 1
            var taxes: [Tax] = []
            for t in doc.tax_totals {
                guard let rate = dec(t.rate), let n = dec(t.net), let v = dec(t.tax), let g = dec(t.gross), n + v == g, !taxes.contains(where: { $0.rate == rate })
                else { return nil }
                taxes.append(Tax(rate: rate, net: n, tax: v))
            }
            taxes.sort { $0.rate < $1.rate }
            guard taxes.reduce(0, { $0 + $1.net }) == net, taxes.reduce(0, { $0 + $1.tax }) == tax, net + tax == gross else { return nil }
            /// Faktor vom Eingabemodus auf netto.
            func netFactor(_ rate: Decimal) -> Decimal? {
                if priceMode == .net { return 1 }
                return rate == -100 ? nil : 1 / (1 + rate / 100)
            }

            var lines: [Line] = []
            for l in doc.lines where l.kind == "item" {
                guard let rate = dec(l.tax_rate), let unitPrice = dec(l.unit_price), let quantity = dec(l.quantity), let factor = netFactor(rate),
                      taxes.contains(where: { $0.rate == rate }) else { return nil }
                var second: Decimal?
                if l.second_quantity != nil { guard let s = dec(l.second_quantity) else { return nil }; second = s }
                var discount: InvoiceCalculator.Discount?
                if let kind = l.discount_kind {
                    guard let value = dec(l.discount_value) else { return nil }
                    discount = kind == "percent" ? .percent(value) : .amount(value)
                }
                let value = InvoiceCalculator.Line(taxRate: rate, unitPrice: unitPrice, quantity: quantity, secondQuantity: second, discount: discount).value
                let lineNet = rounding.apply(value * sign * factor)
                var netPrice = rounded(unitPrice * factor, 8), billed = quantity * (second ?? 1) * sign
                // Der Einzelpreis ist nie negativ (BR-27): das Vorzeichen wandert in die Menge
                if netPrice < 0 { netPrice = -netPrice; billed = -billed }
                let allowance = discount == nil ? nil : InvoiceEInvoice.rounded(billed * netPrice, 2) - lineNet
                lines.append(Line(description: l.description, rate: rate, quantity: billed, netPrice: netPrice, net: lineNet,
                                  allowance: allowance == 0 ? nil : allowance, unitCode: InvoiceEInvoice.unitCode(l.unit)))
            }

            var charges: [(rate: Decimal, net: Decimal, reason: String)] = []
            for c in doc.charges {
                guard let rate = dec(c.tax_rate), let amount = dec(c.amount), let factor = netFactor(rate), taxes.contains(where: { $0.rate == rate })
                else { return nil }
                charges.append((rate, rounding.apply(amount * sign * factor), InvoiceEInvoice.text(c.description) ?? "Zusatzkosten"))
            }
            // Je Steuersatz: Versandkosten, dann die Differenz zwischen Positionssumme und gespeichertem Netto (Belegrabatt, Rundung je Satz)
            var adjustments: [Adjustment] = []
            for t in taxes {
                let own = charges.filter { $0.rate == t.rate }
                for c in own where c.net != 0 { adjustments.append(Adjustment(charge: c.net > 0, amount: abs(c.net), reason: c.reason, rate: t.rate)) }
                let difference = lines.filter { $0.rate == t.rate }.reduce(0) { $0 + $1.net } + own.reduce(0) { $0 + $1.net } - t.net * sign
                if difference != 0 {
                    adjustments.append(Adjustment(charge: difference < 0, amount: abs(difference),
                                                  reason: difference > 0 && discountTotal != 0 ? "Rabatt" : "Rundungsdifferenz", rate: t.rate))
                }
            }
            self.sign = sign; self.lines = lines; self.adjustments = adjustments; self.taxes = taxes; self.net = net; self.tax = tax; self.gross = gross
        }
    }

    // MARK: Formate

    /// UN/ECE-Rec.-20-Codes zu den freien Einheitentexten. Annahme: Unbekanntes ist „C62“ (Stück/Einheit).
    private static let unitCodes = [
        "std": "HUR", "h": "HUR", "stunde": "HUR", "stunden": "HUR", "min": "MIN", "minuten": "MIN", "stk": "H87", "stück": "H87", "st": "H87", "m": "MTR", "m²": "MTK", "qm": "MTK", "m2": "MTK",
        "m³": "MTQ", "m3": "MTQ", "kg": "KGM", "g": "GRM", "t": "TNE", "l": "LTR", "tag": "DAY", "tage": "DAY", "woche": "WEE", "wochen": "WEE", "monat": "MON", "monate": "MON", "km": "KMT",
        "jahr": "ANN", "jahre": "ANN", "cm": "CMT", "set": "SET", "paar": "PR",
        "pauschal": "LS", "psch": "LS", "pausch": "LS"
    ]

    private static func unitCode(_ unit: String?) -> String {
        let key = (unit ?? "").trimmingCharacters(in: .whitespaces).lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        return unitCodes[key] ?? "C62"
    }

    private static func rounded(_ value: Decimal, _ scale: Int) -> Decimal { InvoiceRounding(mode: .halfAwayFromZero, scale: scale).apply(value) }

    /// Dezimalzahl ohne überzählige Nullen.
    private static func plain(_ d: Decimal) -> String { NSDecimalNumber(decimal: d).stringValue }

    /// Einzelpreis: mindestens zwei, höchstens acht Nachkommastellen.
    private static func price(_ d: Decimal) -> String {
        let parts = plain(d).split(separator: ".")
        return InvoiceDecimal.string(d, scale: max(2, parts.count > 1 ? parts[1].count : 0))
    }

    /// `YYYY-MM-DD` → `YYYYMMDD` (Format 102).
    private static func date(_ s: String) -> String? {
        s.range(of: "^[0-9]{4}-[0-9]{2}-[0-9]{2}$", options: .regularExpression) == nil ? nil : s.replacingOccurrences(of: "-", with: "")
    }

    /// In XML 1.0 zulässige Zeichen, Zeilenenden vereinheitlicht, Ränder beschnitten; leer = `nil`.
    private static func text(_ s: String?) -> String? {
        guard let s else { return nil }
        let t = XMLWriter.legal(s).trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? nil : t
    }

    /// Eingerücktes XML mit fester Reihenfolge. Elemente ohne Inhalt entfallen.
    private struct XMLWriter {
        private(set) var output = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n"
        private var depth = 0

        static func legal(_ s: String) -> String {
            var out = String.UnicodeScalarView()
            for u in s.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n").unicodeScalars {
                switch u.value {
                case 0x9, 0xA, 0x20...0xD7FF, 0xE000...0xFFFD, 0x10000...0x10FFFF: out.append(u)
                default: break
                }
            }
            return String(out)
        }

        private static func escaped(_ s: String) -> String {
            s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
                .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
        }

        private func open(_ name: String, _ attributes: [(String, String)]) -> String {
            String(repeating: "  ", count: depth) + "<" + name + attributes.map { " \($0.0)=\"\(Self.escaped(Self.legal($0.1)))\"" }.joined()
        }

        mutating func element(_ name: String, _ attributes: [(String, String)] = [], keepEmpty: Bool = false, _ body: (inout XMLWriter) -> Void) {
            let start = output.utf8.count
            let tag = open(name, attributes)
            output += tag + ">\n"
            let inside = output.utf8.count
            depth += 1
            body(&self)
            depth -= 1
            if output.utf8.count > inside {
                output += String(repeating: "  ", count: depth) + "</" + name + ">\n"
            } else {
                output = String(decoding: output.utf8.prefix(start), as: UTF8.self)
                if keepEmpty { output += tag + "/>\n" }
            }
        }

        mutating func leaf(_ name: String, _ value: String?, _ attributes: [(String, String)] = [], trim: Bool = true) {
            guard var value else { return }
            value = Self.legal(value)
            if trim { value = value.trimmingCharacters(in: .whitespacesAndNewlines) }
            guard !value.isEmpty else { return }
            output += open(name, attributes) + ">" + Self.escaped(value) + "</" + name + ">\n"
        }

        mutating func address(postcode: String?, street: String?, city: String?, country: String?) {
            element("ram:PostalTradeAddress") { x in
                x.leaf("ram:PostcodeCode", postcode)
                x.leaf("ram:LineOne", street)
                x.leaf("ram:CityName", city)
                x.leaf("ram:CountryID", country?.uppercased())
            }
        }

        mutating func electronicAddress(_ email: String?) {
            element("ram:URIUniversalCommunication") { $0.leaf("ram:URIID", email, email == nil ? [] : [("schemeID", "EM")]) }
        }

        mutating func registration(_ scheme: String, _ id: String?) {
            element("ram:SpecifiedTaxRegistration") { $0.leaf("ram:ID", id, [("schemeID", scheme)]) }
        }
    }
}
