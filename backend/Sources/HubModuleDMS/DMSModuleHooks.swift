import Vapor
import SQLKit
import HubCore

// WP-ST2: Was der Kern früher beim Namen kannte, liefert das DMS-Modul über die Haken von `HubModule`: Job-Handler (vorher `WorkerHandlers`),
// OCR-Vorabprüfung (vorher `WorkerCommand`), den Token-Scope `dms.upload` (vorher `ApiTokens.scopes`) und den Link-Schutz (vorher `LinkService`, WP-H14).
extension DMSModule {
    public var tokenScopes: [String] { ["dms.upload", "dms.scan.bridge", "dms.read", "dms.suggest", "dms.write", "dms.folders.write"] }

    public func jobHandlers(environment: [String: String]) -> [String: JobHandler] {
        var map: [String: JobHandler] = [:]
        // WP-O2: OCR; Objektspeicher aus der Umgebung (wie das Backend), Arbeitsverzeichnis auf tmpfs (OCR_TMPDIR, Standard TMPDIR)
        let ocr = OCRConfig.fromEnvironment(environment)
        let base = DMSSourceLimits.base(environment: environment)
        map[DMSOCR.kind] = DMSOCR.handler(engine: OCRToolEngine(config: ocr), tempRoot: ocr.tempRoot, environment: base.environment) { s in
            try ObjectStoreConfig.fromEnvironment(environment).makeStore(db: s)
        }
        // WP-PA4: Miniaturen (pdftoppm, gleiches Arbeitsverzeichnis wie OCR)
        map[DMSThumbnail.kind] = DMSThumbnail.handler(engine: ThumbnailToolEngine(config: ThumbnailConfig()), tempRoot: ocr.tempRoot,
                                                      environment: base.environment) { s in
            try ObjectStoreConfig.fromEnvironment(environment).makeStore(db: s)
        }
        // WP-D5: Prüf-Job und Export-Job
        map[DMSIntegrity.kind] = DMSIntegrity.handler { s in try ObjectStoreConfig.fromEnvironment(environment).makeStore(db: s) }
        let export = DMSExport.handler(tempRoot: ocr.tempRoot, environment: base.environment) { s in try ObjectStoreConfig.fromEnvironment(environment).makeStore(db: s) }
        map[DMSExport.kind] = export
        map[DMSExport.advisorKind] = export
        // WP-D4: Quellen. Mail-Passwort nur über SECRET_KEY(_FILE) entschlüsselbar; Konsumordner nur als eingebundenes Volume `DMS_FOLDER_ROOT` im Worker.
        let limits = base
        let storeConfig: @Sendable () throws -> ObjectStoreConfig = { try ObjectStoreConfig.fromEnvironment(environment) }
        map[DMSMailPoll.kind] = DMSMailPoll.handler(storeConfig: storeConfig, box: SecretBox.fromEnvironment(environment), imap: IMAPOptions.fromEnvironment(environment), limits: limits)
        map[DMSFolderScan.kind] = DMSFolderScan.handler(storeConfig: storeConfig, root: environment["DMS_FOLDER_ROOT"], limits: limits)
        // WP-D6: Paperless-Import. Export-Verzeichnisse nur als Volume `DMS_IMPORT_ROOT` im Worker; das Token der REST-Quelle nur über SECRET_KEY(_FILE) lesbar.
        map[DMSImport.kind] = DMSImport.handler(storeConfig: storeConfig, box: SecretBox.fromEnvironment(environment), root: environment["DMS_IMPORT_ROOT"], tempRoot: ocr.tempRoot,
                                                policy: PaperlessEndpoint.Policy.fromEnvironment(environment), limits: limits)
        return map
    }

