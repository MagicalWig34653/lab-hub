import Foundation

// WP-R7: Rechenkern für EÜR und USt (MODUL-RECHNUNG.md Abschnitt 7 und 20). Rein und deterministisch: keine Datenbank, keine Uhr, kein Gleitkomma.
// Eingaben sind finale Belege mit ihren gespeicherten Steuersummen, aktive Zahlungszuordnungen und Ausgaben. Jede Summe nennt ihre Herkunftsposten.
// Steuerfachliche Annahmen (keine Steuerberatung, offen auf Karte WP-R7): EÜR nach Zahlung (§ 11 EStG, mit manueller Jahreszuordnung), USt Soll nach Leistungs-
// sonst Belegdatum, Ist nach Zahlung, Vorsteuer nach Rechnungsdatum, unter § 19 UStG kein Vorsteuerabzug, 0 % in der Regelbesteuerung ohne Fallzuordnung.

/// Zeitraum mit Grenzen einschließlich (`JJJJ-MM-TT`). Eingabe `JJJJ`, `JJJJ-Qn` oder `JJJJ-MM`.
struct InvoiceReportPeriod: Sendable, Equatable {
    let from: String
    let to: String

    static func parse(_ s: String) -> InvoiceReportPeriod? {
        let p = s.split(separator: "-", omittingEmptySubsequences: false).map(String.init)
        func digits(_ value: String) -> Bool { value.utf8.allSatisfy { (48...57).contains($0) } }
        guard (1...2).contains(p.count), p[0].count == 4, digits(p[0]), let year = Int(p[0]), year >= 1 else { return nil }
        let y = p[0]
        if p.count == 1 { return InvoiceReportPeriod(from: "\(y)-01-01", to: "\(y)-12-31") }
        let first: Int, last: Int
        if p[1].count == 2, p[1].hasPrefix("Q"), let q = Int(p[1].dropFirst()), (1...4).contains(q) { (first, last) = (q * 3 - 2, q * 3) }
        else if p[1].count == 2, digits(p[1]), let m = Int(p[1]), (1...12).contains(m) { (first, last) = (m, m) }
        else { return nil }
        let leap = year % 4 == 0 && (year % 100 != 0 || year % 400 == 0)
        let days = [31, leap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31][last - 1]
        func two(_ n: Int) -> String { n < 10 ? "0\(n)" : "\(n)" }
        return InvoiceReportPeriod(from: "\(y)-\(two(first))-01", to: "\(y)-\(two(last))-\(two(days))")
    }

    /// ISO-Datum im Zeitraum (Textvergleich genügt bei `JJJJ-MM-TT`).
    func contains(_ date: String) -> Bool { date >= from && date <= to }
}

enum InvoiceTaxRegime: String, Sendable { case standard, smallBusiness = "small_business" }

/// Ausgabekategorien. `vat_payment` ist die an das Finanzamt gezahlte Umsatzsteuer (EÜR-Ausgabe, keine Vorsteuer).
enum InvoiceExpenseCategory: String, Sendable, CaseIterable {
    case goods, services, rent, travel, vehicle, office, telecom, insurance, fees, vatPayment = "vat_payment", other
}

/// Netto und Vorsteuer einer Ausgabe aus Brutto und Satz; eine abweichende Steuer vom Beleg darf angegeben werden.
/// § 13b UStG (WP-R7b): Der Lieferant stellt netto in Rechnung; Brutto = Netto = gezahlter Betrag, die Steuer schuldet der Empfänger (Netto × Satz / 100).
enum InvoiceExpenseAmounts {
    struct Result: Equatable { let net: Decimal; let tax: Decimal; let gross: Decimal }
    enum Failure: Error, Equatable { case grossAmount, taxAmount, taxRate }

    static func derive(gross: Decimal, rate: Decimal, tax given: Decimal?, reverseCharge: Bool = false) -> Swift.Result<Result, Failure> {
        guard gross > 0 else { return .failure(.grossAmount) }
        if reverseCharge {
            guard rate > 0 else { return .failure(.taxRate) }
            let tax = given ?? InvoiceReportCalculator.cents(gross * rate / 100)
            guard tax >= 0, tax <= gross else { return .failure(.taxAmount) }
            return .success(Result(net: gross, tax: tax, gross: gross))
        }
        let tax = given ?? InvoiceReportCalculator.cents(gross * rate / (100 + rate))
        guard tax >= 0, tax <= gross, rate > 0 || tax == 0 else { return .failure(.taxAmount) }
        return .success(Result(net: gross - tax, tax: tax, gross: gross))
    }
}

