import Vapor
import Fluent
import SQLKit
import Foundation
import NIOCore
import HubCore

// WP-D4: Job `dms.folder.scan` (Payload `{source_id, tenant_id}`). Der Ordner ist ein eingebundenes Volume NUR im Worker-Container (ADR 0003: kein Zustand im
// Backend-Container). Wurzel: `DMS_FOLDER_ROOT`; der Ordner einer Quelle liegt unter `<Wurzel>/<mandanten-uuid>/<config.path>` (ein Mandant erreicht so nie den Ordner
// eines anderen; Symlinks werden weder verfolgt noch aufgenommen; der aufgelöste Pfad muss unter der Mandantenwurzel liegen).
// Stabilitätsprüfung (MODUL-DMS AK-D3): Größe und mtime werden je Lauf gemessen und in `dms_folder_observations` festgehalten; eine Datei wird erst gelesen, wenn zwei
// aufeinanderfolgende Messungen gleich sind und die erste gleiche Messung mindestens `stable_seconds` (Datenbankzeit) zurückliegt. Während des Lesens wird erneut gemessen.
// Nach dem Commit wird die Datei nach `processed/` verschoben, nicht verarbeitbare (Typ, Größe) nach `failed/`; Quota-/Datenbankfehler lassen sie liegen (nächster Lauf).
// A file that cannot be opened, read or moved is skipped, counted and named at the source (`file_not_readable`, `file_not_movable`); the others go on.
// A folder that may not be listed is `folder_not_readable`, never an empty folder (card 41210BBA).
// Absturz zwischen Commit und Verschieben: die Wiederholung findet den Idempotenz-Eintrag (Inhalts-Hash) und verschiebt nur noch.

/// Filesystem access of the folder scan. A hung network mount never returns from a system call and cancellation cannot interrupt one (card DA824314),
/// so each call runs on a queue of its source, off the cooperative pool, and the run gives up after `timeout` (`folder_timeout`). The queue keeps a hung
/// source at one blocked thread, whatever the number of later runs; it only guards resources, nothing depends on it. `before` is the test seam.
struct DMSFolderIO: Sendable {
    var timeout: Duration = .seconds(60)
    var before: @Sendable (_ operation: String) throws -> Void = { _ in }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var queues: [UUID: DispatchQueue] = [:]

    private static func queue(_ source: UUID) -> DispatchQueue {
        lock.lock(); defer { lock.unlock() }
        if let q = queues[source] { return q }
        let q = DispatchQueue(label: "dms.folder.\(source.uuidString)")
        queues[source] = q
        return q
    }

    func run<T: Sendable>(_ source: UUID, _ operation: String, _ work: @escaping @Sendable () throws -> T) async throws -> T {
        let pending = Pending<T>()
        let seconds = Double(timeout.components.seconds) + Double(timeout.components.attoseconds) / 1e18
        let before = self.before
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                pending.attach(continuation)
                Self.queue(source).async {
                    guard pending.isOpen else { return }   // given up while waiting behind a hung call: never run it late
                    do { try before(operation) } catch { pending.finish(.failure(error)); return }
                    guard pending.isOpen else { return }
                    pending.finish(Result { try work() })
                }
                DispatchQueue.global().asyncAfter(deadline: .now() + seconds) { pending.finish(.failure(DMSFolderScan.ScanError("folder_timeout"))) }
            }
        } onCancel: {
            pending.finish(.failure(CancellationError()))
        }
    }

    /// Runs after the calls still pending for the source, without waiting (closing a file on a hung mount may block too).
    func discard(_ source: UUID, _ work: @escaping @Sendable () -> Void) { Self.queue(source).async(execute: work) }

    /// The first result wins: the call, the deadline or the cancellation.
    private final class Pending<T: Sendable>: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<T, any Error>?
        private var result: Result<T, any Error>?

        var isOpen: Bool { lock.lock(); defer { lock.unlock() }; return result == nil }

        func attach(_ c: CheckedContinuation<T, any Error>) {
            lock.lock()
            if let result { lock.unlock(); c.resume(with: result); return }
            continuation = c
            lock.unlock()
        }

        func finish(_ r: Result<T, any Error>) {
            lock.lock()
            guard result == nil else { lock.unlock(); return }
            result = r
            let c = continuation
            continuation = nil
            lock.unlock()
            c?.resume(with: r)
        }
    }
}

enum DMSFolderScan {
    static let kind = "dms.folder.scan"
    static let maxFilesPerRun = 100
    static let reserved: Set<String> = ["processed", "failed"]