    /// WP-PA1R: verwaiste Importläufe (Job endgültig gescheitert, Handler nie zu Ende gelaufen) schließen und das Token löschen.
    /// Card DA824314: Quellen ohne offenen Auftrag wieder einplanen.
    /// WP-PA7: Prüflauf periodisch einplanen und abgelaufene Export-ZIPs entfernen (`DMSMaintenance.swift`).
    public func jobSweeps(environment: [String: String]) -> [String: JobSweep] {
        let verifyHours = DMSVerifySchedule.intervalHours(environment), exportDays = DMSExportExpiry.retentionDays(environment)
        let changeDays = DMSChangeFeed.retentionDays(environment)
        let limits = DMSSourceLimits.base(environment: environment)
        return [// Card 87B0610A: with the kind that reads the documents afterwards, so every worker that can finish them also files them.
                DMSOCR.kind: { s in try await DMSRecordFiling.run(limits: limits, on: s) },
                DMSMailPoll.kind: { s in try await DMSSources.requeueStalled(kind: .mail, on: s) },
                DMSFolderScan.kind: { s in try await DMSSources.requeueStalled(kind: .folder, on: s) },
                DMSImport.kind: { s in
                    try await DMSImport.sweepOrphans(s)
                    try await DMSImportFollowUp.run(on: s)
                },
                DMSIntegrity.kind: { s in
                    try await DMSIntegrity.closeAbandoned(on: s)
                    try await DMSVerifySchedule.run(intervalHours: verifyHours, on: s)
                },
                DMSExport.advisorKind: { s in try await DMSExport.closeAbandoned(on: s) },
                DMSExport.kind: { s in
                    try await DMSExport.closeAbandoned(on: s)
                    try await DMSExportExpiry.run(retentionDays: exportDays, config: { try ObjectStoreConfig.fromEnvironment(environment) }, on: s)
                    try await DMSChangeFeed.feed.purgeDeleteMarkers(retentionDays: changeDays, on: s)
                }]
    }

    /// OCR-Werkzeuge (bzw. `pdftoppm` für Miniaturen) und Arbeitsverzeichnis prüfen, bevor ein Worker `dms.ocr` oder `dms.thumbnail` übernimmt.
    public func workerPreflight(kinds: Set<String>, environment: [String: String]) async -> String? {
        let config = OCRConfig.fromEnvironment(environment)
        let workDir = URL(fileURLWithPath: config.tempRoot, isDirectory: true)
        if kinds.contains(DMSOCR.kind), let problem = await OCRToolEngine.preflight(config: config, workDir: workDir) { return problem }
        if kinds.contains(DMSThumbnail.kind) { return await ThumbnailToolEngine.preflight(config: ThumbnailConfig(), workDir: workDir) }
        return nil
    }

    /// WP-PA4: Nachlauf der Miniaturen für den Bestand.
    public var commands: [String: any AnyAsyncCommand] { ["dms-thumbnails": DMSThumbnailBackfillCommand()] }

    /// WP-H14: `dms.*`-Seiten sieht man über die generische Route nur bei aktivem Modul und Recht `dms.document.read`; sonst fehlen sie in Listen,
    /// eine direkte `dms.*`-Abfrage gibt 404 `module_disabled` bzw. 403 (Existenz und Korrespondent eines Dokuments bleiben so verborgen).
    public func linkVisibility(tenant: UUID, permissions: Set<String>, on db: any SQLDatabase) async throws -> LinkVisibility {
        let active = try await DMSSources.dmsActive(tenant: tenant, on: db)
        if active && permissions.contains("dms.document.read") { return .visible }
        return .hidden(active ? HubError(.forbidden, "forbidden") : HubError(.notFound, "module_disabled"))
    }

    /// WP-H14: Schutz für `dms.document`-Seiten: Modul aktiv (sonst 404 `module_disabled`), Berechtigung `dms.document.update` (403), Dokument im Mandanten (404),
    /// nicht im Papierkorb (409 `document_trashed`), Zeilensperre wie beim Ändern und `rev + 1`. Andere `dms.*`-Typen sind über die generische Route nicht verknüpfbar.
    public func guardLinkEnds(_ ends: [LinkEnd], creating: Bool, permissions: Set<String>, tenant: UUID, on s: any SQLDatabase) async throws {
        for end in ends where end.type != "dms.document" && creating { throw ContactValidation.fail(end.field) }
        let documents = Array(Set(ends.filter { $0.type == "dms.document" }.map(\.id))).sorted { $0.uuidString < $1.uuidString }
        if documents.isEmpty { return }
        guard try await DMSSources.dmsActive(tenant: tenant, on: s) else { throw HubError(.notFound, "module_disabled") }
        guard permissions.contains("dms.document.update") else { throw HubError(.forbidden, "forbidden") }
        for id in documents {
            guard let row = try await s.raw("SELECT trashed_at FROM dms_documents WHERE tenant_id = \(bind: tenant) AND id = \(bind: id) FOR UPDATE").first()
            else { throw HubError(.notFound, "not_found") }
            if try row.decode(column: "trashed_at", as: Date?.self) != nil { throw DMSError.trashed }
            try await s.raw("UPDATE dms_documents SET rev = rev + 1, updated_at = now() WHERE tenant_id = \(bind: tenant) AND id = \(bind: id)").run()
        }
    }
}