struct InvoiceReportTaxTotal: Sendable { let rate: Decimal; let net: Decimal; let tax: Decimal; let gross: Decimal }

struct InvoiceReportDocument: Sendable {
    let id: String, number: String, kind: String, issueDate: String, deliveryDate: String?
    let regime: InvoiceTaxRegime
    let grossTotal: Decimal
    let taxTotals: [InvoiceReportTaxTotal]
    var originalServiceDate: String? = nil

    var serviceDate: String { deliveryDate ?? issueDate }
}

struct InvoiceReportAllocation: Sendable {
    let id: String, paymentID: String, documentID: String, paidOn: String; let amount: Decimal
    /// Bei dieser Zuordnung gewährtes Skonto (R3, `skonto_amount`); mindert das Entgelt, ist aber nicht zugeflossen.
    var skonto: Decimal = 0
    /// WP-R7b: `out` ist eine Rückzahlung an den Kunden (zugeordnet zu einer Gutschrift).
    var direction: InvoicePaymentDirection = .in
    var assignedYear: Int? = nil
}

/// WP-R7b: Zahlungsrichtung (`invoice_payments.direction`).
enum InvoicePaymentDirection: String, Sendable { case `in`, out }

/// WP-R7b: Erstattung durch das Finanzamt (Zahlung `kind = tax_refund`, ohne Zuordnung).
struct InvoiceReportTaxRefund: Sendable {
    let id: String, paidOn: String
    let amount: Decimal
    var assignedYear: Int? = nil
}

struct InvoiceReportExpense: Sendable {
    let id: String, expenseDate: String, paidOn: String?
    let category: InvoiceExpenseCategory
    let regime: InvoiceTaxRegime
    let net: Decimal, tax: Decimal, gross: Decimal
    var supplier: String? = nil, reference: String? = nil
    var rev: Int? = nil
    /// § 13b UStG (WP-R7b): `net` = `gross` (gezahlt), `tax` = Steuer des Leistungsempfängers.
    var reverseCharge = false
    /// Anlagegut (WP-R7b): Nutzungsdauer in Jahren; `nil` = gewöhnliche Ausgabe.
    var usefulLifeYears: Int? = nil
    var assignedYear: Int? = nil
}

struct InvoiceReportInput: Sendable {
    var documents: [InvoiceReportDocument] = []
    var allocations: [InvoiceReportAllocation] = []
    var expenses: [InvoiceReportExpense] = []
    var taxRefunds: [InvoiceReportTaxRefund] = []
    var settings = InvoiceReportingSettings()
}

/// Ein Herkunftsposten: woher ein Betrag stammt und wie er in die Summe einging.
struct InvoiceReportSource: Sendable, Equatable {
    enum Kind: String, Sendable { case allocation, document, expense, payment }
    let kind: Kind
    let id: String
    let documentID: String?
    let number: String?
    let date: String
    let bucket: String
    let rate: Decimal?
    let net: Decimal
    let tax: Decimal
    let amount: Decimal
    let method: String
    /// Lieferant und Revision einer Ausgabe (bei Belegen und Zuordnungen `nil`).
    var supplier: String? = nil
    var rev: Int? = nil
    /// Kategorie einer Ausgabe (sonst `nil`), damit sich die Kategoriesummen aufklappen lassen.
    var category: InvoiceExpenseCategory? = nil
    var assignedYear: Int? = nil
}

/// Ein Schritt des Rechenwegs. Entweder Summe eines Felds über die Herkunftsposten der genannten Töpfe (ggf. nur ein Satz oder eine Kategorie)
/// oder Verrechnung früherer Kennzahlen. `figure` ist der Pfad der Zahl in der Antwort. Die Berichtszahlen werden nur hierüber gerechnet.
struct InvoiceReportStep: Sendable, Equatable {
    enum Field: String, Sendable { case net, tax, amount }
    let figure: String
    var sum: Field? = nil
    var buckets: [String] = []
    var rate: Decimal? = nil
    var category: InvoiceExpenseCategory? = nil
    var add: [String] = []
    var subtract: [String] = []
    var value: Decimal = 0
}

/// Sammelt die Schritte eines Berichts und rechnet jeden beim Hinzufügen aus.
private struct InvoiceReportSteps {
    let sources: [InvoiceReportSource]
    var list: [InvoiceReportStep] = []

