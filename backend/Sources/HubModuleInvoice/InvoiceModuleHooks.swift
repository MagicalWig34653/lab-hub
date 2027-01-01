import Vapor
import Fluent
import SQLKit
import HubCore

// WP-R6c: Was der Kern früher beim Namen kannte, liefert das Rechnungsmodul über die Haken von `HubModule` (wie `DMSModuleHooks.swift`):
// Job-Handler `invoice.render` und die Vorabprüfung der Render-Werkzeuge beim Start eines Workers.
extension InvoiceModule {
    public func jobHandlers(environment: [String: String]) -> [String: JobHandler] {
        let renderer = InvoiceToolRenderer(InvoiceRenderConfig.fromEnvironment(environment))
        let store: @Sendable (any SQLDatabase) throws -> any ObjectStore = { s in try ObjectStoreConfig.fromEnvironment(environment).makeStore(db: s) }
        return [InvoiceRenderJob.kind: InvoiceRenderJob.handler(renderer: renderer, storeFactory: store),
                InvoicePreviewJob.kind: InvoicePreviewJob.handler(renderer: renderer, tracer: InvoiceLogoTools(tools: renderer.tools), storeFactory: store),
                InvoiceReportPDF.kind: InvoicePreviewJob.handler(renderer: renderer, reportTools: renderer.tools, storeFactory: store)]
    }

    public func jobSweeps(environment: [String: String]) -> [String: JobSweep] {
        let retention = InvoiceChangeFeed.retentionDays(environment)
        return [InvoiceRenderJob.kind: { db in
            try await InvoiceImportRoutes.sweepExpired(on: db)
            try await InvoiceChangeFeed.feed.purgeDeleteMarkers(retentionDays: retention, on: db)
        }]
    }

    /// Typst, qpdf, Schriften und Arbeitsverzeichnis prüfen, bevor ein Worker `invoice.render` übernimmt (sonst liefen alle Aufträge in die Quarantäne).
    public func workerPreflight(kinds: Set<String>, environment: [String: String]) async -> String? {
        guard kinds.contains(InvoiceRenderJob.kind) || kinds.contains(InvoicePreviewJob.kind) || kinds.contains(InvoiceReportPDF.kind) else { return nil }
        return await InvoiceToolRenderer.preflight(InvoiceRenderConfig.fromEnvironment(environment))
    }

    /// Card 87B0610A: the reference between an invoice and the document it is filed as shows itself only to those who may read invoices.
    public func linkVisibility(tenant: UUID, permissions: Set<String>, on db: any SQLDatabase) async throws -> LinkVisibility {
        guard try await ModuleService.isActive(key, tenant: tenant, on: db) else { return .hidden(HubError(.notFound, "module_disabled")) }
        return permissions.contains("invoice.document.read") ? .visible : .hidden(HubError(.forbidden, "forbidden"))
    }

    public func guardLinkEnds(_ ends: [LinkEnd], creating: Bool, permissions: Set<String>, tenant: UUID, on s: any SQLDatabase) async throws {
        let expenses = Set(ends.filter { $0.type == "invoice.expense" }.map(\.id))
        guard !expenses.isEmpty else { return }
        guard try await ModuleService.isActive(key, tenant: tenant, on: s) else { throw HubError(.notFound, "module_disabled") }
        guard permissions.contains("invoice.expense.write") else { throw HubError(.forbidden, "forbidden") }
        let rows = try await s.raw("""
            SELECT id FROM invoice_expenses WHERE tenant_id = \(bind: tenant) AND id = ANY(\(bind: Array(expenses))::uuid[])
            ORDER BY id FOR UPDATE
            """).all()
        guard rows.count == expenses.count else { throw InvoiceError.notFound }
    }

}
