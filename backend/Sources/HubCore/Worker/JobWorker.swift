import Vapor
import Foundation
import SQLKit

// WP-O1 (ADR 0006, ADR 0003): Worker-Schleife über `JobService`. Zustandslos: alles Korrekte steht in der Datenbank (Lease, Versuche, Quarantäne);
// die Instanzuhr dient nur zum Schlafen, nie zur Entscheidung über Lease-Gültigkeit (das macht `now()` in der Datenbank).

public typealias JobHandler = @Sendable (ClaimedJob, any SQLDatabase) async throws -> Void

/// WP-PA1R: Aufräumschritt eines Moduls zu einer Job-Art. Der Worker ruft ihn zwischen zwei Jobs auf; er muss idempotent und mit mehreren Workern sicher sein.
public typealias JobSweep = @Sendable (any SQLDatabase) async throws -> Void

/// Card D7342E93: cleanup of the core that does not belong to a job kind. Same rules as a `JobSweep`, but it also runs while jobs are waiting.
/// Does one small portion; `true` asks for the next one soon.
public typealias Housekeeping = @Sendable (any SQLDatabase) async throws -> Bool

/// Ein Handler wirft das, wenn Wiederholen sinnlos ist (z. B. nicht unterstützte Eingabe): der Job geht ohne weitere Versuche in Quarantäne.
public struct PermanentJobError: Error, Sendable {
    public let code: String
    public init(code: String) { self.code = code }
}

public final class JobWorker: @unchecked Sendable {
    package let jobs: JobService
    package let db: any SQLDatabase
    package let kinds: [String]
    let handlers: [String: JobHandler]
    let sweeps: [JobSweep]
    let housekeeping: Housekeeping?
    /// Pause between two complete cleanups of this process. Only saves work: what is due is decided by the database.
    static let housekeepingInterval = Duration.seconds(300)
    let leaseSeconds: Int
    let pollInterval: Duration
    let retryBackoffSeconds: Int
    package let logger: Logger
    public let owner: String
    private let lock = NSLock()
    private var shuttingDown = false
    private var woken = false

    public init(db: any SQLDatabase, kinds: [String], handlers: [String: JobHandler], leaseSeconds: Int = 60, pollInterval: Duration = .seconds(1),
                retryBackoffSeconds: Int = 5, logger: Logger, owner: String = JobWorker.makeOwner(), maxAttempts: Int = 3, sweeps: [JobSweep] = [],
                housekeeping: Housekeeping? = nil) {
        precondition(leaseSeconds >= 1)
        self.db = db; self.jobs = JobService(db, maxAttempts: maxAttempts); self.kinds = kinds; self.handlers = handlers
        self.leaseSeconds = leaseSeconds; self.pollInterval = pollInterval; self.retryBackoffSeconds = retryBackoffSeconds
        self.logger = logger; self.owner = owner; self.sweeps = sweeps; self.housekeeping = housekeeping
    }

    /// Eindeutig je Prozess und Lauf (Prozess-ID plus Zufall), enthält keinen Hostnamen.
    public static func makeOwner() -> String { "w-\(ProcessInfo.processInfo.processIdentifier)-\(UUID().uuidString.prefix(8).lowercased())" }

    public var isShuttingDown: Bool { lock.lock(); defer { lock.unlock() }; return shuttingDown }

    /// Fordert ein geordnetes Ende an (SIGTERM): der laufende Job wird abgebrochen und seine Lease freigegeben, dann endet `run()`.
    public func requestShutdown() { lock.lock(); shuttingDown = true; lock.unlock() }

    /// Ends the current idle wait early (WP-K7, `JobWakeup`).
    package func wake() { lock.lock(); woken = true; lock.unlock() }

    private func takeWake() -> Bool { lock.lock(); defer { lock.unlock() }; let v = woken; woken = false; return v }

    /// Läuft bis `requestShutdown()`.
    public func run() async {
        logger.info("Worker gestartet", metadata: ["owner": "\(owner)", "kinds": "\(kinds.joined(separator: ","))"])
        var nextHousekeeping = ContinuousClock.now
        while !isShuttingDown {
            if let housekeeping, ContinuousClock.now >= nextHousekeeping {   // before claiming, so that a full queue cannot hold it up
                if await !runHousekeeping(housekeeping) { nextHousekeeping = .now + Self.housekeepingInterval }
            }
            do {
                if let job = try await jobs.claim(owner: owner, leaseSeconds: leaseSeconds, kinds: kinds) {
                    await process(job)
                    continue
                }
                await runSweeps()   // Leerlauf: `claim` hat soeben abgelaufene Jobs endgültig beendet, deren Abläufe räumt das Modul auf
            } catch {
                logger.error("Abholen fehlgeschlagen, neuer Versuch", metadata: ["error": "\(type(of: error))"])
            }
            await sleepInterruptibly(pollInterval)
        }
        logger.info("Worker beendet", metadata: ["owner": "\(owner)"])
    }