    mutating func sum(_ figure: String, _ field: InvoiceReportStep.Field, _ buckets: [String], rate: Decimal? = nil, category: InvoiceExpenseCategory? = nil) {
        var step = InvoiceReportStep(figure: figure, sum: field, buckets: buckets, rate: rate, category: category)
        for s in sources where buckets.contains(s.bucket) && (rate == nil || s.rate == rate) && (category == nil || s.category == category) {
            switch field {
            case .net: step.value += s.net
            case .tax: step.value += s.tax
            case .amount: step.value += s.amount
            }
        }
        list.append(step)
    }

    /// Die genannten Kennzahlen müssen schon als Schritt vorliegen.
    mutating func combine(_ figure: String, add: [String], subtract: [String] = []) {
        var step = InvoiceReportStep(figure: figure, add: add, subtract: subtract)
        step.value = add.reduce(0) { $0 + list.value($1) } - subtract.reduce(0) { $0 + list.value($1) }
        list.append(step)
    }
}

extension [InvoiceReportStep] {
    /// Wert einer Kennzahl ohne Satz und Kategorie.
    func value(_ figure: String) -> Decimal { first { $0.figure == figure && $0.rate == nil && $0.category == nil }?.value ?? 0 }
}

struct InvoiceEuerReport: Sendable {
    struct SmallAsset: Sendable {
        let id: String, date: String, reference: String?
        let cost: Decimal
    }

    let period: InvoiceReportPeriod
    var smallAssets: [SmallAsset] = []
    var sources: [InvoiceReportSource] = []
    var calculation: [InvoiceReportStep] = []
    var incomeNet: Decimal { calculation.value("income.net") }
    var incomeVat: Decimal { calculation.value("income.vat") }
    var incomeTaxRefunds: Decimal { calculation.value("income.tax_refunds") }
    var incomeTotal: Decimal { calculation.value("income.total") }
    var expenseNet: Decimal { calculation.value("expenses.net") }
    var expenseInputVat: Decimal { calculation.value("expenses.input_vat") }
    var expenseVatPayments: Decimal { calculation.value("expenses.vat_payments") }
    /// AfA der Anlagegüter im Zeitraum (WP-R7b); GWG zählen unter `expenseNet`.
    var expenseDepreciation: Decimal { calculation.value("expenses.depreciation") }
    var expenseTotal: Decimal { calculation.value("expenses.total") }
    var profit: Decimal { calculation.value("profit") }
}

struct InvoiceVatReport: Sendable {
    enum Basis: String, Codable, Sendable { case accrual, cash }
    struct Output: Sendable, Equatable { let rate: Decimal; var net: Decimal; var tax: Decimal }
    let period: InvoiceReportPeriod
    let basis: Basis
    var sources: [InvoiceReportSource] = []
    var calculation: [InvoiceReportStep] = []
    var outputs: [Output] {
        calculation.filter { $0.figure == "outputs.net" }.compactMap { n in
            guard let rate = n.rate, let t = calculation.first(where: { $0.figure == "outputs.tax" && $0.rate == rate }) else { return nil }
            return Output(rate: rate, net: n.value, tax: t.value)
        }
    }
    var inputTax: Decimal { calculation.value("input_tax") }
    /// § 13b UStG (WP-R7b): Bemessungsgrundlage und Steuer, die der Hub als Leistungsempfänger schuldet.
    var reverseChargeNet: Decimal { calculation.value("reverse_charge.net") }
    var reverseChargeTax: Decimal { calculation.value("reverse_charge.tax") }
    var smallBusinessRevenue: Decimal { calculation.value("small_business_revenue") }
    var zeroRateUndecided: Decimal { calculation.value("zero_rate_undecided") }
    var outputTax: Decimal { calculation.value("output_tax") }
    var payable: Decimal { calculation.value("payable") }
}

