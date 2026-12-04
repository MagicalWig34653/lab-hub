import Fluent
import SQLKit
import HubCore

// WP-R7: Ausgaben (`invoice_expenses`). Gerüst für die roten Tests; die Tabelle folgt mit der Umsetzung.
struct CreateInvoiceExpenses: AsyncMigration {
    let name = "invoice_042_expenses"
    func prepare(on db: any Database) async throws {}
    func revert(on db: any Database) async throws {}
}
