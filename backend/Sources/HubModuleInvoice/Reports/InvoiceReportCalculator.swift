import Foundation

// WP-R7: Rechenkern für EÜR und USt (MODUL-RECHNUNG.md Abschnitt 7 und 20). Rein und deterministisch: keine Datenbank, keine Uhr, kein Gleitkomma.
// Eingaben sind finale Belege mit ihren gespeicherten Steuersummen, aktive Zahlungszuordnungen und Ausgaben. Jede Summe nennt ihre Herkunftsposten.
// Steuerfachliche Annahmen (keine Steuerberatung, offen auf Karte WP-R7): EÜR nach Zahlung (§ 11 EStG, ohne 10-Tage-Regel), USt Soll nach Leistungs-
// sonst Belegdatum, Ist nach Zahlung, Vorsteuer nach Rechnungsdatum, unter § 19 UStG kein Vorsteuerabzug, 0 % in der Regelbesteuerung ohne Fallzuordnung.

/// Zeitraum mit Grenzen einschließlich (`JJJJ-MM-TT`). Eingabe `JJJJ`, `JJJJ-Qn` oder `JJJJ-MM`.
struct InvoiceReportPeriod: Sendable, Equatable {
    let from: String
    let to: String

    static func parse(_ s: String) -> InvoiceReportPeriod? {
        let p = s.split(separator: "-", omittingEmptySubsequences: false).map(String.init)
        guard (1...2).contains(p.count), p[0].count == 4, let year = Int(p[0]), year >= 1 else { return nil }
        let y = p[0]
        if p.count == 1 { return InvoiceReportPeriod(from: "\(y)-01-01", to: "\(y)-12-31") }
        let first: Int, last: Int
        if p[1].count == 2, p[1].hasPrefix("Q"), let q = Int(p[1].dropFirst()), (1...4).contains(q) { (first, last) = (q * 3 - 2, q * 3) }
        else if p[1].count == 2, p[1].allSatisfy(\.isASCII), let m = Int(p[1]), (1...12).contains(m) { (first, last) = (m, m) }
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
}

struct InvoiceReportAllocation: Sendable {
    let id: String, paymentID: String, documentID: String, paidOn: String; let amount: Decimal
    /// Bei dieser Zuordnung gewährtes Skonto (R3, `skonto_amount`); mindert das Entgelt, ist aber nicht zugeflossen.
    var skonto: Decimal = 0
    /// WP-R7b: `out` ist eine Rückzahlung an den Kunden (zugeordnet zu einer Gutschrift).
    var direction: InvoicePaymentDirection = .in
}

/// WP-R7b: Zahlungsrichtung (`invoice_payments.direction`).
enum InvoicePaymentDirection: String, Sendable { case `in`, out }

/// WP-R7b: Erstattung durch das Finanzamt (Zahlung `kind = tax_refund`, ohne Zuordnung).
struct InvoiceReportTaxRefund: Sendable { let id: String, paidOn: String; let amount: Decimal }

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
}

struct InvoiceReportInput: Sendable {
    var documents: [InvoiceReportDocument] = []
    var allocations: [InvoiceReportAllocation] = []
    var expenses: [InvoiceReportExpense] = []
    var taxRefunds: [InvoiceReportTaxRefund] = []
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
}

struct InvoiceEuerReport: Sendable {
    let period: InvoiceReportPeriod
    var incomeNet: Decimal = 0, incomeVat: Decimal = 0, incomeTaxRefunds: Decimal = 0
    var expenseNet: Decimal = 0, expenseInputVat: Decimal = 0, expenseVatPayments: Decimal = 0
    /// AfA der Anlagegüter im Zeitraum (WP-R7b); GWG zählen unter `expenseNet`.
    var expenseDepreciation: Decimal = 0
    var sources: [InvoiceReportSource] = []
    var incomeTotal: Decimal { incomeNet + incomeVat + incomeTaxRefunds }
    var expenseTotal: Decimal { expenseNet + expenseInputVat + expenseVatPayments + expenseDepreciation }
    var profit: Decimal { incomeTotal - expenseTotal }
}

