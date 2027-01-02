import Vapor
import Fluent
import SQLKit
import HubCore

// WP-R1 Rechnungsmodul, Stammdaten (ADR 0004, MODUL-RECHNUNG.md). HubModule `invoice`, Routen unter /api/v1/tenants/{tenant}/invoice/…,
// Berechtigungen `invoice.master.read|manage`. Das Modul nutzt den Kern nur über dessen Dienste (CounterService, AuditLog, IdempotencyService).
// WP-R2: Belege, Berechnung und Finalisieren; die Berechtigungen `invoice.document.*` deklariert das Modul selbst (nicht mehr der Kernkatalog).
// WP-R6c: Render-Job und PDF-Download (`Render/`), Haken für Worker (`InvoiceModuleHooks.swift`).
// WP-R6d: Layoutmodell V1, Logos, Zuordnung, Vorschau (`Render/InvoiceLayout*.swift`, `Render/InvoicePreviewJob.swift`).

public struct InvoiceModule: HubModule {
    public let key = "invoice"
    public var eventTypes: [String] { ["invoice.document.finalized"] }
    /// WP-R6c: Objektspeicher für die Auslieferung der Beleg-PDF (wie das DMS aus `OBJECT_STORE*`); ein ungültiger Wert wirkt erst beim Abruf (500), nicht beim Start.
    let objectStore: Result<ObjectStoreConfig, ConfigError>

    /// WP-R4 (U-2): Betreibereinstellung `INVOICE_SYNC_REQUIRE_DEVICE_CONFIRMATION`. Aus (Standard): fehlende Gerätebestätigung ist eine Warnung, an: blockierend.
    var requireDeviceConfirmation: Bool

    public init(objectStore: ObjectStoreConfig? = nil, environment: [String: String] = ProcessInfo.processInfo.environment) {
        requireDeviceConfirmation = ["1", "true"].contains(environment["INVOICE_SYNC_REQUIRE_DEVICE_CONFIRMATION"]?.lowercased() ?? "")
        if let objectStore { self.objectStore = .success(objectStore) } else {
            do { self.objectStore = .success(try ObjectStoreConfig.fromEnvironment(environment)) }
            catch let e as ConfigError { self.objectStore = .failure(e) }
            catch { self.objectStore = .failure(ConfigError(description: "OBJECT_STORE ungültig")) }
        }
    }

    /// Lesen: Buchhaltung, Mitglied, Steuerberater (MODUL-RECHNUNG nennt keine feinere Rollenmatrix; Annahme, siehe docs/handoff/WP-R1.md).
    /// Schreiben: Buchhaltung und Owner. `customer_viewer` hat keinen Zugriff auf Stammdaten (Bankdaten, Preise).
    public var permissions: [PermissionDefinition] {
        declaredPermissions.map { d in roleOverrides[d.name].map { PermissionDefinition(d.name, roles: $0) } ?? d }
    }

    var layoutService: InvoiceLayoutService {
        let store = objectStore
        return InvoiceLayoutService { s in try store.get().makeStore(db: s) }
    }

    /// Nur für Tests (WP-R4c-Rest): ersetzt die Rollen einzelner Berechtigungen, damit sich Rechte je Art des Änderungs-Feeds trennen lassen. Produktiv leer.
    var roleOverrides: [String: Set<Role>] = [:]

    private var declaredPermissions: [PermissionDefinition] {
        [PermissionDefinition("invoice.master.read", roles: [.accountant, .member, .taxAdvisor]),
         PermissionDefinition("invoice.master.manage", roles: [.accountant]),
         // WP-R2: Belege. Lesen wie Stammdaten; Anlegen/Ändern auch für Mitglieder; Finalisieren (vergibt die Nummer) nur Buchhaltung und Owner.
         PermissionDefinition("invoice.document.read", roles: [.accountant, .member, .taxAdvisor]),
         PermissionDefinition("invoice.document.create", roles: [.accountant, .member]),
         PermissionDefinition("invoice.document.update", roles: [.accountant, .member]),
         PermissionDefinition("invoice.document.finalize", roles: [.accountant]),
         // WP-R3: Zahlungen lesen wie Belege; erfassen, zuordnen und stornieren nur Buchhaltung und Owner.
         PermissionDefinition("invoice.payment.read", roles: [.accountant, .member, .taxAdvisor]),
         PermissionDefinition("invoice.payment.write", roles: [.accountant]),
         PermissionDefinition("invoice.sync.import", roles: [.accountant]),
         // WP-R7: Ausgaben lesen und Berichte wie Zahlungen; Ausgaben erfassen, ändern, löschen nur Buchhaltung und Owner.
         PermissionDefinition("invoice.expense.read", roles: [.accountant, .member, .taxAdvisor]),
         PermissionDefinition("invoice.expense.write", roles: [.accountant]),
         PermissionDefinition("invoice.report.read", roles: [.accountant, .member, .taxAdvisor])]
    }