    static func handler(storeConfig: @escaping @Sendable () throws -> ObjectStoreConfig, root: String?, limits: DMSSourceLimits, io: DMSFolderIO = DMSFolderIO()) -> JobHandler {
        return { job, s in
            guard let payload = try? JSONDecoder().decode(DMSSources.SourcePayload.self, from: Data(job.payload.utf8)) else { throw PermanentJobError(code: "payload_invalid") }
            guard let db = s as? any Database else { throw PermanentJobError(code: "database_unavailable") }
            let tenant = payload.tenant_id
            guard let source = try await DMSSources.row(payload.source_id, tenant: tenant, on: s), source.kind == .folder, source.enabled,
                  try await DMSSources.dmsActive(tenant: tenant, on: s) else { return }
            let config = try source.decode(FolderSourceConfig.self)
            var stats: [String: Int] = ["files": 0, "ingested": 0, "duplicates": 0, "waiting": 0, "failed": 0]
            var failure: String?
            var fileProblem: String?
            do {
                guard let root, root.hasPrefix("/") else { throw ScanError("folder_root_missing") }
                fileProblem = try await scan(source: source, config: config, root: root, io: io, limits: limits, objectStore: try storeConfig(), db: db, s: s, stats: &stats, requestID: "folder-\(job.id.uuidString.prefix(8).lowercased())")
            } catch is CancellationError {
                throw CancellationError()
            } catch let e as ScanError { failure = e.code
            } catch let e as HubError { failure = e.code == "storage_quota_exceeded" ? e.code : "ingest_failed"
            } catch { failure = "scan_failed" }
            // A single blocked file is shown but does not slow down the other files; only a failed run backs off.
            let finalStats = stats, finalFailure = failure ?? fileProblem, backOff = failure != nil
            _ = try await dmsTransaction(db) { _, t in
                try await DMSSources.record(source.id, tenant: tenant, stats: finalStats, error: finalFailure, on: t)
                try await DMSSources.schedule(source: source.id, tenant: tenant, delaySeconds: backOff ? min(3600, config.interval_seconds * 4) : config.interval_seconds,
                                              expedite: false, afterJob: job.id, on: t)
                return 0
            }
        }
    }

    struct ScanError: Error { let code: String; init(_ c: String) { code = c } }

    /// Reading one file failed; unlike quota or database errors this concerns only that file.
    private struct FileReadError: Error {}

    private static func denied(_ code: Int32) -> Bool { code == EACCES || code == EPERM }

    /// True when the folder is there but the worker may not reach it (a parent without search permission).
    private static func isDenied(root: String, tenant: UUID, path: String) -> Bool {
        var st = stat()
        return stat("\(root)/\(tenant.uuidString.lowercased())/\(path)", &st) != 0 && denied(errno)
    }

    /// Der Ordner der Quelle; nil, wenn er nicht existiert, kein Verzeichnis ist oder (nach Auflösen von Links) die Mandantenwurzel verlässt.
    static func resolve(root: String, tenant: UUID, path: String) -> URL? {
        let tenantRoot = URL(fileURLWithPath: root, isDirectory: true).appendingPathComponent(tenant.uuidString.lowercased(), isDirectory: true).resolvingSymlinksInPath()
        let dir = tenantRoot.appendingPathComponent(path, isDirectory: true).resolvingSymlinksInPath()
        var isDir: ObjCBool = false
        guard dir.path.hasPrefix(tenantRoot.path + "/"), FileManager.default.fileExists(atPath: dir.path, isDirectory: &isDir), isDir.boolValue else { return nil }
        return dir
    }

    private struct Measure { let size: Int64; let mtimeMicros: Int64 }

    private static func measure(_ url: URL) throws -> Measure? {
        var st = stat()
        guard lstat(url.path, &st) == 0 else {
            if denied(errno) { throw ScanError("folder_not_readable") }   // listable but not searchable
            return nil
        }
        guard (st.st_mode & S_IFMT) == S_IFREG else { return nil }   // nur reguläre Dateien, keine Links
        #if canImport(Darwin)
        let mtime = st.st_mtimespec
        #else
        let mtime = st.st_mtim
        #endif
        return Measure(size: Int64(st.st_size), mtimeMicros: Int64(mtime.tv_sec) * 1_000_000 + Int64(mtime.tv_nsec) / 1000)
    }