enum InvoiceReportCalculator {
    static let notes = [
        "Keine Steuerberatung: Berechnung nach den Annahmen in MODUL-RECHNUNG.md Abschnitt 20, fachliche Freigabe offen.",
        "EÜR nach Zahlungsdatum (§ 11 EStG). Zuordnung zum Nachbarjahr nur für regelmäßig wiederkehrende Zahlungen, die vom 22.12. bis 10.01. gezahlt und fällig waren. USt-Vorauszahlungen mit Dauerfristverlängerung für Dezember fallen nicht darunter. Die Zuordnung wird von Hand gesetzt und verändert die Umsatzsteuer nicht.",
        "Einnahmen sind zugeordnete Zahlungen auf finale Rechnungen; nicht zugeordnete Zahlungen fehlen.",
        "Zahlungen werden im Verhältnis der Steuersummen des Belegs auf Steuersätze aufgeteilt (Bruttoanteil, dann Steuer je Satz, kaufmännisch auf Cent).",
        "Unter § 19 UStG keine Umsatzsteuer und kein Vorsteuerabzug; ausgewiesene Steuer einer Ausgabe ist dann Teil der Ausgabe.",
        "Umsätze zu 0 % in der Regelbesteuerung stehen ohne Fallzuordnung gesondert (EINVOICE-STEUERKATEGORIEN.md).",
        "Soll: vor der Leistung vereinnahmte Anzahlungen zählen im Zeitraum der Zahlung (§ 13 Abs. 1 Nr. 1 Buchst. a Satz 4 UStG), die Leistung zählt nur noch den Rest.",
        "Skonto mindert das Entgelt: Soll korrigiert Entgelt und Umsatzsteuer im Zeitraum der Zahlung (§ 17 UStG), je Steuersatz nach Bruttoanteil; Ist und EÜR zählen nur den gezahlten Betrag.",
        "Rückzahlungen an Kunden (Zahlung mit Richtung „aus“ zu einer Gutschrift) mindern Einnahmen und im Ist die Umsatzsteuer im Zeitraum der Rückzahlung, je Steuersatz nach Bruttoanteil der Gutschrift; im Soll hat schon die Gutschrift das Entgelt gemindert. Erstattungen des Finanzamts sind Betriebseinnahme in eigener Zeile und keine Umsatzsteuer.",
        "§ 13b UStG (Ausgabe mit reverse_charge): Steuer nach § 13b und Vorsteuer in gleicher Höhe im Zeitraum des Rechnungsdatums, unter § 19 UStG nur die Steuer; die EÜR zählt den gezahlten Nettobetrag, die Steuer geht über die Voranmeldung (Zahlung an das Finanzamt: Kategorie vat_payment).",
        "Anlagegüter (Ausgabe mit useful_life_years): GWG (§ 6 Abs. 2 EStG) bis zur Mandantengrenze (höchstens 800 EUR netto, vor 2018 410 EUR) im Anschaffungsjahr. Bei gewähltem Sammelposten gilt die Wahl für das ganze Anschaffungsjahr; der Posten wird über fünf Jahre aufgelöst. Sonst lineare AfA monatsgenau ab Anschaffung, unabhängig von der Zahlung. Die Vorsteuer bleibt Ausgabe im Zahljahr; unter § 19 UStG gehört die Steuer zu den Anschaffungskosten.",
        "Nicht enthalten: degressive AfA und Sonderabschreibungen (§ 7g EStG) sowie der Restbuchwert beim Abgang eines Anlageguts. Diese Fälle außerhalb des Hubs berücksichtigen."
    ]

    static let accrualCreditNoteHint = "Gutschriften stehen im Zeitraum der ursprünglichen Leistung. Bei einem späteren Nachlass oder einer Rückzahlung gehört die Minderung in den Zeitraum dieser Änderung (§ 17 UStG). Bitte vor der Voranmeldung prüfen."

    static func cents(_ v: Decimal) -> Decimal { InvoiceRounding.default.apply(v) }
    private static func fmt(_ v: Decimal) -> String { InvoiceDecimal.string(v, scale: 2) }
    private static func rateText(_ v: Decimal) -> String { "\(v)" }

    struct Share { let rate: Decimal; let net: Decimal; let tax: Decimal; let gross: Decimal; let method: String }

    /// Teilt einen gezahlten Betrag auf die Steuersätze des Belegs auf: Bruttoanteil je Satz (Rest auf den größten Anteil), dann Steuer je Satz.
    static func split(_ amount: Decimal, of doc: InvoiceReportDocument) -> [Share] {
        let lines = doc.taxTotals.sorted { $0.rate > $1.rate }
        guard doc.grossTotal != 0, !lines.isEmpty else {
            return [Share(rate: lines.first?.rate ?? 0, net: amount, tax: 0, gross: amount, method: "Beleg ohne Bruttosumme: \(fmt(amount)) netto")]
        }
        var grossShares = lines.map { cents(amount * $0.gross / doc.grossTotal) }
        if let big = lines.indices.max(by: { abs(lines[$0].gross) < abs(lines[$1].gross) }) {
            grossShares[big] += amount - grossShares.reduce(0, +)
        }
        return lines.indices.map { i in
            let l = lines[i], g = grossShares[i]
            let tax = l.gross == 0 ? 0 : cents(g * l.tax / l.gross)
            return Share(rate: l.rate, net: g - tax, tax: tax, gross: g,
                         method: "\(fmt(amount)) × \(fmt(l.gross)) / \(fmt(doc.grossTotal)) = \(fmt(g)) brutto zu \(rateText(l.rate)) %, Steuer \(fmt(g)) × \(fmt(l.tax)) / \(fmt(l.gross)) = \(fmt(tax))")
        }
    }