    public var migrations: [any Migration] { [CreateInvoiceMaster(), CreateInvoiceDocuments(), CreateInvoicePayments(), CreateInvoiceRender(), CreateInvoiceLayouts(), CreateInvoiceEInvoice(), CreateInvoiceEInvoicePolicy(), CreateInvoiceImport(), CreateInvoiceChangeFeed(), CreateInvoiceChangeFeedKinds(), CreateInvoiceClientRef(), CreateInvoiceChangeFeedCoreLinks(), CreateInvoiceSyncDevices(), CreateInvoiceForeignOrders(), CreateInvoiceExpenses(), CreateInvoicePaymentDirection(), CreateInvoiceExpenseReverseCharge(), CreateInvoiceExpenseUsefulLife(), CreateInvoiceChangeFeedLock(), CreateInvoiceReportingSettings(), CreateInvoiceReportPDF(), CreateInvoicePositionalLayouts(), CreateInvoiceTakeover(), CreateInvoiceSeriesStart(), CreateInvoiceDocumentTexts(), CreateInvoiceContactErasure(), CreateInvoiceDocumentFiling(), CreateInvoiceStandardLogo(), CreateInvoiceFilingKind()] }

    public var navigation: [NavigationItem] { [NavigationItem(key: "invoice", labelKey: "nav.invoice", path: "/invoice", permission: "invoice.master.read")] }
    public var pageNames: [String: String] {
        ["/invoice": "Belege", "/invoice/new": "Neuer Beleg", "/invoice/*": "Beleg", "/invoice/*/edit": "Beleg bearbeiten", "/invoice/customers": "Kunden",
         "/invoice/customers/new": "Neuer Kunde", "/invoice/customers/import": "Kunden importieren", "/invoice/customers/*": "Kunde", "/invoice/items": "Artikel",
         "/invoice/items/new": "Neuer Artikel", "/invoice/items/*": "Artikel bearbeiten", "/invoice/foreign-orders": "Fremdaufträge",
         "/invoice/foreign-orders/new": "Neuer Fremdauftrag", "/invoice/foreign-orders/*": "Fremdauftrag", "/invoice/layouts": "Rechnungslayout",
         "/invoice/layouts/standard": "Standardlayout", "/invoice/layouts/*": "Eigenes Layout", "/invoice/sender": "Absenderdaten",
         "/invoice/masters": "Belegtypen und Serien"]
    }

