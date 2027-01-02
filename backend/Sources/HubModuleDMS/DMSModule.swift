import Vapor
import Fluent
import SQLKit
import HubCore

// WP-D2 DMS-Kern als HubModule `dms` (ADR 0004, MODUL-DMS.md). Routen unter /api/v1/tenants/{tenant}/dms/…, Berechtigungen `dms.*`.
// F-14 (Entscheidung, siehe docs/handoff/WP-D2.md): vorerst kein eigenes SwiftPM-Target; das Modul liegt im Verzeichnis Modules/DMS/ von HubKit
// und nutzt den Kern nur über dessen Dienste (CounterService, AuditLog, FileRecordService, IdempotencyService, ObjectStore, ContactService/LinkService).

public struct DMSModule: HubModule {
    public let key = "dms"
    public var eventTypes: [String] { [DMSExtraction.eventType] }
    let objectStore: Result<ObjectStoreConfig, ConfigError>
    /// Standardwerte für Dateigröße, Speichergrenze, Texterkennung und Aufbewahrung (Code, in Tests vom Aufrufer) samt Umgebungsauszug für die einmalige Übernahme.
    /// Wirksam sind die Werte aus der Datenbank (Karte 22D52A15, `DMSSettings.swift`); `DMS_MAX_UPLOAD_BYTES`, `DMS_TENANT_QUOTA_BYTES`, `DMS_OCR_ENABLED` und
    /// `DMS_DEFAULT_RETENTION_YEARS` werden nur beim ersten Gebrauch einmal übernommen. `enqueueOCR`: der Initialisierer ohne Angabe lässt Texterkennung aus,
    /// damit Tests und Entwicklung ohne Worker das bisherige Verhalten (Zustand `hashed` nach dem Upload) behalten; produktiv an.
    let baseLimits: DMSSourceLimits
    /// WP-D4: Schlüssel für die Zugangsdaten der Quellen (`SECRET_KEY(_FILE)`); ohne ihn lassen sich Mail-Quellen weder anlegen noch abfragen (422, Feld `password`, Code `secret_key_missing`; 5xx-Details würden nicht ausgegeben).
    let secretBox: SecretBox?
    /// WP-D6: Richtlinie für die REST-Quelle des Paperless-Imports (https, Host-Allowlist `DMS_IMPORT_HOST_ALLOWLIST`, Entwicklungsschalter `DMS_IMPORT_INSECURE_DEV`).
    let importPolicy: PaperlessEndpoint.Policy

    /// Standard: Objektspeicher aus der Umgebung (`OBJECT_STORE*`).
    public init(objectStore: ObjectStoreConfig? = nil, maxUploadBytes: Int64? = nil, tenantQuotaBytes: Int64? = nil, enqueueOCR: Bool = false, defaultRetentionYears: Int? = nil, secretKey: String? = nil, environment: [String: String] = ProcessInfo.processInfo.environment) {
        if let objectStore { self.objectStore = .success(objectStore) } else {
            do { self.objectStore = .success(try ObjectStoreConfig.fromEnvironment(environment)) }
            catch let e as ConfigError { self.objectStore = .failure(e) }
            catch { self.objectStore = .failure(ConfigError(description: "OBJECT_STORE ungültig")) }
        }
        self.importPolicy = PaperlessEndpoint.Policy.fromEnvironment(environment)
        self.secretBox = secretKey.flatMap { SecretBox(secretKey: $0) } ?? SecretBox.fromEnvironment(environment)
        var base = DMSSourceLimits.base(environment: environment)
        base.ocrEnabled = enqueueOCR
        if let maxUploadBytes { base.maxUploadBytes = maxUploadBytes }
        if let tenantQuotaBytes { base.quotaBytes = tenantQuotaBytes }
        if let defaultRetentionYears { base.retentionYears = defaultRetentionYears }
        self.baseLimits = base
    }