    /// `true`: there is more to do. After an error the next attempt waits for the regular interval.
    private func runHousekeeping(_ step: Housekeeping) async -> Bool {
        do { return try await step(db) } catch {
            logger.warning("Cleanup failed", metadata: ["error": "\(type(of: error))"])
            return false
        }
    }

    private func runSweeps() async {
        for sweep in sweeps {
            do { try await sweep(db) } catch { logger.warning("Aufräumschritt fehlgeschlagen", metadata: ["error": "\(type(of: error))"]) }
        }
    }

    private func sleepInterruptibly(_ d: Duration) async {
        let slice = Duration.milliseconds(50)
        var left = d
        while left > .zero, !isShuttingDown, !takeWake() {
            let step = min(left, slice)
            try? await Task.sleep(for: step)
            left -= step
        }
    }

    private final class Flag: @unchecked Sendable {
        private let lock = NSLock(); private var v = false
        func set() { lock.lock(); v = true; lock.unlock() }
        var value: Bool { lock.lock(); defer { lock.unlock() }; return v }
    }

    private func process(_ job: ClaimedJob) async {
        guard let handler = handlers[job.kind] else {
            // Nicht erreichbar (Art-Filter), aber sicher: nie einen unbekannten Job anfassen.
            try? await jobs.release(job.id, owner: owner)
            return
        }
        if isShuttingDown { try? await jobs.release(job.id, owner: owner); return }
        let db = self.db
        let work = Task<Void, Error> { try await handler(job, db) }
        let lost = Flag()
        let jobs = self.jobs, owner = self.owner, lease = leaseSeconds, logger = self.logger
        let renewer = Task {
            let interval = Duration.milliseconds(max(lease * 1000 / 3, 100))
            while !Task.isCancelled {
                try? await Task.sleep(for: interval)
                if Task.isCancelled { return }
                do {
                    if try await !jobs.renew(job.id, owner: owner, leaseSeconds: lease) {
                        lost.set(); work.cancel()
                        logger.warning("Lease verloren, Auftrag wird abgebrochen", metadata: ["job": "\(job.id)"])
                        return
                    }
                } catch {
                    logger.warning("Lease-Erneuerung fehlgeschlagen", metadata: ["job": "\(job.id)"])
                }
            }
        }
        let watcher = Task { [self] in
            while !Task.isCancelled {
                if isShuttingDown { work.cancel(); return }
                try? await Task.sleep(for: .milliseconds(50))
            }
        }
        let result = await work.result
        renewer.cancel(); watcher.cancel()
        await renewer.value; await watcher.value

        if lost.value { return }  // ein anderer Worker besitzt den Job; nichts mehr schreiben
        do {
            switch result {
            case .success:
                if try await !jobs.complete(job.id, owner: owner) {
                    logger.warning("Abschluss abgelehnt (Lease nicht mehr gültig)", metadata: ["job": "\(job.id)"])
                }
            case .failure(let error):
                // Ein `PermanentJobError` ist ein endgültiges Ergebnis des Handlers (wie Erfolg) und wird auch im Shutdown verbucht;
                // nur ein unklarer Fehler (Abbruch durch den Shutdown) gibt die Lease frei.
                if let permanent = error as? PermanentJobError {
                    _ = try await jobs.fail(job.id, owner: owner, code: permanent.code, retryAfterSeconds: 0, permanent: true)
                } else if isShuttingDown {
                    try await jobs.release(job.id, owner: owner)
                } else {
                    let delay = retryBackoffSeconds * (1 << min(max(job.attempts - 1, 0), 10))
                    let outcome = try await jobs.fail(job.id, owner: owner, code: "handler_error", retryAfterSeconds: delay)
                    logger.warning("Auftrag fehlgeschlagen", metadata: ["job": "\(job.id)", "kind": "\(job.kind)", "outcome": "\(outcome)"])
                }
            }
        } catch {
            // Datenbank weg: die Lease läuft ab, ein anderer Worker übernimmt (at-least-once, Handler sind idempotent).
            logger.error("Übergang konnte nicht gespeichert werden", metadata: ["job": "\(job.id)"])
        }
    }
}