    private static func expenseSource(_ e: InvoiceReportExpense, date: String, bucket: String, net: Decimal, tax: Decimal, method: String, assignedYear: Int? = nil) -> InvoiceReportSource {
        InvoiceReportSource(kind: .expense, id: e.id, documentID: nil, number: e.reference, date: date, bucket: bucket, rate: nil, net: net, tax: tax, amount: net + tax,
                            method: method + InvoiceAssignedYear.annotation(assignedYear), supplier: e.supplier, rev: e.rev, category: e.category, assignedYear: assignedYear)
    }

    /// GWG-Grenze nach § 6 Abs. 2 EStG (Anschaffungskosten netto, ohne Vorsteuer, auch unter § 19 UStG; R 6.13 EStR) zum Anschaffungsdatum:
    /// 410 EUR bis 31.12.2017, 800 EUR ab 01.01.2018 (docs/RECHTSPRUEFUNG-R7B.md). Linos Regel F-44 (3); bei Änderung nur hier anpassen.
    static func gwgLimit(on date: String) -> Decimal { date < "2018-01-01" ? 410 : 800 }

    /// Monatsnummer seit Jahr 0 aus `JJJJ-MM-TT`.
    private static func monthIndex(_ date: String) -> Int {
        let p = date.split(separator: "-")
        return (Int(p[0]) ?? 0) * 12 + (Int(p.count > 1 ? p[1] : "1") ?? 1) - 1
    }

    /// Anlagegut in der EÜR (WP-R7b): GWG voll im Anschaffungsjahr, sonst lineare AfA monatsgenau; kumuliert gerundet, damit die Summe über die
    /// Nutzungsdauer genau die Anschaffungskosten ergibt. Die Vorsteuer (Regelbesteuerung, ohne § 13b) bleibt Ausgabe im Zahljahr.
    private static func asset(_ e: InvoiceReportExpense, years: Int, period: InvoiceReportPeriod, settings: InvoiceReportingSettings, into r: inout InvoiceEuerReport) {
        let net = e.reverseCharge ? e.gross : e.gross - e.tax
        let cost = e.regime == .standard || e.reverseCharge ? net : e.gross
        let acquiredYear = Int(e.expenseDate.prefix(4)) ?? 0
        let pooled = settings.pool_years.contains(acquiredYear)
        let limit = pooled ? (e.expenseDate < "2018-01-01" ? Decimal(150) : Decimal(250)) : settings.smallAssetLimit(on: e.expenseDate)
        if pooled, net > limit, net <= 1000 {
            let fromYear = Int(period.from.prefix(4)) ?? 0
            let age = fromYear - acquiredYear
            let recognitionDate = age == 0 ? e.expenseDate : String(period.from.prefix(4)) + "-01-01"
            if (0..<5).contains(age), period.contains(recognitionDate) {
                let current = cents(cost * Decimal(age + 1) / 5)
                let previous = cents(cost * Decimal(age) / 5)
                r.sources.append(expenseSource(e, date: recognitionDate, bucket: "depreciation", net: current - previous, tax: 0,
                                               method: "Sammelposten (§ 6 Abs. 2a EStG) \(acquiredYear): ein Fünftel von \(fmt(cost)), Jahr \(age + 1) von 5"))
            }
        } else if net <= limit {
            if period.contains(e.expenseDate) {
                let registerLimit: Decimal = e.expenseDate < "2018-01-01" ? 150 : 250
                if net > registerLimit {
                    r.smallAssets.append(.init(id: e.id, date: e.expenseDate, reference: e.reference, cost: cost))
                }
                r.sources.append(expenseSource(e, date: e.expenseDate, bucket: "expense", net: cost, tax: 0,
                                               method: "GWG (§ 6 Abs. 2 EStG): \(fmt(net)) netto bis \(fmt(limit)), Anschaffungskosten \(fmt(cost)) voll im Anschaffungsjahr \(e.expenseDate.prefix(4))"))
            }
        } else {
            let months = years * 12, start = monthIndex(e.expenseDate)
            func elapsed(_ index: Int) -> Int { min(max(index - start + 1, 0), months) }
            let nUp = elapsed(monthIndex(period.to)), nBefore = elapsed(monthIndex(period.from) - 1)
            let upTo = cents(cost * Decimal(nUp) / Decimal(months)), before = cents(cost * Decimal(nBefore) / Decimal(months))
            if upTo != before {
                r.sources.append(expenseSource(e, date: max(e.expenseDate, period.from), bucket: "depreciation", net: upTo - before, tax: 0,
                                               method: "AfA linear: Anschaffungskosten \(fmt(cost)) über \(years) Jahre (\(months) Monate ab \(e.expenseDate.prefix(7))); "
                                                       + "\(fmt(cost)) × \(nUp) / \(months) = \(fmt(upTo)) minus \(fmt(cost)) × \(nBefore) / \(months) = \(fmt(before))"))
            }
        }
        if e.regime == .standard, !e.reverseCharge, e.tax != 0, let paid = e.paidOn,
           period.contains(InvoiceAssignedYear.date(paidOn: paid, year: e.assignedYear)) {
            r.sources.append(expenseSource(e, date: paid, bucket: "expense", net: 0, tax: e.tax,
                                           method: "Anlagegut: Vorsteuer \(fmt(e.tax)) im Zahljahr; Anschaffungskosten über AfA/GWG", assignedYear: e.assignedYear))
        }
    }