    /// Rollen laut MODUL-DMS.md Abschnitt 3 (Owner hat immer alle). `purge`, `rule.manage`, `source.manage` usw. kommen mit den jeweiligen WPs.
    public var permissions: [PermissionDefinition] {
        [PermissionDefinition("dms.document.read", roles: [.accountant, .member, .taxAdvisor]),
         PermissionDefinition("dms.document.create", roles: [.accountant, .member]),
         PermissionDefinition("dms.document.update", roles: [.accountant, .member]),
         PermissionDefinition("dms.document.trash", roles: [.accountant]),
         PermissionDefinition("dms.document.download_original", roles: [.accountant, .member, .taxAdvisor]),
         PermissionDefinition("dms.tag.manage", roles: [.accountant]),
         PermissionDefinition("dms.master.manage", roles: [.accountant]),
         // Card 02AB965A: changing the tree and filing the existing documents; filing single documents is `dms.document.update`
         PermissionDefinition("dms.folder.manage", roles: [.accountant]),
         // WP-D5: endgültiges Löschen nur Owner (Standardrollen MODUL-DMS 3); Frist/Sperre und Prüfung: Buchhaltung; Export auch Steuerberater (Prüfzugriff)
         PermissionDefinition("dms.document.purge"),
         PermissionDefinition("dms.document.retention", roles: [.accountant]),
         PermissionDefinition("dms.integrity.run", roles: [.accountant]),
         PermissionDefinition("dms.export.run", roles: [.accountant, .taxAdvisor]),
         // WP-D4: Quellen (Mail, Konsumordner) enthalten Zugangsdaten und lösen Fremdzugriffe aus: Buchhaltung
         PermissionDefinition("dms.source.read", roles: [.accountant]),
         PermissionDefinition("dms.source.manage", roles: [.accountant]),
         // WP-D6: Paperless-Import (legt Kontakte, Stammdaten und Dokumente an): Buchhaltung und Owner
         PermissionDefinition("dms.import.read", roles: [.accountant]),
         PermissionDefinition("dms.import.manage", roles: [.accountant]),
         // WP-BR1: Scannen über eine Scan-Bridge (Gerät wählen, Auftrag starten, nächste Seite, fertig, abbrechen); die Bridge selbst braucht `dms.source.manage`
         PermissionDefinition("dms.scan.use", roles: [.accountant, .member]),
         // Karte 22D52A15: Dokument-Einstellungen des Mandanten; ändern nur Eigentümer (ohne Rollenliste), lesen auch Buchhaltung
         PermissionDefinition("dms.settings.read", roles: [.accountant]), PermissionDefinition("dms.settings.manage")] + Self.rulePermissions   // WP-D3: dms.rule.*, dms.suggestion.*
    }

    public var migrations: [any Migration] { [CreateDMSCore(), CreateDMSIngest(), CreateDMSSearch(), CreateDMSOCR(), CreateDMSRules(), CreateDMSRevision(), CreateDMSSources(), CreateDMSImport(), CreateDMSExtraction(), CreateDMSDocumentSource(), CreateDMSOCRQuarantineSync(), CreateDMSScanBridge(), CreateDMSExportExpiry(), CreateDMSChangeFeed(), CreateDMSThumbnails(), CreateDMSSavedViews(), CreateDMSAISuggestions(), CreateDMSAISuggestionKinds(), CreateDMSSettings(), CreateDMSDocumentOrigin(), CreateDMSContactErasure(), CreateDMSRecordFiling(), CreateDMSFolders(), CreateDMSContactSuggestionErasure(), CreateDMSMailBodyRules(), CorrectDMSFilingKind(), CreateDMSCorrections(), CreateDMSKinds(), CreateDMSRuleSuggestionErasure()] }
    /// WP-H12 (Codex-Befund 10): Ein abgeschaltetes DMS beendet die Job-Kette jeder Quelle (die Läufe enden ohne Folgejob). Beim Wiedereinschalten wird die
    /// Kette für jede aktive Quelle neu angestoßen; `DMSSources.schedule` legt nur dann einen Job an, wenn kein queued/running Job existiert (idempotent).
    public func onActivate(tenant: UUID, on db: any SQLDatabase) async throws {
        let ids = try await db.raw("SELECT id FROM dms_sources WHERE tenant_id = \(bind: tenant) AND enabled ORDER BY created_at, id").all()
            .map { try $0.decode(column: "id", as: UUID.self) }
        for id in ids { try await DMSSources.schedule(source: id, tenant: tenant, delaySeconds: 0, expedite: false, on: db) }
    }

    public var navigation: [NavigationItem] { [NavigationItem(key: "dms", labelKey: "nav.dms", path: "/dms", permission: "dms.document.read")] }

