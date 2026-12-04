import Fluent
import SQLKit
import HubCore

// WP-R7b (1): Zahlungsrichtung und Zahlungsart. Modul-Migration, Expand-only: zwei Spalten mit Standardwert, ein Check, neue Fassung des Zuordnungs-Triggers.
//  - `direction` `in` (Zahlung des Kunden, wie bisher) oder `out` (Rückzahlung an den Kunden, nur zu finalen Gutschriften, höchstens deren Betrag, ohne Skonto).
//  - `kind` `customer` (wie bisher) oder `tax_refund` (Erstattung durch das Finanzamt: immer eingehend, nie zugeordnet; zählt in der EÜR als Einnahme).
//  An das Finanzamt gezahlte Umsatzsteuer bleibt die Ausgabekategorie `vat_payment` (R7); `out` + `tax_refund` verbietet die Datenbank, damit es dafür nur einen Weg gibt.
// Der Saldo einer Rechnung rechnet Rückzahlungen auf ihre Gutschriften wieder hinzu (`InvoicePayments.balances`).
struct CreateInvoicePaymentDirection: AsyncMigration {
    let name = "invoice_043_payment_direction"

    /// Zuordnungs-Trigger ab WP-R7b; die Fassung aus WP-R3 steht in `CreateInvoicePayments.allocationsGuard` (Revert).
    static let allocationsGuard = """
        CREATE OR REPLACE FUNCTION invoice_allocations_guard() RETURNS trigger LANGUAGE plpgsql AS $$
        DECLARE p invoice_payments%ROWTYPE; d invoice_documents%ROWTYPE; used numeric; settled numeric; credits numeric; refunded numeric;
        BEGIN
          IF TG_OP = 'DELETE' THEN RAISE EXCEPTION 'allocations are never deleted' USING ERRCODE = '23000'; END IF;
          IF TG_OP = 'UPDATE' THEN
            IF OLD.revoked_at IS NOT NULL OR NEW.revoked_at IS NULL OR (to_jsonb(NEW) - 'revoked_at' - 'revoked_by') IS DISTINCT FROM (to_jsonb(OLD) - 'revoked_at' - 'revoked_by') THEN
              RAISE EXCEPTION 'allocation is immutable' USING ERRCODE = '23000';
            END IF;
            RETURN NEW;
          END IF;
          SELECT * INTO p FROM invoice_payments WHERE id = NEW.payment_id AND tenant_id = NEW.tenant_id FOR UPDATE;
          IF NOT FOUND OR p.voided_at IS NOT NULL OR NEW.revoked_at IS NOT NULL OR p.kind <> 'customer' THEN
            RAISE EXCEPTION 'payment cannot be allocated' USING ERRCODE = '23000';
          END IF;
          SELECT * INTO d FROM invoice_documents WHERE id = NEW.document_id AND tenant_id = NEW.tenant_id FOR UPDATE;
          IF NOT FOUND OR d.status <> 'final' OR d.kind <> (CASE p.direction WHEN 'out' THEN 'credit_note' ELSE 'invoice' END) OR d.currency <> p.currency THEN
            RAISE EXCEPTION 'document cannot receive payments' USING ERRCODE = '23000';
          END IF;
          SELECT coalesce(sum(amount), 0) INTO used FROM invoice_payment_allocations WHERE payment_id = NEW.payment_id AND revoked_at IS NULL;
          IF used + NEW.amount > p.amount THEN RAISE EXCEPTION 'allocations exceed the payment' USING ERRCODE = '23000'; END IF;
          IF p.direction = 'out' THEN
            IF NEW.skonto_amount <> 0 OR NEW.overpayment THEN RAISE EXCEPTION 'refunds carry no skonto' USING ERRCODE = '23000'; END IF;
            SELECT coalesce(sum(amount), 0) INTO refunded FROM invoice_payment_allocations WHERE document_id = NEW.document_id AND revoked_at IS NULL;
            IF refunded + NEW.amount > -d.gross_total THEN RAISE EXCEPTION 'refunds exceed the credit note' USING ERRCODE = '23000'; END IF;
          ELSIF NOT NEW.overpayment THEN
            SELECT coalesce(sum(amount + skonto_amount), 0) INTO settled FROM invoice_payment_allocations WHERE document_id = NEW.document_id AND revoked_at IS NULL;
            SELECT coalesce(sum(c.gross_total), 0) INTO credits FROM invoice_document_links l JOIN invoice_documents c ON c.id = l.to_document_id
              WHERE l.from_document_id = NEW.document_id AND l.kind = 'credit_note' AND c.status = 'final';
            SELECT coalesce(sum(a.amount), 0) INTO refunded FROM invoice_document_links l JOIN invoice_payment_allocations a ON a.document_id = l.to_document_id AND a.revoked_at IS NULL
              WHERE l.from_document_id = NEW.document_id AND l.kind = 'credit_note';
            IF settled + NEW.amount + NEW.skonto_amount > d.gross_total + credits + refunded THEN RAISE EXCEPTION 'allocations exceed the invoice' USING ERRCODE = '23000'; END IF;
          END IF;
          RETURN NEW;
        END $$
        """

    func prepare(on db: any Database) async throws {
        try await run(db, [
            """
            ALTER TABLE invoice_payments
              ADD COLUMN direction text NOT NULL DEFAULT 'in' CHECK (direction IN ('in', 'out')),
              ADD COLUMN kind text NOT NULL DEFAULT 'customer' CHECK (kind IN ('customer', 'tax_refund')),
              ADD CONSTRAINT invoice_payments_tax_refund_in CHECK (kind = 'customer' OR direction = 'in')
            """,
            Self.allocationsGuard])
    }

    func revert(on db: any Database) async throws {
        try await run(db, [CreateInvoicePayments.allocationsGuard,
                           "ALTER TABLE invoice_payments DROP CONSTRAINT invoice_payments_tax_refund_in, DROP COLUMN kind, DROP COLUMN direction"])
    }
}
