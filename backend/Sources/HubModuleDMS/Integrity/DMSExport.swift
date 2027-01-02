import Vapor
import Fluent
import SQLKit
import Crypto
import NIOCore
import HubCore

// WP-D5 Export-Job `dms.export` (MODUL-DMS 8/11, AK-D-REV-4: Prüfzugriff). Ergebnis: ein ZIP im ObjectStore (Rolle: Datei des Mandanten, nicht Teil eines Dokuments) mit
//   documents/<ASN oder Kurz-ID>/<rolle>-<name>   die Dateien (Original und Archivfassung),
//   index.csv                                       eine Zeile je Datei (Dokument, Titel, Datum, Typ, ASN, Rolle, Pfad, SHA-256, Größe),
//   manifest.json                                   Format, Zeitpunkt, Hash-Kette (Kopf) und je Datei Pfad, SHA-256, Größe (auch für index.csv).
// Das Manifest ist von außen prüfbar: `sha256sum` jeder Datei gegen `files[].sha256`. Beim Packen wird jede Datei gegen den gespeicherten Hash geprüft; stimmt etwas nicht,
// scheitert der Export (`integrity_failed`) statt Manipuliertes auszuliefern. Der Export enthält Dokumente ohne Papierkorb. Keine GoBD-Konformitätsaussage (F-24).
// Genau einmal: Lease des Jobs, zusätzlich schließt nur der Aufruf ab, der `running` -> `done` vollzieht; der ZIP-Schreiber ist deterministisch (Zeitstempel = Anlegezeit); zwischen zwei Läufen ändert sich der Kopf der Audit-Kette im Manifest, die Bytes sind also nicht identisch.

struct DMSExportParams: Content, Sendable {
    var document_ids: [UUID]?
    var date_from: String?
    var date_to: String?
    var document_type_id: UUID?
    /// Card C7552498: the new name of `document_type_id`.
    var kind_id: UUID?
    var advisor_year: Int?

    var isPartial: Bool { document_ids != nil || date_from != nil || date_to != nil || document_type_id != nil }
}

struct DMSExportOut: Content, Sendable {
    let id: UUID
    let state: String
    let params: DMSExportParams
    let created_at: String
    let finished_at: String?
    let document_count: Int?
    let file_count: Int?
    let size_bytes: Int64?
    let sha256: String?
    let manifest_sha256: String?
    let error_code: String?
    /// WP-PA7: Zeitpunkt, an dem die ZIP-Datei nach der Aufbewahrungsfrist entfernt wurde (Zustand `expired`).
    let expired_at: String?
}

enum DMSExport {
    static let kind = "dms.export"
    static let advisorKind = "dms.advisor_export"
    static let maxAttempts = 3
    static let format = "labhub-dms-export/1"

    private struct Supplement: Decodable { let report_files: [String: Data]? }

    private struct Payload: Codable { let export_id: UUID; let tenant_id: UUID }

    // MARK: Einreihen und Lesen