    public func registerRoutes(_ routes: ModuleRoutes) throws {
        let module = self
        routes.on(.GET, "settings", permission: "invoice.master.read") { req in try await InvoiceSettings.read(req) }
        routes.on(.PUT, "settings", permission: "invoice.master.manage") { req in try await InvoiceSettings.replace(req) }
        routes.on(.PATCH, "settings", permission: "invoice.master.manage") { req in try await InvoiceSettings.update(req) }
        routes.on(.GET, "settings", "reporting", permission: "invoice.master.read") { req in try await InvoiceReportingSettings.read(req) }
        routes.on(.PUT, "settings", "reporting", permission: "invoice.master.manage", body: .collect(maxSize: "16kb")) { req in try await InvoiceReportingSettings.replace(req) }
        routes.on(.POST, "takeover", permission: "invoice.master.manage", body: .collect(maxSize: "8mb")) { req in try await InvoiceTakeover.route(req) }
        for spec in InvoiceMasterSpec.all {
            let segment = PathComponent.constant(spec.segment)
            routes.on(.GET, segment, permission: "invoice.master.read") { req in try await spec.list(req) }
            routes.on(.POST, segment, permission: "invoice.master.manage") { req in try await spec.create(req) }
            routes.on(.GET, segment, ":id", permission: "invoice.master.read") { req in try await spec.get(req) }
            routes.on(.PATCH, segment, ":id", permission: "invoice.master.manage") { req in try await spec.update(req) }
            routes.on(.DELETE, segment, ":id", permission: "invoice.master.manage") { req in try await spec.delete(req) }
        }
        routes.on(.GET, "documents", permission: "invoice.document.read") { req in try await InvoiceDocuments.list(req) }
        routes.on(.POST, "documents", permission: "invoice.document.create") { req in try await InvoiceDocuments.create(req) }
        routes.on(.GET, "documents", ":id", permission: "invoice.document.read") { req in try await InvoiceDocuments.get(req) }
        routes.on(.PATCH, "documents", ":id", permission: "invoice.document.update") { req in try await InvoiceDocuments.update(req) }
        routes.on(.DELETE, "documents", ":id", permission: "invoice.document.update") { req in try await InvoiceDocuments.delete(req) }
        routes.on(.POST, "documents", "calculate", permission: "invoice.document.create") { req in try await InvoiceDocuments.calculateNew(req) }
        routes.on(.POST, "documents", ":id", "calculate", permission: "invoice.document.update") { req in try await InvoiceDocuments.calculate(req) }
        routes.on(.POST, "documents", ":id", "finalize", permission: "invoice.document.finalize") { req in try await InvoiceDocuments.finalize(req) }
        // WP-R6c: PDF des finalen Belegs (Render-Job `invoice.render`)
        routes.on(.GET, "documents", ":id", "pdf", permission: "invoice.document.read") { req in
            try await InvoiceRenderRoutes.pdf(req) { s in try module.objectStore.get().makeStore(db: s) }
        }
        routes.on(.POST, "documents", ":id", "render", permission: "invoice.document.finalize") { req in try await InvoiceRenderRoutes.render(req) }
        // WP-R4c: Änderungs-Feed (Lesen wie Belege; Gerätetoken und Sitzung sind gleichwertig)
        routes.on(.GET, "sync", "changes", permission: "invoice.document.read") { req in try await InvoiceChangeFeed.list(req) }
        let sync = "invoice.sync.import"
        routes.on(.GET, "sync", "versions", permission: sync) { req in try InvoiceImportRoutes.versions(req) }
        routes.on(.POST, "sync", "runs", permission: sync, body: .collect(maxSize: "4mb")) { req in try await InvoiceImportRoutes.preview(req, devicesRequired: module.requireDeviceConfirmation) }
        routes.on(.GET, "sync", "runs", ":id", permission: sync) { req in try await InvoiceImportRoutes.status(req) }
        routes.on(.GET, "sync", "snapshots", ":id", permission: sync) { req in try await InvoiceImportRoutes.status(req, bySnapshot: true) }
        routes.on(.POST, "sync", "runs", ":id", "check", permission: sync) { req in try await InvoiceImportRoutes.inspect(req, devicesRequired: module.requireDeviceConfirmation) }
        // WP-R4: Gerätebestätigung der Umschaltprobe (Schreibstopp und Bestandsprüfsumme je Gerät, verfällt mit dem Lauf)
        routes.on(.PUT, "sync", "runs", ":id", "devices", ":device_ref", permission: sync, body: .collect(maxSize: "16kb")) { req in try await InvoiceSyncDevices.confirm(req) }
        routes.on(.PUT, "sync", "runs", ":id", "blobs", ":sha256", permission: sync, body: .collect(maxSize: "16mb")) { req in
            try await InvoiceImportRoutes.upload(req)
        }
        routes.on(.POST, "sync", "runs", ":id", "commit", permission: sync) { req in
            try await InvoiceImportRoutes.commit(req, devicesRequired: module.requireDeviceConfirmation) { db in try module.objectStore.get().makeStore(db: db) }
        }
        // WP-FA1: Fremdaufträge (Kanban, Verlauf, Ampel); Lesen wie Belege, Schreiben wie Belege ändern
        routes.on(.GET, "foreign-orders", permission: "invoice.document.read") { req in try await InvoiceForeignOrders.list(req) }
        routes.on(.GET, "foreign-orders", "summary", permission: "invoice.document.read") { req in try await InvoiceForeignOrders.summary(req) }
        routes.on(.POST, "foreign-orders", permission: "invoice.document.update", body: .collect(maxSize: "64kb")) { req in try await InvoiceForeignOrders.create(req) }
        routes.on(.GET, "foreign-orders", ":id", permission: "invoice.document.read") { req in try await InvoiceForeignOrders.get(req) }
        routes.on(.PATCH, "foreign-orders", ":id", permission: "invoice.document.update", body: .collect(maxSize: "64kb")) { req in try await InvoiceForeignOrders.update(req) }
        routes.on(.POST, "foreign-orders", ":id", "move", permission: "invoice.document.update", body: .collect(maxSize: "16kb")) { req in try await InvoiceForeignOrders.move(req) }
        // WP-R5: E-Rechnung des finalen Belegs (im Render-Job zusammen mit dem PDF erzeugt)
        routes.on(.GET, "documents", ":id", "e-invoice", permission: "invoice.document.read") { req in
            try await InvoiceEInvoiceRoutes.download(req) { s in try module.objectStore.get().makeStore(db: s) }
        }
        // WP-R6d: Layouts (Stammdaten), Logos, Zuordnung, Vorschau eines Entwurfs über den Worker (`invoice.preview`)
        routes.on(.GET, "layouts", permission: "invoice.master.read") { req in try await InvoiceLayouts.list(req) }
        routes.on(.POST, "layouts", permission: "invoice.master.manage", body: .collect(maxSize: "64kb")) { req in try await InvoiceLayouts.create(req) }
        routes.on(.POST, "layouts", "logos", permission: "invoice.master.manage", body: .collect(maxSize: "5mb")) { req in
            try await InvoiceLayouts.uploadLogo(req) { s in try module.objectStore.get().makeStore(db: s) }
        }
        routes.on(.GET, "layouts", ":id", permission: "invoice.master.read") { req in try await InvoiceLayouts.get(req) }
        routes.on(.POST, "layouts", ":id", "versions", permission: "invoice.master.manage", body: .collect(maxSize: "64kb")) { req in try await InvoiceLayouts.createVersion(req) }
        routes.on(.GET, "layouts", ":id", "versions", ":version", permission: "invoice.master.read") { req in try await InvoiceLayouts.getVersion(req) }
        // Layouts imported from a `.taxlayout` file, fonts of the tenant, default for invoices, preview with invented data
        let layouts = layoutService
        routes.on(.POST, "layouts", "import", permission: "invoice.master.manage", body: .collect(maxSize: "21mb")) { req in try await InvoiceLayouts.importFile(req, layouts) }
        // Logo on the standard layout (card 1EC875E5)
        routes.on(.GET, "layouts", "standard", permission: "invoice.master.read") { req in try await InvoiceLayouts.getStandard(req) }
        routes.on(.PATCH, "layouts", "standard", permission: "invoice.master.manage", body: .collect(maxSize: "16kb")) { req in try await InvoiceLayouts.updateStandard(req, layouts) }
        routes.on(.POST, "layouts", "standard", "preview", permission: "invoice.master.read") { req in try await InvoiceLayouts.previewStandard(req, layouts) }
        routes.on(.GET, "layouts", "fonts", permission: "invoice.master.read") { req in try await InvoiceLayouts.listFonts(req, layouts) }
        routes.on(.POST, "layouts", "fonts", permission: "invoice.master.manage", body: .collect(maxSize: "6mb")) { req in try await InvoiceLayouts.uploadFont(req, layouts) }
        routes.on(.DELETE, "layouts", "fonts", ":sha256", permission: "invoice.master.manage") { req in try await InvoiceLayouts.deleteFont(req, layouts) }
        routes.on(.PATCH, "layouts", ":id", permission: "invoice.master.manage", body: .collect(maxSize: "64kb")) { req in try await InvoiceLayouts.update(req, layouts) }
        routes.on(.DELETE, "layouts", ":id", permission: "invoice.master.manage") { req in try await InvoiceLayouts.delete(req, layouts) }
        routes.on(.GET, "layouts", ":id", "export", permission: "invoice.master.read") { req in try await InvoiceLayouts.export(req, layouts) }
        routes.on(.POST, "layouts", ":id", "duplicate", permission: "invoice.master.manage", body: .collect(maxSize: "16kb")) { req in try await InvoiceLayouts.duplicate(req, layouts) }
        routes.on(.POST, "layouts", ":id", "preview", permission: "invoice.master.read") { req in try await InvoiceLayouts.preview(req, layouts) }
        routes.on(.PUT, "layout-assignments", ":kind", permission: "invoice.master.manage", body: .collect(maxSize: "16kb")) { req in try await InvoiceLayouts.putDefault(req, layouts) }
        routes.on(.GET, "layout-assignments", permission: "invoice.master.read") { req in try await InvoiceLayouts.getAssignments(req) }
        routes.on(.PUT, "layout-assignments", permission: "invoice.master.manage", body: .collect(maxSize: "64kb")) { req in try await InvoiceLayouts.putAssignments(req) }
        routes.on(.POST, "documents", ":id", "preview", permission: "invoice.document.update") { req in try await InvoicePreviewJob.create(req) }
        routes.on(.GET, "previews", ":id", permission: "invoice.document.read") { req in try await InvoicePreviewJob.get(req) }
        // WP-R3: Umwandlung, Gutschrift, Verknüpfungen, Zahlungen
        routes.on(.POST, "documents", ":id", "convert", permission: "invoice.document.create") { req in try await InvoiceLinks.convert(req) }
        routes.on(.POST, "documents", ":id", "credit-note", permission: "invoice.document.create") { req in try await InvoiceLinks.creditNote(req) }
        routes.on(.GET, "documents", ":id", "links", permission: "invoice.document.read") { req in try await InvoiceLinks.list(req) }
        routes.on(.POST, "documents", ":id", "links", permission: "invoice.document.update") { req in try await InvoiceLinks.create(req) }
        routes.on(.DELETE, "documents", ":id", "links", ":link", permission: "invoice.document.update") { req in try await InvoiceLinks.delete(req) }
        routes.on(.GET, "documents", ":id", "balance", permission: "invoice.payment.read") { req in try await InvoicePayments.balance(req) }
        // Card 87A186A3: payment on an invoice in one step, and back again
        routes.on(.POST, "documents", ":id", "payments", permission: "invoice.payment.write", body: .collect(maxSize: "16kb")) { req in try await InvoicePayments.record(req) }
        routes.on(.DELETE, "documents", ":id", "payments", ":payment", permission: "invoice.payment.write") { req in try await InvoicePayments.takeBack(req) }
        routes.on(.GET, "open-items", permission: "invoice.payment.read") { req in try await InvoicePayments.openItems(req) }
        routes.on(.GET, "open-items", "summary", permission: "invoice.payment.read") { req in try await InvoicePayments.openItemsSummary(req) }
        routes.on(.GET, "payments", permission: "invoice.payment.read") { req in try await InvoicePayments.list(req) }
        routes.on(.POST, "payments", permission: "invoice.payment.write") { req in try await InvoicePayments.create(req) }
        routes.on(.GET, "payments", ":id", permission: "invoice.payment.read") { req in try await InvoicePayments.get(req) }
        routes.on(.PUT, "payments", ":id", "assigned-year", permission: "invoice.payment.write", body: .collect(maxSize: "16kb")) { req in try await InvoicePayments.assignReportYear(req) }
        routes.on(.GET, "payments", ":id", "suggestions", permission: "invoice.payment.read") { req in try await InvoicePayments.suggestions(req) }
        routes.on(.POST, "payments", ":id", "allocations", permission: "invoice.payment.write") { req in try await InvoicePayments.allocate(req) }
        routes.on(.DELETE, "payments", ":id", "allocations", ":allocation", permission: "invoice.payment.write") { req in try await InvoicePayments.revoke(req) }
        routes.on(.POST, "payments", ":id", "void", permission: "invoice.payment.write") { req in try await InvoicePayments.void(req) }
        // WP-R7: Ausgaben und Berichte EÜR/USt (reine Berechnung, MODUL-RECHNUNG.md Abschnitt 20)
        routes.on(.GET, "expenses", permission: "invoice.expense.read") { req in try await InvoiceExpenses.list(req) }
        routes.on(.POST, "expenses", permission: "invoice.expense.write", body: .collect(maxSize: "16kb")) { req in try await InvoiceExpenses.create(req) }
        routes.on(.GET, "expenses", ":id", permission: "invoice.expense.read") { req in try await InvoiceExpenses.get(req) }
        routes.on(.PATCH, "expenses", ":id", permission: "invoice.expense.write", body: .collect(maxSize: "16kb")) { req in try await InvoiceExpenses.update(req) }
        routes.on(.DELETE, "expenses", ":id", permission: "invoice.expense.write") { req in try await InvoiceExpenses.delete(req) }
        routes.on(.GET, "reports", "euer", permission: "invoice.report.read") { req in try await InvoiceReportRoutes.euer(req) }
        routes.on(.GET, "reports", "vat", permission: "invoice.report.read") { req in try await InvoiceReportRoutes.vat(req) }
        routes.on(.POST, "reports", "euer", "pdf", permission: "invoice.report.read") { req in try await InvoiceReportPDF.createEuer(req) }
        routes.on(.POST, "reports", "vat", "pdf", permission: "invoice.report.read") { req in try await InvoiceReportPDF.createVat(req) }
        routes.on(.GET, "reports", "pdf", ":id", permission: "invoice.report.read") { req in try await InvoiceReportPDF.get(req) }
        routes.on(.POST, "reports", "euer", "advisor-export", permission: "invoice.report.read") { req in try await InvoiceAdvisorExport.create(req) }
    }
}
