import Fluent
import SQLKit
import HubCore

// WP-R7b (1): Zahlungsrichtung und Zahlungsart. Stub für den Rot-Lauf.
struct CreateInvoicePaymentDirection: AsyncMigration {
    let name = "invoice_043_payment_direction"
    func prepare(on db: any Database) async throws {}
    func revert(on db: any Database) async throws {}
}