struct InvoiceVatReport: Sendable {
    enum Basis: String, Sendable { case accrual, cash }
    struct Output: Sendable, Equatable { let rate: Decimal; var net: Decimal; var tax: Decimal }
    let period: InvoiceReportPeriod
    let basis: Basis
    var outputs: [Output] = []
    var inputTax: Decimal = 0
    /// § 13b UStG (WP-R7b): Bemessungsgrundlage und Steuer, die der Hub als Leistungsempfänger schuldet.
    var reverseChargeNet: Decimal = 0, reverseChargeTax: Decimal = 0
    var smallBusinessRevenue: Decimal = 0
    var zeroRateUndecided: Decimal = 0
    var sources: [InvoiceReportSource] = []
    var outputTax: Decimal { outputs.reduce(0) { $0 + $1.tax } }
    var payable: Decimal { outputTax + reverseChargeTax - inputTax }
}

enum InvoiceReportCalculator {
    static let notes = [
        "Keine Steuerberatung: Berechnung nach den Annahmen in MODUL-RECHNUNG.md Abschnitt 20, fachliche Freigabe offen.",
        "EÜR nach Zahlungsdatum (Zufluss/Abfluss, § 11 EStG); die 10-Tage-Regel für regelmäßig wiederkehrende Zahlungen ist nicht abgebildet.",
        "Einnahmen sind zugeordnete Zahlungen auf finale Rechnungen; nicht zugeordnete Zahlungen fehlen.",
        "Zahlungen werden im Verhältnis der Steuersummen des Belegs auf Steuersätze aufgeteilt (Bruttoanteil, dann Steuer je Satz, kaufmännisch auf Cent).",
        "Unter § 19 UStG keine Umsatzsteuer und kein Vorsteuerabzug; ausgewiesene Steuer einer Ausgabe ist dann Teil der Ausgabe.",
        "Umsätze zu 0 % in der Regelbesteuerung stehen ohne Fallzuordnung gesondert (EINVOICE-STEUERKATEGORIEN.md).",
        "Skonto mindert das Entgelt: Soll korrigiert Entgelt und Umsatzsteuer im Zeitraum der Zahlung (§ 17 UStG), je Steuersatz nach Bruttoanteil; Ist und EÜR zählen nur den gezahlten Betrag.",
        "Rückzahlungen an Kunden (Zahlung mit Richtung „aus“ zu einer Gutschrift) mindern Einnahmen und im Ist die Umsatzsteuer im Zeitraum der Rückzahlung, je Steuersatz nach Bruttoanteil der Gutschrift; im Soll hat schon die Gutschrift das Entgelt gemindert. Erstattungen des Finanzamts sind Betriebseinnahme in eigener Zeile und keine Umsatzsteuer.",
        "§ 13b UStG (Ausgabe mit reverse_charge): Steuer nach § 13b und Vorsteuer in gleicher Höhe im Zeitraum des Rechnungsdatums, unter § 19 UStG nur die Steuer; die EÜR zählt den gezahlten Nettobetrag, die Steuer geht über die Voranmeldung (Zahlung an das Finanzamt: Kategorie vat_payment).",
        "Anlagegüter (Ausgabe mit useful_life_years): bis 800 EUR netto GWG (§ 6 Abs. 2 EStG), voll im Anschaffungsjahr (Rechnungsdatum); darüber lineare AfA monatsgenau ab dem Anschaffungsmonat über die Nutzungsdauer, unabhängig von der Zahlung. Die Vorsteuer bleibt Ausgabe im Zahljahr; unter § 19 UStG gehört die Steuer zu den Anschaffungskosten.",
        "Nicht enthalten: Sammelposten (§ 6 Abs. 2a EStG), degressive AfA und Sonderabschreibungen (§ 7g EStG) sowie der Restbuchwert beim Abgang eines Anlageguts. Diese Fälle außerhalb des Hubs berücksichtigen."
    ]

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