    func makeStore(_ req: Request) throws -> any ObjectStore {
        try objectStore.get().makeStore(db: try sql(req.db))
    }

    public func registerRoutes(_ routes: ModuleRoutes) throws {
        let module = self
        // Upload (Streaming, Idempotency-Key Pflicht)
        routes.on(.POST, "uploads", permission: "dms.document.create", body: .stream) { req in try await DMSUpload.handle(req, module: module) }

        // Karte 22D52A15: Dokument-Einstellungen des Mandanten (Betreiberwerte unter /api/v1/operator/dms/settings)
        registerSettingsRoutes(routes)

        // Dokumente
        // WP-AB3: abgeleitete Fassung (Anmerkungen) zum Dokument; das Original bleibt unverändert
        routes.on(.POST, "documents", ":document", "derivatives", permission: "dms.document.update", body: .stream) { req in
            try await DMSUpload.handleDerivative(req, module: module)
        }
        routes.on(.GET, "documents", permission: "dms.document.read") { req in
            var filter = DMSDocuments.Filter()
            filter.trashed = (req.query["trashed"] as String?) == "true"
            if let status: String = req.query["status"] {
                guard ["processing", "needs_review", "archived"].contains(status) else { throw DMSError.invalid("status") }
                filter.status = status
            }
            for (name, keyPath) in [("tag_id", \DMSDocuments.Filter.tagID), ("correspondent_id", \.correspondentID)] {
                if let raw: String = req.query[name] {
                    guard let id = UUID(uuidString: raw) else { throw DMSError.invalid(name) }
                    filter[keyPath: keyPath] = id
                }
            }
            filter.typeID = try DMSKinds.queryID(req)
            if let raw: String = req.query["kind_conflict"] {
                guard raw == "true" || raw == "false" else { throw DMSError.invalid("kind_conflict") }
                filter.kindConflict = raw == "true"
            }
            if let raw: String = req.query["asn"] {
                guard let asn = Int64(raw), asn > 0 else { throw DMSError.invalid("asn") }
                filter.asn = asn
            }
            filter.q = req.query["q"]
            try DMSExtractionQuery.apply(req, to: &filter)
            var withTotals = false
            if let raw: String = req.query["totals"] {
                guard raw == "true" || raw == "false" else { throw DMSError.invalid("totals") }
                withTotals = raw == "true"
            }
            return try dmsJSON(try await DMSDocuments.list(tenant: try req.requireTenant().tenantID, page: try HubPageRequest(req), filter: filter, withTotals: withTotals, on: req.db))
        }
        // WP-D9: Zähler für das Dashboard
        routes.on(.GET, "stats", permission: "dms.document.read") { req in
            var today: String?
            if let raw: String = req.query["today"] { today = try DMSError.date(raw, "today") }
            return try dmsJSON(try await DMSStats.load(tenant: try req.requireTenant().tenantID, today: today, on: try sql(req.db)))
        }
        routes.on(.GET, "documents", ":document", permission: "dms.document.read") { req in
            guard let doc = try await DMSDocuments.load(try dmsDocumentID(req), tenant: try req.requireTenant().tenantID, on: try sql(req.db)) else { throw DMSError.notFound }
            return try dmsJSON(doc)
        }
        routes.on(.PATCH, "documents", ":document", permission: "dms.document.update") { req in
            let ifMatch = try req.ifMatchRevision()
            let body = try req.content.decode(DMSDocumentPatch.self)
            return try dmsJSON(try await DMSDocuments.patch(try dmsDocumentID(req), tenant: try req.requireTenant().tenantID, actor: try req.requireAuth().user.id,
                                                         requestID: req.requestId, body: body, ifMatch: ifMatch, on: req.db))
        }
        // WP-PA5: Massenbearbeitung (je Dokument mit rev) und gespeicherte Ansichten (nur eigene)
        routes.on(.POST, "documents", "bulk", permission: "dms.document.update") { req in
            try dmsJSON(try await DMSBulk.edit(try req.content.decode(DMSBulkEdit.self), tenant: try req.requireTenant().tenantID, actor: try req.requireAuth().user.id,
                                               requestID: req.requestId, on: req.db))
        }
        routes.on(.POST, "documents", "bulk-trash", permission: "dms.document.trash") { req in
            try dmsJSON(try await DMSBulk.trash(try req.content.decode(DMSBulkTrash.self), tenant: try req.requireTenant().tenantID, actor: try req.requireAuth().user.id,
                                                requestID: req.requestId, on: req.db))
        }
        // Card 62A39513: the list of "all documents", every hit of it, taking a bulk change back and the selected originals as one ZIP.
        routes.on(.GET, "table", permission: "dms.document.read") { req in
            let body = try await DMSTable.list(try req.dmsTableRequest(), page: try TableQuery.Page(req), groups: req.query[String.self, at: "groups"] == "true",
                                               tenant: try req.requireTenant().tenantID, user: try req.requireAuth().user.id, on: req.db)
            return Response(status: .ok, headers: ["Content-Type": "application/json; charset=utf-8"], body: .init(string: body))
        }
        routes.on(.GET, "table", "selection", permission: "dms.document.read") { req in
            try dmsJSON(["items": try await DMSTable.selection(try req.dmsTableRequest(), tenant: try req.requireTenant().tenantID, user: try req.requireAuth().user.id, on: req.db)])
        }
        routes.on(.POST, "documents", "bulk-revert", permission: "dms.document.update", body: .collect(maxSize: "1mb")) { req in
            try dmsJSON(try await DMSBulk.revert(try req.content.decode(DMSBulkRevert.self), tenant: try req.requireTenant().tenantID, actor: try req.requireAuth().user.id,
                                                 requestID: req.requestId, on: req.db))
        }
        routes.on(.POST, "documents", "bulk-restore", permission: "dms.document.trash") { req in
            try dmsJSON(try await DMSBulk.restore(try req.content.decode(DMSBulkTrash.self), tenant: try req.requireTenant().tenantID, actor: try req.requireAuth().user.id,
                                                  requestID: req.requestId, on: req.db))
        }
        routes.on(.POST, "documents", "zip", permission: "dms.document.download_original", body: .collect(maxSize: "2mb")) { req in
            try await DMSSelectionZip.response(req, module: module)
        }
        routes.on(.GET, "views", permission: "dms.document.read") { req in
            try dmsJSON(["items": try await DMSSavedViews.list(tenant: try req.requireTenant().tenantID, user: try req.requireAuth().user.id, on: try sql(req.db))])
        }
        routes.on(.POST, "views", permission: "dms.document.read") { req in try dmsJSON(try await DMSSavedViews.create(req), status: .created) }
        routes.on(.DELETE, "views", ":view", permission: "dms.document.read") { req in
            guard let id = req.parameters.get("view", as: UUID.self) else { throw DMSError.notFound }
            try await DMSSavedViews.delete(id, tenant: try req.requireTenant().tenantID, user: try req.requireAuth().user.id, requestID: req.requestId, on: req.db)
            return Response(status: .noContent)
        }
        routes.on(.POST, "documents", ":document", "processing", "retry", permission: "dms.document.update") { req in
            let tenant = try req.requireTenant().tenantID
            let id = try dmsDocumentID(req)
            return try dmsJSON(try await DMSOCR.retryPermanent(document: id, tenant: tenant, actor: try req.requireAuth().user.id, requestID: req.requestId,
                                                               priority: DMSOCR.priorityManual, on: req.db))
        }
        routes.on(.POST, "documents", ":document", "archive", permission: "dms.document.update") { req in
            try dmsJSON(try await DMSDocuments.archive(try dmsDocumentID(req), tenant: try req.requireTenant().tenantID, actor: try req.requireAuth().user.id,
                                                    requestID: req.requestId, on: req.db))
        }
        routes.on(.POST, "documents", ":document", "trash", permission: "dms.document.trash") { req in
            let body = try? req.content.decode(DMSTrashBody.self)
            return try dmsJSON(try await DMSDocuments.trash(try dmsDocumentID(req), reason: body?.reason, tenant: try req.requireTenant().tenantID,
                                                         actor: try req.requireAuth().user.id, requestID: req.requestId, on: req.db))
        }
        routes.on(.POST, "documents", ":document", "restore", permission: "dms.document.trash") { req in
            try dmsJSON(try await DMSDocuments.restore(try dmsDocumentID(req), tenant: try req.requireTenant().tenantID, actor: try req.requireAuth().user.id,
                                                    requestID: req.requestId, on: req.db))
        }
        routes.on(.GET, "documents", ":document", "file", permission: "dms.document.read") { req in
            let context = try req.requireTenant()
            let role: String = req.query["role"] ?? "original"
            guard DMSDownload.roles.contains(role) else { throw DMSError.invalid("role") }
            // Das Original braucht das eigene Recht `download_original` (Steuerberater/Mitglieder ja, später per Freigabe auch andere)
            if role == "original" { try req.require("dms.document.download_original") }
            let disposition: String = req.query["disposition"] ?? "attachment"
            guard ["attachment", "inline"].contains(disposition) else { throw DMSError.invalid("disposition") }
            let id = try dmsDocumentID(req)
            let s = try sql(req.db)
            let wanted: String? = req.query["file_id"]
            let fileID = try wanted.map { v -> UUID in
                guard let u = UUID(uuidString: v) else { throw DMSError.invalid("file_id") }
                return u
            }
            guard let file = try await DMSDocuments.file(of: id, role: role, fileID: fileID, tenant: context.tenantID, on: s) else { throw DMSError.notFound }
            if role == "original" {
                try await AuditLog.record(AuditEvent(action: "dms.document.downloaded", actor: try req.requireAuth().user.id, tenant: context.tenantID,
                                                     subjectType: "dms.document", subjectID: id.uuidString, meta: ["role": .token(role)], requestID: req.requestId), on: s)
            }
            return try await DMSDownload.response(file: file, tenant: context.tenantID, store: try module.makeStore(req), inline: disposition == "inline")
        }

        // Extraktion (WP-D7): Dokumentart und Fakten lesen, Neu-Lauf
        routes.on(.GET, "documents", ":document", "extraction", permission: "dms.document.read") { req in
            let tenant = try req.requireTenant().tenantID
            guard let f = try await DMSExtraction.loadFacts(document: try dmsDocumentID(req), tenant: tenant, on: try sql(req.db)) else { throw DMSError.notFound }
            return try dmsJSON(try await DMSCorrections.detail(f, tenant: tenant, on: try sql(req.db)))
        }
        routes.on(.POST, "documents", ":document", "extraction", "run", permission: "dms.document.update") { req in
            try dmsJSON(try await DMSExtraction.rerun(document: try dmsDocumentID(req), tenant: try req.requireTenant().tenantID, actor: try req.requireAuth().user.id, requestID: req.requestId, on: req.db))
        }

        // Verarbeitungsstatus (WP-O2): Fortschritt der Ingest-Kette für die PWA
        routes.on(.GET, "documents", ":document", "processing", permission: "dms.document.read") { req in
            guard let out = try await DMSOCR.status(document: try dmsDocumentID(req), tenant: try req.requireTenant().tenantID, on: try sql(req.db)) else { throw DMSError.notFound }
            return try dmsJSON(out)
        }

        // Änderungs-Feed für den Zwischenstand der App (WP-AB2)
        routes.on(.GET, "sync", "changes", permission: "dms.document.read") { req in try await DMSChangeFeed.list(req) }

        // Suche (WP-S1, ADR 0005)
        routes.on(.GET, "search", permission: "dms.document.read") { req in
            try dmsJSON(try await DMSSearch.run(try DMSSearch.parse(req, tenant: try req.requireTenant().tenantID), on: req.db))
        }

        routes.on(.GET, "search", "selection", permission: "dms.document.read") { req in
            try dmsJSON(["items": try await DMSSearch.selection(try DMSSearch.parse(req, tenant: try req.requireTenant().tenantID), on: req.db)])
        }

        // Folders, automatic folders, filing existing documents (card 02AB965A)
        registerFolderRoutes(routes)

        // Regeln, Vorschläge, Duplikate (WP-D3)
        registerRuleRoutes(routes)

        // Quellen (WP-D4) und Share-/Scan-API
        registerSourceRoutes(routes, module: module)

        // Paperless-Import (WP-D6) und Notizen
        registerImportRoutes(routes, module: module)

        // Scan-Bridge (WP-BR1): Geräte, Aufträge, Bridge-Routen
        registerScanRoutes(routes)

        // Revisionssicherheit (WP-D5): Aufbewahrung, Löschsperre, endgültiges Löschen, Prüfläufe, Export
        routes.on(.GET, "documents", ":document", "retention", permission: "dms.document.read") { req in
            let years = try await module.limits(req).retentionYears
            return try dmsJSON(try await DMSRetention.get(try dmsDocumentID(req), tenant: try req.requireTenant().tenantID, defaultYears: years, on: try sql(req.db)))
        }
        routes.on(.PATCH, "documents", ":document", "retention", permission: "dms.document.retention") { req in
            let body = try req.content.decode(DMSRetentionBody.self)
            let years = try await module.limits(req).retentionYears
            return try dmsJSON(try await DMSRetention.update(try dmsDocumentID(req), body: body, tenant: try req.requireTenant().tenantID, actor: try req.requireAuth().user.id,
                                                          requestID: req.requestId, defaultYears: years, on: req.db))
        }
        routes.on(.POST, "documents", ":document", "purge", permission: "dms.document.purge") { req in
            let years = try await module.limits(req).retentionYears
            return try dmsJSON(try await DMSPurge.purge(try dmsDocumentID(req), tenant: try req.requireTenant().tenantID, actor: try req.requireAuth().user.id, requestID: req.requestId,
                                              defaultYears: years, config: try module.objectStore.get(), db: req.db, logger: req.logger))
        }
        routes.on(.GET, "deletion-log", permission: "dms.document.trash") { req in
            try dmsJSON(try await DMSRetention.log(tenant: try req.requireTenant().tenantID, page: try HubPageRequest(req), on: try sql(req.db)))
        }
        routes.on(.POST, "integrity-runs", permission: "dms.integrity.run") { req in
            try dmsJSON(try await DMSIntegrity.enqueue(tenant: try req.requireTenant().tenantID, actor: try req.requireAuth().user.id, requestID: req.requestId, on: req.db), status: .accepted)
        }
        routes.on(.GET, "integrity-runs", permission: "dms.integrity.run") { req in
            try dmsJSON(["items": try await DMSIntegrity.list(tenant: try req.requireTenant().tenantID, on: try sql(req.db))])
        }
        routes.on(.GET, "integrity-runs", ":run", permission: "dms.integrity.run") { req in
            guard let id = req.parameters.get("run", as: UUID.self), let out = try await DMSIntegrity.load(id, tenant: try req.requireTenant().tenantID, on: try sql(req.db)) else { throw DMSError.notFound }
            return try dmsJSON(out)
        }
        routes.on(.POST, "exports", permission: "dms.export.run") { req in
            let body = (try? req.content.decode(DMSExportParams.self)) ?? DMSExportParams()
            return try dmsJSON(try await DMSExport.enqueue(body, tenant: try req.requireTenant().tenantID, actor: try req.requireAuth().user.id, requestID: req.requestId, on: req.db), status: .accepted)
        }
        routes.on(.GET, "exports", permission: "dms.export.run") { req in
            try dmsJSON(["items": try await DMSExport.list(tenant: try req.requireTenant().tenantID, on: try sql(req.db))])
        }
        routes.on(.GET, "exports", ":export", permission: "dms.export.run") { req in
            guard let id = req.parameters.get("export", as: UUID.self), let out = try await DMSExport.load(id, tenant: try req.requireTenant().tenantID, on: try sql(req.db)) else { throw DMSError.notFound }
            return try dmsJSON(out)
        }
        routes.on(.GET, "exports", ":export", "file", permission: "dms.export.run") { req in
            let context = try req.requireTenant()
            let s = try sql(req.db)
            guard let id = req.parameters.get("export", as: UUID.self),
                  let result = try await DMSExport.result(id, tenant: context.tenantID, on: s) else { throw DMSError.notFound }
            if result.isAdvisor {
                guard try await ModuleService.isActive("invoice", tenant: context.tenantID, on: s) else { throw HubError(.notFound, "module_disabled") }
                guard req.application.hubModules.permissions(of: context.role, module: "invoice").contains("invoice.report.read")
                else { throw HubError(.forbidden, "forbidden") }
            }
            try await AuditLog.record(AuditEvent(action: "dms.export.downloaded", actor: try req.requireAuth().user.id, tenant: context.tenantID, subjectType: "dms.export",
                                                 subjectID: id.uuidString, requestID: req.requestId), on: s)
            let file = DMSDocuments.StoredFile(sha256: result.sha256, size: result.size, mime: "application/zip", originalName: nil, title: "dms-export-\(id.uuidString.lowercased().prefix(8))")
            return try await DMSDownload.response(file: file, tenant: context.tenantID, store: try module.makeStore(req), inline: false)
        }

        // Stammdaten: Lesen mit dms.document.read, Ändern mit dms.tag.manage bzw. dms.master.manage
        routes.on(.POST, "kinds", "builtin", ":kind", permission: "dms.document.update") { req in
            guard let kind = req.parameters.get("kind").flatMap(DocumentKind.init(rawValue:)) else { throw DMSError.invalid("kind") }
            let tenant = try req.requireTenant().tenantID, actor = try req.requireAuth().user.id, requestID = req.requestId
            let row = try await dmsTransaction(req.db) { _, s in
                let id = try await DMSKinds.ensure(kind, tenant: tenant, actor: actor, requestID: requestID, on: s)
                return try await DMSMasterSpec.all.first { $0.segment == "types" }!.row(id, tenant: tenant, on: s)
            }
            guard let row else { throw DMSError.notFound }
            return DMSMasterSpec.jsonResponse(row, status: .ok)
        }
        routes.on(.GET, "kind-conflicts", permission: "dms.document.read") { req in
            try dmsJSON(try await DMSKinds.conflicts(tenant: try req.requireTenant().tenantID, on: try sql(req.db)))
        }
        routes.on(.DELETE, "kind-conflicts", permission: "dms.document.update") { req in
            try await DMSKinds.acknowledge(tenant: try req.requireTenant().tenantID, actor: try req.requireAuth().user.id, requestID: req.requestId, on: req.db)
            return Response(status: .noContent)
        }

        // Card C7552498: `kinds` is the new name of `types`, both work during the transition.
        for spec in DMSMasterSpec.all + DMSMasterSpec.all.filter({ $0.segment == "types" }).map({ $0.renamed("kinds") }) {
            routes.on(.GET, PathComponent(stringLiteral: spec.segment), permission: "dms.document.read") { req in
                try await spec.list(tenant: try req.requireTenant().tenantID, on: try sql(req.db))
            }
            routes.on(.POST, PathComponent(stringLiteral: spec.segment), permission: spec.permission) { req in try await spec.create(req) }
            routes.on(.PATCH, PathComponent(stringLiteral: spec.segment), ":id", permission: spec.permission) { req in
                guard let id = req.parameters.get("id", as: UUID.self) else { throw DMSError.notFound }
                return try await spec.update(req, id: id)
            }
            routes.on(.DELETE, PathComponent(stringLiteral: spec.segment), ":id", permission: spec.permission) { req in
                guard let id = req.parameters.get("id", as: UUID.self) else { throw DMSError.notFound }
                return try await spec.delete(req, id: id)
            }
        }
    }
}