    private static func scan(source: DMSSourceRow, config: FolderSourceConfig, root: String, io: DMSFolderIO, limits: DMSSourceLimits, objectStore: ObjectStoreConfig, db: any Database,
                             s: any SQLDatabase, stats: inout [String: Int], requestID: String) async throws -> String? {
        let tenant = source.tenant
        let limits = try await limits.resolved(tenant: tenant, on: s)
        let id = source.id
        guard let dir = try await io.run(id, "resolve", { resolve(root: root, tenant: tenant, path: config.path) }) else {
            let blocked = try await io.run(id, "resolve", { isDenied(root: root, tenant: tenant, path: config.path) })
            throw ScanError(blocked ? "folder_not_readable" : "folder_not_found")
        }
        let names: [String]
        do {
            names = try await io.run(id, "list") {
                try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { !$0.hasPrefix(".") && !reserved.contains($0) && $0.utf8.count <= 255 }.sorted()
            }
        } catch let e as ScanError { throw e
        } catch is CancellationError { throw CancellationError()
        } catch { throw ScanError("folder_not_readable") }
        // Messungen von verschwundenen Dateien entfernen
        if names.isEmpty {
            try await s.raw("DELETE FROM dms_folder_observations WHERE tenant_id = \(bind: tenant) AND source_id = \(bind: source.id)").run()
        } else {
            try await s.raw("DELETE FROM dms_folder_observations WHERE tenant_id = \(bind: tenant) AND source_id = \(bind: source.id) AND rel_name NOT IN (\(binds: names))").run()
        }
        var handled = 0
        var problem: String?
        /// False when this file could not be moved; a hung folder or a cancelled run still ends the run.
        func moveAway(_ url: URL, _ sub: String) async throws -> Bool {
            do {
                try await io.run(id, "move") { try move(url, into: dir, sub) }
                return true
            } catch let e as ScanError { throw e
            } catch is CancellationError { throw CancellationError()
            } catch { return false }
        }
        for name in names {
            try Task.checkCancellation()
            let url = dir.appendingPathComponent(name)
            guard let m = try await io.run(id, "stat", { try measure(url) }) else { continue }
            stats["files", default: 0] += 1
            // Messung vergleichen und festhalten (Zeit aus der Datenbank)
            let stable = try await s.raw("""
                WITH prev AS (SELECT size_bytes, mtime_us, first_seen_at FROM dms_folder_observations WHERE source_id = \(bind: source.id) AND rel_name = \(bind: name)),
                up AS (INSERT INTO dms_folder_observations (tenant_id, source_id, rel_name, size_bytes, mtime_us) VALUES (\(bind: tenant), \(bind: source.id), \(bind: name), \(bind: m.size), \(bind: m.mtimeMicros))
                       ON CONFLICT (source_id, rel_name) DO UPDATE SET size_bytes = EXCLUDED.size_bytes, mtime_us = EXCLUDED.mtime_us,
                         first_seen_at = CASE WHEN dms_folder_observations.size_bytes = EXCLUDED.size_bytes AND dms_folder_observations.mtime_us = EXCLUDED.mtime_us
                                              THEN dms_folder_observations.first_seen_at ELSE now() END
                       RETURNING 1)
                SELECT COALESCE((SELECT size_bytes = \(bind: m.size) AND mtime_us = \(bind: m.mtimeMicros) AND first_seen_at <= now() - make_interval(secs => \(bind: config.stable_seconds)) FROM prev), false) AS stable
                FROM (SELECT count(*) FROM up) forced
                """).first()?.decode(column: "stable", as: Bool.self) ?? false
            guard stable else { stats["waiting", default: 0] += 1; continue }
            guard handled < maxFilesPerRun else { stats["waiting", default: 0] += 1; continue }
            handled += 1

            if m.size > limits.maxUploadBytes {
                stats["failed", default: 0] += 1
                if try await moveAway(url, "failed") { try await forget(name, source, s) } else { problem = "file_not_movable"; handled -= 1 }
                continue
            }
            // O_NOFOLLOW: wird die Datei zwischen Messung und Öffnen durch einen Link ersetzt, scheitert das Öffnen (kein Lesen außerhalb des Ordners)
            let opened: (UnsafeSendableBox<FileHandle>, Data)?
            do {
                opened = try await io.run(id, "open") { () -> (UnsafeSendableBox<FileHandle>, Data)? in
                    let fd = open(url.path, O_RDONLY | O_NOFOLLOW)
                    guard fd >= 0 else {
                        if denied(errno) { throw POSIXError(.EACCES) }
                        return nil
                    }
                    let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
                    let head = (try? handle.read(upToCount: DMSFileKind.sniffLength)) ?? Data()
                    try? handle.seek(toOffset: 0)
                    return (UnsafeSendableBox(handle), head)
                }
            } catch is POSIXError {
                stats["failed", default: 0] += 1; problem = "file_not_readable"; handled -= 1
                continue
            }
            guard let (box, head) = opened else { stats["waiting", default: 0] += 1; continue }
            guard let kind = DMSFileKind.sniff(Array(head)) else {
                io.discard(id) { try? box.value.close() }
                stats["failed", default: 0] += 1
                if try await moveAway(url, "failed") { try await forget(name, source, s) } else { problem = "file_not_movable"; handled -= 1 }
                continue
            }
            var stream = ByteStream(unfolding: {
                let chunk: Data?
                do { chunk = try await io.run(id, "read") { try box.value.read(upToCount: objectStoreChunkSize) }
                } catch let e as ScanError { throw e
                } catch is CancellationError { throw CancellationError()
                } catch { throw FileReadError() }
                guard let d = chunk, !d.isEmpty else { io.discard(id) { try? box.value.close() }; return nil }
                return ByteBuffer(data: d)
            })
            let cleaned = DMSSourceIngest.cleanName(name)
            let outcome: SourceIngestOutcome
            do {
                var einvoice: EInvoice?
                if kind == .xml {
                    // XML is read completely first: whatever is no (harmless) invoice goes to `failed/` like any other file the hub does not take.
                    let data = m.size <= Int64(EInvoiceReader.maxBytes) ? try await DMSEInvoice.collect(stream) : Data()
                    guard let file = try? EInvoiceReader.read(data) else {
                        io.discard(id) { try? box.value.close() }
                        try await io.run(id, "move") { try move(url, into: dir, "failed") }; stats["failed", default: 0] += 1; try await forget(name, source, s); continue
                    }
                    einvoice = file.invoice
                    stream = DMSSourceIngest.stream(data)
                }
                outcome = try await DMSSourceIngest.ingest(stream: stream, kind: kind, filename: cleaned, title: DMSSourceIngest.title(fromFilename: cleaned, fallback: "Dokument"),
                                                           itemKey: { DMSSourceIngest.itemKey("folder", $0) }, sender: nil, originRef: "folder:\(name)", source: source,
                                                           ingestSource: .folder, limits: limits, config: objectStore, requestID: requestID, einvoice: einvoice, db: db)
            } catch is FileReadError {
                io.discard(id) { try? box.value.close() }
                stats["failed", default: 0] += 1; problem = "file_not_readable"; handled -= 1
                continue
            } catch {
                io.discard(id) { try? box.value.close() }
                throw error   // Quota, Datenbank: Datei bleibt liegen, nächster Lauf
            }
            io.discard(id) { try? box.value.close() }
            // Hat sich die Datei während des Lesens verändert, wurde sie womöglich unvollständig gelesen: Messung zurücksetzen, nicht verschieben
            guard let after = try await io.run(id, "stat", { try measure(url) }), after.size == m.size, after.mtimeMicros == m.mtimeMicros else {
                try await s.raw("DELETE FROM dms_folder_observations WHERE source_id = \(bind: source.id) AND rel_name = \(bind: name)").run()
                stats["waiting", default: 0] += 1
                continue
            }
            switch outcome {
            case .ingested: stats["ingested", default: 0] += 1
            case .duplicate: stats["duplicates", default: 0] += 1
            case .unsupportedType, .tooLarge:
                stats["failed", default: 0] += 1
                if try await moveAway(url, "failed") { try await forget(name, source, s) } else { problem = "file_not_movable"; handled -= 1 }
                continue
            }
            if try await moveAway(url, "processed") {
                try await forget(name, source, s)
            } else {
                stats["failed", default: 0] += 1; problem = "file_not_movable"
                // taken in before: it must not use up the limit of a run for the files behind it
                if case .duplicate = outcome { handled -= 1 }
            }
        }
        return problem
    }

    private static func forget(_ name: String, _ source: DMSSourceRow, _ s: any SQLDatabase) async throws {
        try await s.raw("DELETE FROM dms_folder_observations WHERE source_id = \(bind: source.id) AND rel_name = \(bind: name)").run()
    }

    /// Verschiebt in `processed/` oder `failed/` (Name bei Kollision mit Zeitstempel und Zufall ergänzt, nie überschreiben).
    private static func move(_ url: URL, into dir: URL, _ sub: String) throws {
        let fm = FileManager.default
        let target = dir.appendingPathComponent(sub, isDirectory: true)
        try fm.createDirectory(at: target, withIntermediateDirectories: true)
        var dest = target.appendingPathComponent(url.lastPathComponent)
        if fm.fileExists(atPath: dest.path) {
            let ext = url.pathExtension
            let stem = url.deletingPathExtension().lastPathComponent
            dest = target.appendingPathComponent("\(stem)-\(UUID().uuidString.prefix(8).lowercased())" + (ext.isEmpty ? "" : ".\(ext)"))
        }
        try fm.moveItem(at: url, to: dest)
    }
}