    private static func expenseSource(_ e: InvoiceReportExpense, date: String, bucket: String, net: Decimal, tax: Decimal, method: String) -> InvoiceReportSource {
        InvoiceReportSource(kind: .expense, id: e.id, documentID: nil, number: e.reference, date: date, bucket: bucket, rate: nil, net: net, tax: tax, amount: net + tax,
                            method: method, supplier: e.supplier, rev: e.rev)
    }

    /// GWG-Grenze nach § 6 Abs. 2 EStG (Anschaffungskosten netto, ohne Vorsteuer). Linos Regel F-44 (3); bei Änderung nur hier anpassen.
    static let gwgLimit: Decimal = 800

    /// Monatsnummer seit Jahr 0 aus `JJJJ-MM-TT`.
    private static func monthIndex(_ date: String) -> Int {
        let p = date.split(separator: "-")
        return (Int(p[0]) ?? 0) * 12 + (Int(p.count > 1 ? p[1] : "1") ?? 1) - 1
    }

    /// Anlagegut in der EÜR (WP-R7b): GWG voll im Anschaffungsjahr, sonst lineare AfA monatsgenau; kumuliert gerundet, damit die Summe über die
    /// Nutzungsdauer genau die Anschaffungskosten ergibt. Die Vorsteuer (Regelbesteuerung, ohne § 13b) bleibt Ausgabe im Zahljahr.
    private static func asset(_ e: InvoiceReportExpense, years: Int, period: InvoiceReportPeriod, into r: inout InvoiceEuerReport) {
        let net = e.reverseCharge ? e.gross : e.gross - e.tax
        let cost = e.regime == .standard || e.reverseCharge ? net : e.gross
        if net <= gwgLimit {
            if period.contains(e.expenseDate) {
                r.expenseNet += cost
                r.sources.append(expenseSource(e, date: e.expenseDate, bucket: "expense", net: cost, tax: 0,
                                               method: "GWG (§ 6 Abs. 2 EStG): \(fmt(net)) netto bis \(fmt(gwgLimit)), Anschaffungskosten \(fmt(cost)) voll im Anschaffungsjahr \(e.expenseDate.prefix(4))"))
            }
        } else {
            let months = years * 12, start = monthIndex(e.expenseDate)
            func elapsed(_ index: Int) -> Int { min(max(index - start + 1, 0), months) }
            let nUp = elapsed(monthIndex(period.to)), nBefore = elapsed(monthIndex(period.from) - 1)
            let upTo = cents(cost * Decimal(nUp) / Decimal(months)), before = cents(cost * Decimal(nBefore) / Decimal(months))
            if upTo != before {
                r.expenseDepreciation += upTo - before
                r.sources.append(expenseSource(e, date: max(e.expenseDate, period.from), bucket: "depreciation", net: upTo - before, tax: 0,
                                               method: "AfA linear: Anschaffungskosten \(fmt(cost)) über \(years) Jahre (\(months) Monate ab \(e.expenseDate.prefix(7))); "
                                                       + "\(fmt(cost)) × \(nUp) / \(months) = \(fmt(upTo)) minus \(fmt(cost)) × \(nBefore) / \(months) = \(fmt(before))"))
            }
        }
        if e.regime == .standard, !e.reverseCharge, e.tax != 0, let paid = e.paidOn, period.contains(paid) {
            r.expenseInputVat += e.tax
            r.sources.append(expenseSource(e, date: paid, bucket: "expense", net: 0, tax: e.tax,
                                           method: "Anlagegut: Vorsteuer \(fmt(e.tax)) im Zahljahr; Anschaffungskosten über AfA/GWG"))
        }
    }

