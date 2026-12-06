import Vapor
import Fluent
import SQLKit
import NIOCore
import HubCore

// WP-PA4 Miniaturen (MODUL-DMS Abschnitt 5.2). Job `dms.thumbnail`, Payload `{document_id, tenant_id}`; Ergebnis ist die Datei mit Rolle `thumbnail`.
// - Einreihen: nach erfolgreicher OCR in derselben Transaktion (`DMSOCR`), für den Bestand über `App dms-thumbnails` (`backfill`).
// - Zustand je Dokument in `dms_thumbnails` (queued, done, unsupported, failed). Er macht den Nachlauf fortsetzbar: nur Dokumente ohne Zeile werden eingereiht.
// - Quelle: Archivfassung (PDF), sonst das Original, wenn es ein PDF ist; anderes gilt als `unsupported` (kein Fehler).
// - Werkzeug `pdftoppm` (Poppler, im Worker-Image) als eigener Prozess mit Zeit- und Speicherlimit; Datei zählt zur Speicherquota des Mandanten (WP-H11).

struct CreateDMSThumbnails: AsyncMigration {
    let name = "dms_039_thumbnails"
    func prepare(on db: any Database) async throws {
        try await run(db, ["""
            CREATE TABLE dms_thumbnails (tenant_id uuid NOT NULL, document_id uuid PRIMARY KEY,
              state text NOT NULL CHECK (state IN ('queued', 'done', 'unsupported', 'failed')),
              error_code text CHECK (error_code IS NULL OR char_length(error_code) <= 64),
              updated_at timestamptz NOT NULL DEFAULT now(),
              FOREIGN KEY (tenant_id, document_id) REFERENCES dms_documents (tenant_id, id))
            """])
    }
    func revert(on db: any Database) async throws {
        try await run(db, ["DROP TABLE IF EXISTS dms_thumbnails"])
    }
}

/// Fehler der Erzeugung mit stabilem Code. `permanent`: Wiederholen ist sinnlos.
struct ThumbnailFailure: Error, Equatable, CustomStringConvertible {
    let code: String
    let permanent: Bool
    var description: String { code }
}

protocol ThumbnailRendering: Sendable {
    /// Schreibt die Miniatur (JPEG) ins Arbeitsverzeichnis und gibt ihren Pfad zurück.
    func render(input: URL, mime: String, workDir: URL) async throws -> URL
}

struct ThumbnailConfig: Sendable, Equatable {
    var tool = "pdftoppm"
    var timeoutSeconds = 60           // je Dokument
    var memoryMB = 1024               // Adressraumlimit (Linux)
    var size = 400                    // längere Kante in Pixeln
    var maxBytes = 2 << 20            // größere Ergebnisse gelten als Fehler
}

struct ThumbnailToolEngine: ThumbnailRendering {
    let config: ThumbnailConfig

    func render(input: URL, mime: String, workDir: URL) async throws -> URL {
        guard mime == "application/pdf" else { throw ThumbnailFailure(code: "thumbnail_unsupported", permanent: true) }
        let base = workDir.appendingPathComponent("thumb")
        let r: ToolProcessResult
        do {
            r = try await ToolProcess.run(config.tool, ["-f", "1", "-l", "1", "-singlefile", "-scale-to", "\(config.size)", "-jpeg", "-jpegopt", "quality=80", input.path, base.path],
                                          workDir: workDir, timeout: TimeInterval(config.timeoutSeconds), memoryBytes: Int64(config.memoryMB) << 20, inheritEnvironment: false)
        } catch { throw ThumbnailFailure(code: "thumbnail_tool_unavailable", permanent: false) }
        if r.timedOut { throw ThumbnailFailure(code: "thumbnail_timeout", permanent: true) }
        let out = base.appendingPathExtension("jpg")
        guard r.exitCode == 0, FileManager.default.fileExists(atPath: out.path) else { throw ThumbnailFailure(code: "thumbnail_failed", permanent: true) }
        let size = (try? FileManager.default.attributesOfItem(atPath: out.path)[.size] as? Int) ?? 0
        guard size > 0, size <= config.maxBytes else { throw ThumbnailFailure(code: "thumbnail_too_large", permanent: true) }
        return out
    }

