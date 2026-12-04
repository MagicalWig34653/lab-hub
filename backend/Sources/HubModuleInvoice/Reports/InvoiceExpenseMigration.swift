import Fluent
import SQLKit
import HubCore

// WP-R7: Ausgaben (`invoice_expenses`). Modul-Migration, Expand-only: eine neue Tabelle, `schema_version` unverändert.
// Invarianten in der Datenbank: Brutto > 0, Steuer zwischen 0 und Brutto, ohne Steuersatz keine Steuer, Beträge `numeric`.
// Netto ist keine Spalte, sondern immer Brutto minus Steuer (eine Wahrheit).
struct CreateInvoiceExpenses: AsyncMigration {
    let name = "invoice_042_expenses"

    static let categories = InvoiceExpenseCategory.allCases.map { "'\($0.rawValue)'" }.joined(separator: ", ")

    func prepare(on db: any Database) async throws {
        try await run(db, [
            """
            CREATE TABLE invoice_expenses (id uuid PRIMARY KEY DEFAULT gen_random_uuid(), tenant_id uuid NOT NULL REFERENCES tenants (id),
              expense_date date NOT NULL, paid_on date, category text NOT NULL CHECK (category IN (\(Self.categories))),
              supplier text CHECK (supplier IS NULL OR char_length(supplier) <= 200), description text CHECK (description IS NULL OR char_length(description) <= 2000),
              reference text CHECK (reference IS NULL OR char_length(reference) <= 200), currency text NOT NULL DEFAULT 'EUR' CHECK (currency ~ '^[A-Z]{3}$'),
              gross_amount numeric(18,4) NOT NULL CHECK (gross_amount > 0), tax_rate numeric(7,4) NOT NULL CHECK (tax_rate BETWEEN 0 AND 100),
              tax_amount numeric(18,4) NOT NULL CHECK (tax_amount >= 0 AND tax_amount <= gross_amount), CHECK (tax_rate > 0 OR tax_amount = 0),
              rev integer NOT NULL DEFAULT 1, created_at timestamptz NOT NULL DEFAULT now(), updated_at timestamptz NOT NULL DEFAULT now(), UNIQUE (tenant_id, id))
            """,
            "CREATE INDEX invoice_expenses_date ON invoice_expenses (tenant_id, expense_date)",
            "CREATE INDEX invoice_expenses_paid ON invoice_expenses (tenant_id, paid_on) WHERE paid_on IS NOT NULL"])
    }

    func revert(on db: any Database) async throws {
        try await run(db, ["DROP TABLE invoice_expenses"])
    }
}

// WP-R7b (2): § 13b UStG als Merkmal an der Ausgabe. Expand-only: eine Spalte mit Standardwert, ein Check.
// Bei `reverse_charge` ist der Bruttobetrag der gezahlte Nettobetrag (der Lieferant weist keine Steuer aus) und `tax_amount` die Steuer, die der Empfänger schuldet.
struct CreateInvoiceExpenseReverseCharge: AsyncMigration {
    let name = "invoice_044_expense_reverse_charge"

    func prepare(on db: any Database) async throws {
        try await run(db, ["""
            ALTER TABLE invoice_expenses ADD COLUMN reverse_charge boolean NOT NULL DEFAULT false,
              ADD CONSTRAINT invoice_expenses_reverse_charge CHECK (NOT reverse_charge OR (tax_rate > 0 AND category <> 'vat_payment'))
            """])
    }

    func revert(on db: any Database) async throws {
        try await run(db, ["ALTER TABLE invoice_expenses DROP CONSTRAINT invoice_expenses_reverse_charge, DROP COLUMN reverse_charge"])
    }
}

// WP-R7b (3): Anlagegut mit Nutzungsdauer an der Ausgabe. Expand-only: eine Spalte ohne Standardwert (null = kein Anlagegut), ein Check.
// Die Nutzungsdauer gilt in ganzen Jahren (AfA-Tabellen); eine USt-Zahlung ist nie ein Anlagegut.
struct CreateInvoiceExpenseUsefulLife: AsyncMigration {
    let name = "invoice_045_expense_useful_life"

    func prepare(on db: any Database) async throws {
        try await run(db, ["""
            ALTER TABLE invoice_expenses ADD COLUMN useful_life_years integer,
              ADD CONSTRAINT invoice_expenses_useful_life CHECK (useful_life_years IS NULL OR (useful_life_years BETWEEN 1 AND 50 AND category <> 'vat_payment'))
            """])
    }

    func revert(on db: any Database) async throws {
        try await run(db, ["ALTER TABLE invoice_expenses DROP CONSTRAINT invoice_expenses_useful_life, DROP COLUMN useful_life_years"])
    }
}