    static func euer(_ input: InvoiceReportInput, period: InvoiceReportPeriod) -> InvoiceEuerReport {
        var r = InvoiceEuerReport(period: period)
        let docs = Dictionary(input.documents.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for a in input.allocations where period.contains(a.paidOn) {
            guard let d = docs[a.documentID] else { continue }
            // Rückzahlung an den Kunden (WP-R7b): dieselbe Aufteilung nach der Gutschrift, mit umgekehrtem Vorzeichen im Abflussjahr.
            let out = a.direction == .out, sign: Decimal = out ? -1 : 1
            for share in split(a.amount, of: d) {
                let tax = sign * (d.regime == .smallBusiness ? 0 : share.tax), gross = sign * share.gross, net = gross - tax
                r.incomeNet += net; r.incomeVat += tax
                r.sources.append(InvoiceReportSource(kind: .allocation, id: a.id, documentID: d.id, number: d.number, date: a.paidOn, bucket: out ? "refund" : "income", rate: share.rate,
                                                     net: net, tax: tax, amount: gross,
                                                     method: (out ? "Rückzahlung an den Kunden \(a.paidOn) mindert die Einnahmen: " : "Zahlung \(a.paidOn): ") + share.method))
            }
        }
        for t in input.taxRefunds where period.contains(t.paidOn) {
            r.incomeTaxRefunds += t.amount
            r.sources.append(InvoiceReportSource(kind: .payment, id: t.id, documentID: nil, number: nil, date: t.paidOn, bucket: "tax_refund", rate: nil, net: t.amount, tax: 0,
                                                 amount: t.amount, method: "Erstattung des Finanzamts \(t.paidOn): \(fmt(t.amount)) Betriebseinnahme, keine Umsatzsteuer"))
        }
        for e in input.expenses {
            if let years = e.usefulLifeYears, e.category != .vatPayment { asset(e, years: years, period: period, into: &r); continue }
            guard let paid = e.paidOn, period.contains(paid) else { continue }
            if e.category == .vatPayment {
                r.expenseVatPayments += e.gross
                r.sources.append(expenseSource(e, date: paid, bucket: "vat_payment", net: e.gross, tax: 0, method: "an das Finanzamt gezahlte Umsatzsteuer \(fmt(e.gross))"))
            } else if e.reverseCharge {
                r.expenseNet += e.gross
                r.sources.append(expenseSource(e, date: paid, bucket: "expense", net: e.gross, tax: 0,
                                               method: "§ 13b UStG: \(fmt(e.gross)) netto an den Lieferanten gezahlt; die Steuer \(fmt(e.tax)) steht im USt-Bericht, keine Vorsteuer in der EÜR"))
            } else if e.regime == .smallBusiness {
                r.expenseNet += e.gross
                r.sources.append(expenseSource(e, date: paid, bucket: "expense", net: e.gross, tax: 0, method: "§ 19 UStG: kein Vorsteuerabzug, Ausgabe brutto \(fmt(e.gross))"))
            } else {
                r.expenseNet += e.net; r.expenseInputVat += e.tax
                r.sources.append(expenseSource(e, date: paid, bucket: "expense", net: e.net, tax: e.tax, method: "netto \(fmt(e.net)) und Vorsteuer \(fmt(e.tax))"))
            }
        }
        return r
    }

    static func vat(_ input: InvoiceReportInput, period: InvoiceReportPeriod, basis: InvoiceVatReport.Basis) -> InvoiceVatReport {
        var r = InvoiceVatReport(period: period, basis: basis)
        var outputs: [Decimal: InvoiceVatReport.Output] = [:]
        func add(_ kind: InvoiceReportSource.Kind, id: String, doc: InvoiceReportDocument, date: String, rate: Decimal, net: Decimal, tax: Decimal, gross: Decimal, method: String) {
            let bucket: String
            if doc.regime == .smallBusiness { bucket = "small_business"; r.smallBusinessRevenue += gross }
            else if rate == 0 { bucket = "zero_rate_undecided"; r.zeroRateUndecided += net }
            else { bucket = "output"; outputs[rate, default: .init(rate: rate, net: 0, tax: 0)].net += net; outputs[rate]!.tax += tax }
            r.sources.append(InvoiceReportSource(kind: kind, id: id, documentID: doc.id, number: doc.number, date: date, bucket: bucket, rate: rate,
                                                 net: bucket == "small_business" ? gross : net, tax: bucket == "output" ? tax : 0, amount: gross, method: method))
        }
        switch basis {
        case .accrual:
            for d in input.documents {
                let date = d.deliveryDate ?? d.issueDate
                guard period.contains(date) else { continue }
                for t in d.taxTotals {
                    add(.document, id: d.id, doc: d, date: date, rate: t.rate, net: t.net, tax: t.tax, gross: t.gross,
                        method: "Soll: \(d.deliveryDate == nil ? "Belegdatum" : "Leistungsdatum") \(date), Steuersumme \(rateText(t.rate)) % des Belegs")
                }
            }
            // Skonto mindert das Entgelt im Zeitraum der Zahlung (§ 17 UStG), anteilig je Satz wie eine Teilzahlung.
            let docs = Dictionary(input.documents.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            for a in input.allocations where a.skonto != 0 && period.contains(a.paidOn) {
                guard let d = docs[a.documentID] else { continue }
                for s in split(a.skonto, of: d) {
                    add(.allocation, id: a.id, doc: d, date: a.paidOn, rate: s.rate, net: -s.net, tax: -s.tax, gross: -s.gross,
                        method: "Soll: Skonto \(fmt(a.skonto)) bei Zahlung \(a.paidOn) mindert Entgelt und Steuer (§ 17 UStG): " + s.method)
                }
            }
        case .cash:
            let docs = Dictionary(input.documents.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            for a in input.allocations where period.contains(a.paidOn) {
                guard let d = docs[a.documentID] else { continue }
                for s in split(a.amount, of: d) {
                    if a.direction == .out {
                        add(.allocation, id: a.id, doc: d, date: a.paidOn, rate: s.rate, net: -s.net, tax: -s.tax, gross: -s.gross,
                            method: "Ist: Rückzahlung an den Kunden \(a.paidOn) mindert Entgelt und Steuer: " + s.method)
                    } else {
                        add(.allocation, id: a.id, doc: d, date: a.paidOn, rate: s.rate, net: s.net, tax: s.tax, gross: s.gross, method: "Ist: Zahlung \(a.paidOn): " + s.method)
                    }
                }
            }
        }
        // § 13b UStG: Steuer des Leistungsempfängers und (außer unter § 19) Vorsteuer in gleicher Höhe, beide nach Rechnungsdatum.
        for e in input.expenses where period.contains(e.expenseDate) && e.category != .vatPayment && e.reverseCharge {
            r.reverseChargeNet += e.net; r.reverseChargeTax += e.tax
            let deductible = e.regime == .standard
            r.sources.append(expenseSource(e, date: e.expenseDate, bucket: "reverse_charge", net: e.net, tax: e.tax,
                                           method: "§ 13b UStG: Steuer des Leistungsempfängers \(fmt(e.tax)) auf \(fmt(e.net)) netto nach Rechnungsdatum \(e.expenseDate)"
                                                   + (deductible ? "" : "; § 19 UStG: kein Vorsteuerabzug")))
            if deductible {
                r.inputTax += e.tax
                r.sources.append(expenseSource(e, date: e.expenseDate, bucket: "input", net: e.net, tax: e.tax,
                                               method: "§ 13b UStG: Vorsteuer in gleicher Höhe \(fmt(e.tax)) (§ 15 Abs. 1 Nr. 4 UStG), Rechnungsdatum \(e.expenseDate)"))
            }
        }
        for e in input.expenses where period.contains(e.expenseDate) && e.category != .vatPayment && !e.reverseCharge && e.regime == .standard && e.tax != 0 {
            r.inputTax += e.tax
            r.sources.append(expenseSource(e, date: e.expenseDate, bucket: "input", net: e.net, tax: e.tax, method: "Vorsteuer nach Rechnungsdatum \(e.expenseDate)"))
        }
        r.outputs = outputs.values.sorted { $0.rate > $1.rate }
        return r
    }
}