func dmsDocumentID(_ req: Request) throws -> UUID {
    guard let id = req.parameters.get("document", as: UUID.self) else { throw DMSError.notFound }
    return id
}

func dmsJSON(_ body: some Encodable, status: HTTPStatus = .ok) throws -> Response {
    var headers = HTTPHeaders()
    headers.contentType = .json
    return Response(status: status, headers: headers, body: .init(data: try JSONEncoder().encode(body)))
}


extension DMSModule: DocumentArchiveExporting {
    package func enqueueArchive(documentIDs: [UUID], reportYear: Int, files: [String: Data], request: Request) async throws -> Response {
        let context = try request.requireTenant()
        guard try await DMSSources.dmsActive(tenant: context.tenantID, on: sql(request.db)) else { throw HubError(.notFound, "module_disabled") }
        guard request.application.hubModules.permissions(of: context.role, module: key).contains("dms.export.run")
        else { throw HubError(.forbidden, "forbidden") }
        let export = try await DMSExport.enqueue(DMSExportParams(document_ids: documentIDs), tenant: context.tenantID,
                                                 actor: request.requireAuth().user.id, requestID: request.requestId, on: request.db,
                                                 reportYear: reportYear, reportFiles: files)
        return try dmsJSON(export, status: .accepted)
    }
}
