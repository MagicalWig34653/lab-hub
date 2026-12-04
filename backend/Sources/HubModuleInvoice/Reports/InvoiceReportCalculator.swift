import Foundation

// WP-R7: Rechenkern für EÜR und USt (MODUL-RECHNUNG.md Abschnitt 7 und 19). Rein und deterministisch: keine Datenbank, keine Uhr, kein Gleitkomma.
// Eingaben sind finale Belege mit ihren gespeicherten Steuersummen, aktive Zahlungszuordnungen und Ausgaben. Jede Summe nennt ihre Herkunftsposten.
// Steuerfachliche Annahmen (keine Steuerberatung, offen auf Karte WP-R7): EÜR nach Zahlung (§ 11 EStG, ohne 10-Tage-Regel), USt Soll nach Leistungs-
// sonst Belegdatum, Ist nach Zahlung, Vorsteuer nach Rechnungsdatum, unter § 19 UStG kein Vorsteuerabzug, 0 % in der Regelbesteuerung ohne Fallzuordnung.

/// Zeitraum mit Grenzen einschließlich (`JJJJ-MM-TT`). Eingabe `JJJJ`, `JJJJ-Qn` oder `JJJJ-MM`.
struct InvoiceReportPeriod: Sendable, Equatable {
    let from: String
    let to: String

    static func parse(_ s: String) -> InvoiceReportPeriod? { nil }

    func contains(_ date: String) -> Bool { false }
}

enum InvoiceTaxRegime: String, Sendable { case standard, smallBusiness = "small_business" }

/// Ausgabekategorien. `vat_payment` ist die an das Finanzamt gezahlte Umsatzsteuer (EÜR-Ausgabe, keine Vorsteuer).
enum InvoiceExpenseCategory: String, Sendable, CaseIterable {
    case goods, services, rent, travel, vehicle, office, telecom, insurance, fees, vatPayment = "vat_payment", other
}

/// Netto und Vorsteuer einer Ausgabe aus Brutto und Satz; eine abweichende Steuer vom Beleg darf angegeben werden.
enum InvoiceExpenseAmounts {
    struct Result: Equatable { let net: Decimal; let tax: Decimal; let gross: Decimal }
    enum Failure: Error, Equatable { case grossAmount, taxAmount }

    static func derive(gross: Decimal, rate: Decimal, tax given: Decimal?) -> Swift.Result<Result, Failure> { .failure(.grossAmount) }
}

struct InvoiceReportTaxTotal: Sendable { let rate: Decimal; let net: Decimal; let tax: Decimal; let gross: Decimal }

struct InvoiceReportDocument: Sendable {
    let id: String, number: String, kind: String, issueDate: String, deliveryDate: String?
    let regime: InvoiceTaxRegime
    let grossTotal: Decimal
    let taxTotals: [InvoiceReportTaxTotal]
}

struct InvoiceReportAllocation: Sendable { let id: String, paymentID: String, documentID: String, paidOn: String; let amount: Decimal }

struct InvoiceReportExpense: Sendable {
    let id: String, expenseDate: String, paidOn: String?
    let category: InvoiceExpenseCategory
    let regime: InvoiceTaxRegime
    let net: Decimal, tax: Decimal, gross: Decimal
}

struct InvoiceReportInput: Sendable {
    var documents: [InvoiceReportDocument] = []
    var allocations: [InvoiceReportAllocation] = []
    var expenses: [InvoiceReportExpense] = []
}

/// Ein Herkunftsposten: woher ein Betrag stammt und wie er in die Summe einging.
struct InvoiceReportSource: Sendable, Equatable {
    enum Kind: String, Sendable { case allocation, document, expense }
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
}

struct InvoiceEuerReport: Sendable {
    let period: InvoiceReportPeriod
    var incomeNet: Decimal = 0, incomeVat: Decimal = 0
    var expenseNet: Decimal = 0, expenseInputVat: Decimal = 0, expenseVatPayments: Decimal = 0
    var sources: [InvoiceReportSource] = []
    var incomeTotal: Decimal { incomeNet + incomeVat }
    var expenseTotal: Decimal { expenseNet + expenseInputVat + expenseVatPayments }
    var profit: Decimal { incomeTotal - expenseTotal }
}

struct InvoiceVatReport: Sendable {
    enum Basis: String, Sendable { case accrual, cash }
    struct Output: Sendable, Equatable { let rate: Decimal; var net: Decimal; var tax: Decimal }
    let period: InvoiceReportPeriod
    let basis: Basis
    var outputs: [Output] = []
    var inputTax: Decimal = 0
    var smallBusinessRevenue: Decimal = 0
    var zeroRateUndecided: Decimal = 0
    var sources: [InvoiceReportSource] = []
    var outputTax: Decimal { outputs.reduce(0) { $0 + $1.tax } }
    var payable: Decimal { outputTax - inputTax }
}

enum InvoiceReportCalculator {
    static func euer(_ input: InvoiceReportInput, period: InvoiceReportPeriod) -> InvoiceEuerReport { InvoiceEuerReport(period: period) }

    static func vat(_ input: InvoiceReportInput, period: InvoiceReportPeriod, basis: InvoiceVatReport.Basis) -> InvoiceVatReport {
        InvoiceVatReport(period: period, basis: basis)
    }
}