    /// Worker-Start: Werkzeug vorhanden (sonst liefen alle Aufträge in die Quarantäne).
    static func preflight(config: ThumbnailConfig, workDir: URL) async -> String? {
        guard let r = try? await ToolProcess.run(config.tool, ["-v"], workDir: workDir, timeout: 30), (r.stdout + r.stderr).contains("pdftoppm") else {
            return "Werkzeug fehlt oder startet nicht: \(config.tool)"
        }
        return nil
    }
}

enum DMSThumbnail {
    static let kind = "dms.thumbnail"
    static let maxAttempts = 3
    static let priority = -10   // nach OCR (manuell 10, Massenimport 0)

    private struct Payload: Codable { let document_id: UUID; let tenant_id: UUID }

    /// Legt Zustand `queued` und den Job an (Transaktion des Aufrufers). Gibt es schon eine Zeile, passiert nichts.
    @discardableResult
    static func enqueue(document: UUID, tenant: UUID, on s: any SQLDatabase) async throws -> Bool {
        guard try await s.raw("""
            INSERT INTO dms_thumbnails (tenant_id, document_id, state) VALUES (\(bind: tenant), \(bind: document), 'queued')
            ON CONFLICT (document_id) DO NOTHING RETURNING document_id
            """).first() != nil else { return false }
        let payload = String(decoding: try JSONEncoder().encode(Payload(document_id: document, tenant_id: tenant)), as: UTF8.self)
        try await JobService(s).enqueue(kind: kind, payload: payload, priority: priority)
        return true
    }

    /// Nachlauf für den Bestand (`App dms-thumbnails`): reiht Dokumente ohne Zustandszeile ein (nicht im Papierkorb), je Stapel eine Transaktion.
    /// Fortsetzbar: ein abgebrochener Lauf verliert höchstens den offenen Stapel (Rollback), der nächste Lauf beginnt bei den übrigen.
    /// Zwei gleichzeitige Läufe überspringen gesperrte Zeilen (`SKIP LOCKED`) und reihen jedes Dokument genau einmal ein.
    /// `retryFailed`: gescheiterte Dokumente (z. B. Quota) vorher wieder freigeben. `limit`: höchstens so viele Dokumente (nil = alle).
    static func backfill(batchSize: Int = 200, limit: Int? = nil, retryFailed: Bool = false, on db: any Database) async throws -> Int {
        if retryFailed {
            try await sql(db).raw("""
                DELETE FROM dms_thumbnails t WHERE t.state = 'failed'
                  AND NOT EXISTS (SELECT 1 FROM dms_document_files f WHERE f.document_id = t.document_id AND f.role = 'thumbnail')
                """).run()
        }
        var total = 0
        while limit.map({ total < $0 }) ?? true {
            let take = min(batchSize, limit.map { $0 - total } ?? batchSize)
            let n = try await dmsTransaction(db) { _, s in
                let rows = try await s.raw("""
                    SELECT d.tenant_id, d.id FROM dms_documents d
                    WHERE d.trashed_at IS NULL AND NOT EXISTS (SELECT 1 FROM dms_thumbnails t WHERE t.document_id = d.id)
                    ORDER BY d.created_at, d.id LIMIT \(bind: take) FOR UPDATE OF d SKIP LOCKED
                    """).all()
                var queued = 0
                for r in rows {
                    if try await enqueue(document: try r.decode(column: "id", as: UUID.self), tenant: try r.decode(column: "tenant_id", as: UUID.self), on: s) { queued += 1 }
                }
                return (rows.count, queued)
            }
            total += n.1
            if n.0 == 0 { break }
        }
        return total
    }