    static func euer(_ input: InvoiceReportInput, period: InvoiceReportPeriod) -> InvoiceEuerReport {
        var r = InvoiceEuerReport(period: period)
        let docs = Dictionary(input.documents.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for a in input.allocations where period.contains(InvoiceAssignedYear.date(paidOn: a.paidOn, year: a.assignedYear)) {
            guard let d = docs[a.documentID] else { continue }
            // Rückzahlung an den Kunden (WP-R7b): dieselbe Aufteilung nach der Gutschrift, mit umgekehrtem Vorzeichen im Abflussjahr.
            let out = a.direction == .out, sign: Decimal = out ? -1 : 1
            for share in split(a.amount, of: d) {
                let tax = sign * (d.regime == .smallBusiness ? 0 : share.tax), gross = sign * share.gross, net = gross - tax
                r.sources.append(InvoiceReportSource(kind: .allocation, id: a.id, documentID: d.id, number: d.number, date: a.paidOn, bucket: out ? "refund" : "income", rate: share.rate,
                                                     net: net, tax: tax, amount: gross,
                                                     method: (out ? "Rückzahlung an den Kunden \(a.paidOn) mindert die Einnahmen: " : "Zahlung \(a.paidOn): ") + share.method + InvoiceAssignedYear.annotation(a.assignedYear), assignedYear: a.assignedYear))
            }
        }
        for t in input.taxRefunds where period.contains(InvoiceAssignedYear.date(paidOn: t.paidOn, year: t.assignedYear)) {
            r.sources.append(InvoiceReportSource(kind: .payment, id: t.id, documentID: nil, number: nil, date: t.paidOn, bucket: "tax_refund", rate: nil, net: t.amount, tax: 0,
                                                 amount: t.amount, method: "Erstattung des Finanzamts \(t.paidOn): \(fmt(t.amount)) Betriebseinnahme, keine Umsatzsteuer" + InvoiceAssignedYear.annotation(t.assignedYear), assignedYear: t.assignedYear))
        }
        for e in input.expenses {
            if let years = e.usefulLifeYears, e.category != .vatPayment { asset(e, years: years, period: period, settings: input.settings, into: &r); continue }
            guard let paid = e.paidOn, period.contains(InvoiceAssignedYear.date(paidOn: paid, year: e.assignedYear)) else { continue }
            if e.category == .vatPayment {
                r.sources.append(expenseSource(e, date: paid, bucket: "vat_payment", net: e.gross, tax: 0, method: "an das Finanzamt gezahlte Umsatzsteuer \(fmt(e.gross))", assignedYear: e.assignedYear))
            } else if e.reverseCharge {
                r.sources.append(expenseSource(e, date: paid, bucket: "expense", net: e.gross, tax: 0,
                                               method: "§ 13b UStG: \(fmt(e.gross)) netto an den Lieferanten gezahlt; die Steuer \(fmt(e.tax)) steht im USt-Bericht, keine Vorsteuer in der EÜR", assignedYear: e.assignedYear))
            } else if e.regime == .smallBusiness {
                r.sources.append(expenseSource(e, date: paid, bucket: "expense", net: e.gross, tax: 0, method: "§ 19 UStG: kein Vorsteuerabzug, Ausgabe brutto \(fmt(e.gross))", assignedYear: e.assignedYear))
            } else {
                r.sources.append(expenseSource(e, date: paid, bucket: "expense", net: e.net, tax: e.tax, method: "netto \(fmt(e.net)) und Vorsteuer \(fmt(e.tax))", assignedYear: e.assignedYear))
            }
        }
        var c = InvoiceReportSteps(sources: r.sources)
        c.sum("income.net", .net, ["income", "refund"])
        c.sum("income.vat", .tax, ["income", "refund"])
        c.sum("income.tax_refunds", .amount, ["tax_refund"])
        c.combine("income.total", add: ["income.net", "income.vat", "income.tax_refunds"])
        c.sum("expenses.net", .net, ["expense"])
        c.sum("expenses.input_vat", .tax, ["expense"])
        c.sum("expenses.vat_payments", .amount, ["vat_payment"])
        c.sum("expenses.depreciation", .amount, ["depreciation"])
        c.combine("expenses.total", add: ["expenses.net", "expenses.input_vat", "expenses.vat_payments", "expenses.depreciation"])
        c.combine("profit", add: ["income.total"], subtract: ["expenses.total"])
        for category in Set(r.sources.compactMap(\.category)).sorted(by: { $0.rawValue < $1.rawValue }) {
            for (name, field) in [("net", InvoiceReportStep.Field.net), ("tax", .tax), ("total", .amount)] {
                c.sum("expense_categories.\(name)", field, ["expense", "vat_payment", "depreciation"], category: category)
            }
        }
        r.calculation = c.list
        return r
    }

    static func vat(_ input: InvoiceReportInput, period: InvoiceReportPeriod, basis: InvoiceVatReport.Basis, cashFrom: String? = nil) -> InvoiceVatReport {
        var r = InvoiceVatReport(period: period, basis: basis)
        func add(_ kind: InvoiceReportSource.Kind, id: String, doc: InvoiceReportDocument, date: String, rate: Decimal, net: Decimal, tax: Decimal, gross: Decimal, method: String) {
            let bucket: String
            if doc.regime == .smallBusiness { bucket = "small_business" }
            else if rate == 0 { bucket = "zero_rate_undecided" }
            else { bucket = "output" }
            r.sources.append(InvoiceReportSource(kind: kind, id: id, documentID: doc.id, number: doc.number, date: date, bucket: bucket, rate: rate,
                                                 net: bucket == "small_business" ? gross : net, tax: bucket == "output" ? tax : 0, amount: gross, method: method))
        }
        let docs = Dictionary(input.documents.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        // A credit or a payment keeps the basis of the underlying service across the effective date.
        func usesAccrual(_ doc: InvoiceReportDocument) -> Bool {
            if let cashFrom { return (doc.originalServiceDate ?? doc.serviceDate) < cashFrom }
            return basis == .accrual
        }
        // Anzahlungen: vor der Leistung vereinnahmtes Entgelt wird im Zeitraum der Zahlung versteuert (§ 13 Abs. 1 Nr. 1 Buchst. a Satz 4 UStG)
        // und mindert die Steuer bei der Leistung.
        let early = input.allocations.filter { a in a.direction == .in && docs[a.documentID].map { usesAccrual($0) && a.paidOn < $0.serviceDate } == true }
        let earlyByDocument = Dictionary(grouping: early, by: \.documentID)
        for d in input.documents where usesAccrual(d) {
            let date = d.serviceDate
            guard period.contains(date) else { continue }
            for t in d.taxTotals {
                add(.document, id: d.id, doc: d, date: date, rate: t.rate, net: t.net, tax: t.tax, gross: t.gross,
                    method: "Soll: \(d.deliveryDate == nil ? "Belegdatum" : "Leistungsdatum") \(date), Steuersumme \(rateText(t.rate)) % des Belegs")
            }
            for a in earlyByDocument[d.id, default: []] {
                for s in split(a.amount, of: d) {
                    add(.allocation, id: a.id, doc: d, date: date, rate: s.rate, net: -s.net, tax: -s.tax, gross: -s.gross,
                        method: "Soll: Anzahlung vom \(a.paidOn) schon im Zeitraum der Zahlung versteuert, mindert die Steuer bei der Leistung \(date): " + s.method)
                }
            }
        }
        for a in early where period.contains(a.paidOn) {
            guard let d = docs[a.documentID] else { continue }
            for s in split(a.amount, of: d) {
                add(.allocation, id: a.id, doc: d, date: a.paidOn, rate: s.rate, net: s.net, tax: s.tax, gross: s.gross,
                    method: "Soll: Anzahlung \(a.paidOn) vor der Leistung \(d.deliveryDate ?? d.issueDate), Steuer im Zeitraum der Zahlung (§ 13 Abs. 1 Nr. 1 Buchst. a Satz 4 UStG): " + s.method)
            }
        }
        // Skonto mindert das Entgelt im Zeitraum der Zahlung (§ 17 UStG), anteilig je Satz wie eine Teilzahlung.
        for a in input.allocations where a.skonto != 0 && period.contains(a.paidOn) {
            guard let d = docs[a.documentID], usesAccrual(d) else { continue }
            for s in split(a.skonto, of: d) {
                add(.allocation, id: a.id, doc: d, date: a.paidOn, rate: s.rate, net: -s.net, tax: -s.tax, gross: -s.gross,
                    method: "Soll: Skonto \(fmt(a.skonto)) bei Zahlung \(a.paidOn) mindert Entgelt und Steuer (§ 17 UStG): " + s.method)
            }
        }
        for a in input.allocations where period.contains(a.paidOn) {
            guard let d = docs[a.documentID], !usesAccrual(d) else { continue }
            for s in split(a.amount, of: d) {
                if a.direction == .out {
                    add(.allocation, id: a.id, doc: d, date: a.paidOn, rate: s.rate, net: -s.net, tax: -s.tax, gross: -s.gross,
                        method: "Ist: Rückzahlung an den Kunden \(a.paidOn) mindert Entgelt und Steuer: " + s.method)
                } else {
                    add(.allocation, id: a.id, doc: d, date: a.paidOn, rate: s.rate, net: s.net, tax: s.tax, gross: s.gross, method: "Ist: Zahlung \(a.paidOn): " + s.method)
                }
            }
        }
        // § 13b UStG: Steuer des Leistungsempfängers und (außer unter § 19) Vorsteuer in gleicher Höhe, beide nach Rechnungsdatum.
        for e in input.expenses where period.contains(e.expenseDate) && e.category != .vatPayment && e.reverseCharge {
            let deductible = e.regime == .standard
            r.sources.append(expenseSource(e, date: e.expenseDate, bucket: "reverse_charge", net: e.net, tax: e.tax,
                                           method: "§ 13b UStG: Steuer des Leistungsempfängers \(fmt(e.tax)) auf \(fmt(e.net)) netto nach Rechnungsdatum \(e.expenseDate)"
                                                   + (deductible ? "" : "; § 19 UStG: kein Vorsteuerabzug")))
            if deductible {
                r.sources.append(expenseSource(e, date: e.expenseDate, bucket: "input", net: e.net, tax: e.tax,
                                               method: "§ 13b UStG: Vorsteuer in gleicher Höhe \(fmt(e.tax)) (§ 15 Abs. 1 Nr. 4 UStG), Rechnungsdatum \(e.expenseDate)"))
            }
        }
        for e in input.expenses where period.contains(e.expenseDate) && e.category != .vatPayment && !e.reverseCharge && e.regime == .standard && e.tax != 0 {
            r.sources.append(expenseSource(e, date: e.expenseDate, bucket: "input", net: e.net, tax: e.tax, method: "Vorsteuer nach Rechnungsdatum \(e.expenseDate)"))
        }
        var c = InvoiceReportSteps(sources: r.sources)
        for rate in Set(r.sources.filter { $0.bucket == "output" }.compactMap(\.rate)).sorted(by: >) {
            c.sum("outputs.net", .net, ["output"], rate: rate)
            c.sum("outputs.tax", .tax, ["output"], rate: rate)
        }
        c.sum("output_tax", .tax, ["output"])
        c.sum("reverse_charge.net", .net, ["reverse_charge"])
        c.sum("reverse_charge.tax", .tax, ["reverse_charge"])
        c.sum("input_tax", .tax, ["input"])
        c.combine("payable", add: ["output_tax", "reverse_charge.tax"], subtract: ["input_tax"])
        c.sum("small_business_revenue", .amount, ["small_business"])
        c.sum("zero_rate_undecided", .net, ["zero_rate_undecided"])
        r.calculation = c.list
        return r
    }
}