    static func enqueue(_ params: DMSExportParams, tenant: UUID, actor: UUID, requestID: String, on db: any Database, reportYear: Int? = nil, reportFiles: [String: Data] = [:]) async throws -> DMSExportOut {
        var p = params
        p.document_type_id = try DMSKinds.merged(p.kind_id, p.document_type_id)
        p.kind_id = p.document_type_id
        p.advisor_year = reportYear
        if let ids = p.document_ids {
            guard !ids.isEmpty || reportYear != nil else { throw DMSError.invalid("document_ids") }
            p.document_ids = Array(Set(ids)).sorted { $0.uuidString < $1.uuidString }
        }
        if let d = p.date_from { p.date_from = try DMSError.date(d, "date_from") }
        if let d = p.date_to { p.date_to = try DMSError.date(d, "date_to") }
        let encoded = try JSONEncoder().encode(p)
        let json: String
        if reportYear != nil {
            guard reportFiles.values.reduce(0, { $0 + $1.count }) <= 20 * 1024 * 1024 else { throw HubError(.payloadTooLarge, "export_too_large") }
            guard var object = try JSONSerialization.jsonObject(with: encoded) as? [String: Any] else { throw Abort(.internalServerError) }
            object["report_files"] = reportFiles.mapValues { $0.base64EncodedString() }
            json = String(decoding: try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]), as: UTF8.self)
        } else {
            json = String(decoding: encoded, as: UTF8.self)
        }
        let jobKind = reportYear == nil ? kind : advisorKind
        let final = p
        return try await dmsTransaction(db) { _, s in
            if let t = final.document_type_id { try await DMSDocuments.requireRef("dms_document_types", t, tenant: tenant, field: "document_type_id", on: s) }
            guard let row = try await s.raw("INSERT INTO dms_exports (tenant_id, params, requested_by) VALUES (\(bind: tenant), \(bind: json)::text::jsonb, \(bind: actor)) RETURNING id").first()
            else { throw Abort(.internalServerError) }
            let id = try row.decode(column: "id", as: UUID.self)
            let payload = String(decoding: try JSONEncoder().encode(Payload(export_id: id, tenant_id: tenant)), as: UTF8.self)
            let job = try await JobService(s).enqueue(kind: jobKind, payload: payload, priority: DMSOCR.priorityBulk)
            try await s.raw("UPDATE dms_exports SET job_id = \(bind: job) WHERE tenant_id = \(bind: tenant) AND id = \(bind: id)").run()
            try await AuditLog.record(AuditEvent(action: "dms.export.requested", actor: actor, tenant: tenant, subjectType: "dms.export", subjectID: id.uuidString, requestID: requestID), on: s)
            guard let out = try await load(id, tenant: tenant, on: s) else { throw Abort(.internalServerError) }
            return out
        }
    }

    private static let columns = "id, state, params::text AS params, created_at, finished_at, document_count, file_count, size_bytes, sha256, manifest_sha256, error_code, expired_at"

    private static func out(_ r: any SQLRow) throws -> DMSExportOut {
        let params = (try? JSONDecoder().decode(DMSExportParams.self, from: Data(try r.decode(column: "params", as: String.self).utf8))) ?? DMSExportParams()
        return DMSExportOut(id: try r.decode(column: "id", as: UUID.self), state: try r.decode(column: "state", as: String.self), params: params,
                            created_at: iso(try r.decode(column: "created_at", as: Date.self)), finished_at: try r.decode(column: "finished_at", as: Date?.self).map(iso),
                            document_count: try r.decode(column: "document_count", as: Int32?.self).map(Int.init), file_count: try r.decode(column: "file_count", as: Int32?.self).map(Int.init),
                            size_bytes: try r.decode(column: "size_bytes", as: Int64?.self), sha256: try r.decode(column: "sha256", as: String?.self),
                            manifest_sha256: try r.decode(column: "manifest_sha256", as: String?.self), error_code: try r.decode(column: "error_code", as: String?.self),
                            expired_at: try r.decode(column: "expired_at", as: Date?.self).map(iso))
    }

    static func load(_ id: UUID, tenant: UUID, on s: any SQLDatabase) async throws -> DMSExportOut? {
        try await s.raw("SELECT \(unsafeRaw: columns) FROM dms_exports WHERE tenant_id = \(bind: tenant) AND id = \(bind: id)").first().map(out)
    }

    static func list(tenant: UUID, on s: any SQLDatabase) async throws -> [DMSExportOut] {
        try await s.raw("SELECT \(unsafeRaw: columns) FROM dms_exports WHERE tenant_id = \(bind: tenant) ORDER BY created_at DESC, id DESC LIMIT 50").all().map(out)
    }

    /// Hash des ZIP, wenn der Export fertig ist (für den Download).
    static func result(_ id: UUID, tenant: UUID, on s: any SQLDatabase) async throws -> (sha256: String, size: Int64, isAdvisor: Bool)? {
        guard let r = try await s.raw("SELECT sha256, size_bytes, params->>'advisor_year' IS NOT NULL AS advisor FROM dms_exports WHERE tenant_id = \(bind: tenant) AND id = \(bind: id) AND state = 'done'").first(),
              let sha = try r.decode(column: "sha256", as: String?.self), let size = try r.decode(column: "size_bytes", as: Int64?.self) else { return nil }
        return (sha, size, try r.decode(column: "advisor", as: Bool.self))
    }

    // MARK: Handler

    /// `quotaBytes`: Speicherquota je Mandant (WP-H11: das ZIP zählt wie jede andere Datei des Mandanten); Standardwert, wirksam ist die Einstellung (Mandant, sonst Betreiber).
    static func handler(tempRoot: String, quotaBytes: Int64 = DMSSourceLimits().quotaBytes, environment: [String: String]? = nil, storeFactory: @escaping @Sendable (any SQLDatabase) throws -> any ObjectStore) -> JobHandler {
        return { job, s in
            guard let payload = try? JSONDecoder().decode(Payload.self, from: Data(job.payload.utf8)) else { throw PermanentJobError(code: "payload_invalid") }
            let quotaBytes = try await DMSSourceLimits(quotaBytes: quotaBytes, environment: environment).resolved(tenant: payload.tenant_id, on: s).quotaBytes
            try await process(job: job, payload: payload, tempRoot: tempRoot, quotaBytes: quotaBytes, store: try storeFactory(s), storeFactory: storeFactory, s: s)
        }
    }

    private struct DocRow { let id: UUID; let title: String; let docDate: String?; let typeName: String?; let asn: Int64?; let folder: UUID?; let detected: String? }
    private struct FileRow { let doc: DocRow; let role: String; let sha256: String; let size: Int64; let mime: String; let path: String }

    /// Closes exports whose job failed for good (crash loop, storage gone) and releases frozen report data. Also catches rows stuck from earlier.
    static func closeAbandoned(on s: any SQLDatabase) async throws {
        try await s.raw("""
            UPDATE dms_exports e SET state = 'failed', finished_at = now(), error_code = 'export_failed',
                                    params = e.params - 'report_files'
            FROM jobs j WHERE e.job_id = j.id AND j.kind IN (\(bind: kind), \(bind: advisorKind)) AND j.state = 'failed_permanent'
              AND e.state IN ('queued', 'running')
            """).run()
    }

    private static func fail(_ run: UUID, tenant: UUID, code: String, on s: any SQLDatabase) async throws {
        try await s.raw("""
            UPDATE dms_exports SET state = 'failed', error_code = \(bind: code), finished_at = now(), params = params - 'report_files' WHERE tenant_id = \(bind: tenant) AND id = \(bind: run) AND state = 'running'
            """).run()
    }

    private static func process(job: ClaimedJob, payload: Payload, tempRoot: String, quotaBytes: Int64, store: any ObjectStore, storeFactory: @escaping @Sendable (any SQLDatabase) throws -> any ObjectStore, s: any SQLDatabase) async throws {
        let tenant = payload.tenant_id, id = payload.export_id
        guard let row = try await s.raw("""
            UPDATE dms_exports SET state = 'running' WHERE tenant_id = \(bind: tenant) AND id = \(bind: id) AND state IN ('queued', 'running')
            RETURNING params::text AS params, created_at
            """).first() else { return }   // abgeschlossen oder unbekannt
        let storedParams = Data(try row.decode(column: "params", as: String.self).utf8)
        let params = try JSONDecoder().decode(DMSExportParams.self, from: storedParams)
        let reportFiles = try JSONDecoder().decode(Supplement.self, from: storedParams).report_files ?? [:]
        if job.kind == advisorKind {
            guard params.document_ids != nil, params.advisor_year != nil, !reportFiles.isEmpty else { throw PermanentJobError(code: "payload_invalid") }
        }
        let createdAt = try row.decode(column: "created_at", as: Date.self)

        let docs = try await s.raw("""
            SELECT d.id, d.title, d.doc_date::text AS doc_date, t.name AS type_name, d.asn, d.folder_id, x.kind AS detected FROM dms_documents d
            LEFT JOIN dms_document_types t ON t.tenant_id = d.tenant_id AND t.id = d.document_type_id
            \(unsafeRaw: DMSDocuments.extractionJoin)
            WHERE d.tenant_id = \(bind: tenant) AND d.trashed_at IS NULL
              AND (\(bind: params.document_ids)::uuid[] IS NULL OR d.id = ANY(\(bind: params.document_ids)::uuid[]))
              AND (\(bind: params.document_type_id)::uuid IS NULL OR d.document_type_id = \(bind: params.document_type_id)::uuid)
              AND (\(bind: params.date_from)::text IS NULL OR COALESCE(d.doc_date, (d.received_at AT TIME ZONE 'UTC')::date) >= \(bind: params.date_from)::text::date)
              AND (\(bind: params.date_to)::text IS NULL OR COALESCE(d.doc_date, (d.received_at AT TIME ZONE 'UTC')::date) <= \(bind: params.date_to)::text::date)
            ORDER BY d.asn NULLS LAST, d.created_at, d.id
            """).all().map { DocRow(id: try $0.decode(column: "id", as: UUID.self), title: try $0.decode(column: "title", as: String.self), docDate: try $0.decode(column: "doc_date", as: String?.self),
                                    typeName: try $0.decode(column: "type_name", as: String?.self), asn: try $0.decode(column: "asn", as: Int64?.self), folder: try $0.decode(column: "folder_id", as: UUID?.self),
                                    detected: try $0.decode(column: "detected", as: String?.self)) }
        let tree = try await DMSFolders.tree(tenant: tenant, on: s)

        let workDir = URL(fileURLWithPath: tempRoot, isDirectory: true).appendingPathComponent("lh-export-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: workDir) }
        let zipURL = workDir.appendingPathComponent("export.zip")
        guard FileManager.default.createFile(atPath: zipURL.path, contents: nil, attributes: [.posixPermissions: 0o600]) else { throw PermanentJobError(code: "workdir_unwritable") }

        var written: [FileRow] = []
        var manifestSHA = "", zipSHA = "", zipSize: Int64 = 0
        do {
            let handle = try FileHandle(forWritingTo: zipURL)
            defer { try? handle.close() }
            let zip = ZIPWriter(handle: handle, timestamp: createdAt)
            for doc in docs {
                let folder = doc.asn.map { "ASN-\($0)" } ?? "ID-\(doc.id.uuidString.lowercased())"
                let files = try await s.raw("""
                    SELECT role, sha256, size_bytes, mime, original_name FROM dms_document_files
                    WHERE tenant_id = \(bind: tenant) AND document_id = \(bind: doc.id) AND role IN ('original', 'archive') ORDER BY role
                    """).all()
                for f in files {
                    try Task.checkCancellation()
                    let role = try f.decode(column: "role", as: String.self), sha = try f.decode(column: "sha256", as: String.self)
                    let mime = try f.decode(column: "mime", as: String.self), size = try f.decode(column: "size_bytes", as: Int64.self)
                    let path = "documents/\(folder)/\(role)-\(safeName(doc.title)).\(DMSDownload.ext(for: mime))"
                    do {
                        let r = try await zip.add(name: path, stream: try await store.get(try ObjectKey(tenantID: tenant, sha256: sha)))
                        guard r.sha256 == sha, r.size == size else {
                            try await fail(id, tenant: tenant, code: "integrity_failed", on: s)
                            throw PermanentJobError(code: "integrity_failed")
                        }
                    } catch ObjectStoreError.notFound {
                        try await fail(id, tenant: tenant, code: "integrity_failed", on: s)
                        throw PermanentJobError(code: "integrity_failed")
                    } catch is ZIPTooLarge {
                        try await fail(id, tenant: tenant, code: "export_too_large", on: s)
                        throw PermanentJobError(code: "export_too_large")
                    } catch where job.attempts >= maxAttempts && !Task.isCancelled && !(error is CancellationError) && !(error is PermanentJobError) {
                        try await fail(id, tenant: tenant, code: "store_unavailable", on: s)
                        throw PermanentJobError(code: "store_unavailable")
                    }
                    written.append(FileRow(doc: doc, role: role, sha256: sha, size: size, mime: mime, path: path))
                }
            }
            let index = indexCSV(written, tree: tree)
            let idx = try await zip.add(name: "index.csv", data: index)
            let chain = try await DMSAuditChain.verify(tenant: tenant, on: s)
            var supplements: [(path: String, sha256: String, size: Int64, role: String)] = []
            // Card 02AB965A: a full export has the whole tree, a partial one only the folders of its documents.
            if let folders = try foldersJSON(tree, used: params.isPartial ? Set(docs.compactMap(\.folder)) : nil) {
                let entry = try await zip.add(name: "folders.json", data: folders)
                supplements.append(("folders.json", entry.sha256, entry.size, "folders"))
            }
            for name in reportFiles.keys.sorted() {
                guard name != "index.csv", name.range(of: "^[a-z0-9_-]+\\.csv$", options: .regularExpression) != nil,
                      let data = reportFiles[name] else { throw PermanentJobError(code: "payload_invalid") }
                let entry = try await zip.add(name: name, data: data)
                supplements.append((name, entry.sha256, entry.size, "report"))
            }
            let manifest = try manifestJSON(tenant: tenant, createdAt: createdAt, files: written, index: idx, supplements: supplements, chain: chain)
            manifestSHA = SHA256.hash(data: manifest).hexString
            try await zip.add(name: "manifest.json", data: manifest)
            try zip.finish()
        } catch is ZIPTooLarge {
            try await fail(id, tenant: tenant, code: "export_too_large", on: s)
            throw PermanentJobError(code: "export_too_large")
        } catch let e as PermanentJobError {
            throw e
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            if Task.isCancelled { throw CancellationError() }
            if job.attempts >= maxAttempts { try await fail(id, tenant: tenant, code: "export_failed", on: s); throw PermanentJobError(code: "export_failed") }
            throw error
        }

        // ZIP in den Objektspeicher (inhaltsadressiert, idempotent), danach Ergebnis in einer Transaktion
        let stored: StoredObject
        do {
            stored = try await store.put(tenant: tenant, stream: try DMSFiles.stream(zipURL), expectedSHA256: nil)
        } catch where job.attempts >= maxAttempts && !Task.isCancelled && !(error is CancellationError) {
            try await fail(id, tenant: tenant, code: "store_unavailable", on: s)
            throw PermanentJobError(code: "store_unavailable")
        }
        zipSHA = stored.key.sha256; zipSize = stored.size
        guard let database = s as? any Database else { throw PermanentJobError(code: "database_unavailable") }
        let (docCount, fileCount, finalSHA, finalSize, manifestHash) = (docs.count, written.count, zipSHA, zipSize, manifestSHA)
        let storedKey = stored.key
        do {
        _ = try await dmsTransaction(database) { _, tx in
            // WP-H11: Quota unter Blob- und Quota-Sperre (Reihenfolge wie DMSDocuments.create), erst dann die files-Zeile
            let fileID = try await DMSUpload.registerWithinQuota(stored, backend: store.kind, contentType: "application/zip", quotaBytes: quotaBytes, on: tx)
            guard try await tx.raw("""
                UPDATE dms_exports SET state = 'done', finished_at = now(), params = params - 'report_files', document_count = \(bind: docCount), file_count = \(bind: fileCount), size_bytes = \(bind: finalSize),
                  sha256 = \(bind: finalSHA), manifest_sha256 = \(bind: manifestHash), file_id = \(bind: fileID)
                WHERE tenant_id = \(bind: tenant) AND id = \(bind: id) AND state = 'running' RETURNING id
                """).first() != nil else { return false }
            try await AuditLog.record(AuditEvent(action: "dms.export.completed", tenant: tenant, subjectType: "dms.export", subjectID: id.uuidString,
                                                 meta: ["documents": .number(Int64(docCount)), "files": .number(Int64(fileCount)), "size": .number(finalSize)]), on: tx)
            return true
        }
        } catch let e as HubError where e.code == "storage_quota_exceeded" {
            // Blob verwerfen (nur wenn nichts auf ihn zeigt), Export endgültig fehlgeschlagen: klarer Code statt stiller Umgehung der Quota
            await DMSUpload.discardIfUnreferenced(storedKey, storeFactory: storeFactory, db: database, logger: Logger(label: "dms.export"))
            try await fail(id, tenant: tenant, code: "storage_quota_exceeded", on: s)
            throw PermanentJobError(code: "storage_quota_exceeded")
        }
    }

    // MARK: Inhalt

    static func safeName(_ title: String) -> String {
        let mapped = title.precomposedStringWithCanonicalMapping.unicodeScalars.map { s -> Character in
            (CharacterSet.controlCharacters.contains(s) || "/\\:*?\"<>|".unicodeScalars.contains(s)) ? "_" : Character(s)
        }.map(String.init).joined().trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        return mapped.isEmpty ? "dokument" : String(mapped.prefix(80))
    }

    private static func indexCSV(_ files: [FileRow], tree: DMSFolders.Tree) -> Data {
        let header = ["document_id", "asn", "title", "doc_date", "document_type", "role", "path", "sha256", "size_bytes", "mime", "folder", "kind"]
        let rows = files.map { f in
            [f.doc.id.uuidString.lowercased(), f.doc.asn.map(String.init) ?? "", HubCSV.text(f.doc.title), f.doc.docDate ?? "",
             HubCSV.text(f.doc.typeName), f.role, HubCSV.text(f.path), f.sha256, String(f.size), f.mime, HubCSV.text(f.doc.folder.map(tree.path) ?? ""),
             HubCSV.text(f.doc.typeName ?? f.doc.detected)]
        }
        return HubCSV.data([header] + rows)
    }

    /// Parents first. `used`: only these folders and the way up to them. Nothing to tell: no file.
    private static func foldersJSON(_ tree: DMSFolders.Tree, used: Set<UUID>?) throws -> Data? {
        struct Entry: Encodable { let id: String; let name: String; let parent_id: String? }
        let parents = Dictionary(uniqueKeysWithValues: tree.ordered.map { ($0.id, $0.parent) })
        var needed = Set<UUID>()
        for start in used ?? Set(parents.keys) { var next: UUID? = start; while let id = next, needed.insert(id).inserted { next = parents[id] ?? nil } }
        let rows = tree.ordered.filter { needed.contains($0.id) }.map { Entry(id: $0.id.uuidString.lowercased(), name: $0.name, parent_id: $0.parent?.uuidString.lowercased()) }
        guard !rows.isEmpty else { return nil }
        let e = JSONEncoder(); e.outputFormatting = [.sortedKeys, .prettyPrinted]
        return try e.encode(rows)
    }

    private static func manifestJSON(tenant: UUID, createdAt: Date, files: [FileRow], index: (sha256: String, size: Int64), supplements: [(path: String, sha256: String, size: Int64, role: String)], chain: DMSChainReport) throws -> Data {
        struct Entry: Encodable { let path: String; let sha256: String; let size_bytes: Int64; let role: String; let document_id: String? }
        struct Chain: Encodable { let entries: Int64; let ok: Bool; let head: String }
        struct Manifest: Encodable {
            let format: String; let tenant_id: String; let created_at: String; let hash_algorithm: String; let note: String; let audit_chain: Chain; let files: [Entry]
        }
        var entries = files.map { Entry(path: $0.path, sha256: $0.sha256, size_bytes: $0.size, role: $0.role, document_id: $0.doc.id.uuidString.lowercased()) }
        entries.append(Entry(path: "index.csv", sha256: index.sha256, size_bytes: index.size, role: "index", document_id: nil))
        entries += supplements.map { Entry(path: $0.path, sha256: $0.sha256, size_bytes: $0.size, role: $0.role, document_id: nil) }
        let m = Manifest(format: format, tenant_id: tenant.uuidString.lowercased(), created_at: iso(createdAt), hash_algorithm: "SHA-256",
                         note: "Prüfzugriff auf den Dokumentenbestand. Keine Aussage zur Konformität mit steuerrechtlichen Vorgaben (GoBD-orientiert).",
                         audit_chain: .init(entries: chain.entries, ok: chain.ok, head: chain.head), files: entries)
        let e = JSONEncoder(); e.outputFormatting = [.sortedKeys, .prettyPrinted]
        return try e.encode(m)
    }


}