    // MARK: Handler

    static func handler(engine: any ThumbnailRendering, tempRoot: String, quotaBytes: Int64 = DMSSourceLimits.fromEnvironment().quotaBytes,
                        storeFactory: @escaping @Sendable (any SQLDatabase) throws -> any ObjectStore) -> JobHandler {
        return { job, s in
            guard let payload = try? JSONDecoder().decode(Payload.self, from: Data(job.payload.utf8)) else { throw PermanentJobError(code: "payload_invalid") }
            try await process(job: job, payload: payload, engine: engine, tempRoot: tempRoot, quotaBytes: quotaBytes, storeFactory: storeFactory, s: s)
        }
    }

    private static func process(job: ClaimedJob, payload: Payload, engine: any ThumbnailRendering, tempRoot: String, quotaBytes: Int64,
                                storeFactory: @escaping @Sendable (any SQLDatabase) throws -> any ObjectStore, s: any SQLDatabase) async throws {
        let tenant = payload.tenant_id, document = payload.document_id
        // Erledigt, unmöglich oder Dokument weg: nichts tun (wiederholter Job, zweiter Worker)
        guard try await s.raw("SELECT state FROM dms_thumbnails WHERE tenant_id = \(bind: tenant) AND document_id = \(bind: document)").first()?
            .decode(column: "state", as: String.self) == "queued" else { return }
        let files = try await s.raw("""
            SELECT role, sha256, mime FROM dms_document_files WHERE tenant_id = \(bind: tenant) AND document_id = \(bind: document) AND role IN ('archive', 'original', 'thumbnail')
            """).all()
        func file(_ role: String) throws -> (sha: String, mime: String)? {
            guard let r = try files.first(where: { try $0.decode(column: "role", as: String.self) == role }) else { return nil }
            return (try r.decode(column: "sha256", as: String.self), try r.decode(column: "mime", as: String.self))
        }
        if try file("thumbnail") != nil { try await finish(document, tenant: tenant, state: "done", code: nil, on: s); return }
        guard let source = try [file("archive"), file("original")].compactMap({ $0 }).first(where: { $0.mime == "application/pdf" }) else {
            try await finish(document, tenant: tenant, state: "unsupported", code: nil, on: s); return
        }

        let store = try storeFactory(s)
        let workDir = URL(fileURLWithPath: tempRoot, isDirectory: true).appendingPathComponent("lh-thumb-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: workDir) }
        let image: URL
        do {
            let input = workDir.appendingPathComponent("input")
            try await copy(try await store.get(try ObjectKey(tenantID: tenant, sha256: source.sha)), to: input)
            image = try await engine.render(input: input, mime: source.mime, workDir: workDir)
        } catch is CancellationError {
            throw CancellationError()
        } catch let f as ThumbnailFailure {
            if f.code == "thumbnail_unsupported" { try await finish(document, tenant: tenant, state: "unsupported", code: nil, on: s); return }
            if f.permanent || job.attempts >= maxAttempts { try await finish(document, tenant: tenant, state: "failed", code: f.code, on: s) }
            if f.permanent { throw PermanentJobError(code: f.code) }
            throw f
        } catch ObjectStoreError.notFound {
            try await finish(document, tenant: tenant, state: "failed", code: "source_missing", on: s)
            throw PermanentJobError(code: "source_missing")
        } catch {
            if Task.isCancelled { throw CancellationError() }
            if job.attempts >= maxAttempts { try await finish(document, tenant: tenant, state: "failed", code: "thumbnail_failed", on: s) }
            throw error
        }

        let stored = try await store.put(tenant: tenant, stream: try fileStream(image), expectedSHA256: nil)
        guard let database = s as? any Database else { throw ThumbnailFailure(code: "database_unavailable", permanent: false) }
        do {
            try await dmsTransaction(database) { _, tx in
                let fileID = try await DMSUpload.registerWithinQuota(stored, backend: store.kind, contentType: "image/jpeg", quotaBytes: quotaBytes, on: tx)
                guard try await tx.raw("SELECT state FROM dms_thumbnails WHERE tenant_id = \(bind: tenant) AND document_id = \(bind: document) FOR UPDATE").first()?
                    .decode(column: "state", as: String.self) == "queued" else { return }
                guard try await tx.raw("SELECT 1 AS x FROM dms_documents WHERE tenant_id = \(bind: tenant) AND id = \(bind: document) FOR SHARE").first() != nil else { return }
                try await tx.raw("""
                    INSERT INTO dms_document_files (tenant_id, document_id, role, file_id, mime, size_bytes, sha256)
                    VALUES (\(bind: tenant), \(bind: document), 'thumbnail', \(bind: fileID), 'image/jpeg', \(bind: stored.size), \(bind: stored.key.sha256))
                    ON CONFLICT (document_id, role) WHERE role IN ('archive', 'thumbnail') DO NOTHING
                    """).run()
                try await finish(document, tenant: tenant, state: "done", code: nil, on: tx)
            }
        } catch let e as HubError where e.code == "storage_quota_exceeded" {
            await DMSUpload.discardIfUnreferenced(stored.key, storeFactory: storeFactory, db: database, logger: Logger(label: "dms.thumbnail"))
            try await finish(document, tenant: tenant, state: "failed", code: "storage_quota_exceeded", on: s)
            throw PermanentJobError(code: "storage_quota_exceeded")
        }
    }

    private static func finish(_ document: UUID, tenant: UUID, state: String, code: String?, on s: any SQLDatabase) async throws {
        try await s.raw("""
            UPDATE dms_thumbnails SET state = \(bind: state), error_code = \(bind: code), updated_at = now()
            WHERE tenant_id = \(bind: tenant) AND document_id = \(bind: document) AND state = 'queued'
            """).run()
    }

    private static func copy(_ stream: ByteStream, to url: URL) async throws {
        guard FileManager.default.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600]) else { throw ThumbnailFailure(code: "workdir_unwritable", permanent: false) }
        let h = try FileHandle(forWritingTo: url)
        defer { try? h.close() }
        for try await chunk in stream { try h.write(contentsOf: Data(buffer: chunk)) }
    }

    private static func fileStream(_ url: URL) throws -> ByteStream {
        let box = UnsafeSendableBox(try FileHandle(forReadingFrom: url))
        return ByteStream(unfolding: {
            guard let d = try box.value.read(upToCount: objectStoreChunkSize), !d.isEmpty else { try? box.value.close(); return nil }
            return ByteBuffer(data: d)
        })
    }
}

/// `App dms-thumbnails [--batch N] [--limit N] [--retry-failed]`: Nachlauf für den Bestand. Reiht nur ein; erzeugt werden die Miniaturen vom Worker.
/// Abbrechen (Strg-C) und erneut starten ist jederzeit möglich.
public struct DMSThumbnailBackfillCommand: AsyncCommand {
    public struct Signature: CommandSignature {
        @Option(name: "batch", help: "Dokumente je Transaktion (Standard 200)") var batch: Int?
        @Option(name: "limit", help: "höchstens so viele Dokumente einreihen") var limit: Int?
        @Flag(name: "retry-failed", help: "gescheiterte Miniaturen erneut einreihen") var retryFailed: Bool
        public init() {}
    }
    public init() {}
    public var help: String { "WP-PA4: Miniaturen für den Bestand einreihen (fortsetzbar)" }

    public func run(using context: CommandContext, signature: Signature) async throws {
        let n = try await DMSThumbnail.backfill(batchSize: max(1, min(signature.batch ?? 200, 10_000)), limit: signature.limit.map { max(0, $0) },
                                                retryFailed: signature.retryFailed, on: context.application.db)
        context.console.print("Miniaturen eingereiht: \(n)")
    }
}
