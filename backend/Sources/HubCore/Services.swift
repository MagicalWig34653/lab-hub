import Vapor
import Fluent
import SQLKit

/// Schlüsselraum eines Zählers: `space` (Modulschlüssel oder Zweck) und `name` (z. B. Jahr). Rohschlüssel `space:name`.
public struct CounterKey: Sendable, Equatable, Hashable {
    public let space: String
    public let name: String
    public init(space: String, name: String) {
        precondition(!space.isEmpty && !space.contains(":"), "invalid counter space")
        self.space = space; self.name = name
    }
    public var rawValue: String { "\(space):\(name)" }
}

/// Ereignis einer Anhebung per `ensureAtLeast` (nur Zählerdaten, keine Nutzdaten).
public struct CounterAuditEvent: Sendable, Equatable {
    public let tenant: UUID
    public let key: String
    public let previous: Int64?
    public let new: Int64
    public let reason: String
}

/// Schnittstelle für das Audit-Log (Tabelle `audit_log` entsteht mit WP-K1). Der Hook läuft auf derselben
/// Datenbank/Transaktion wie die Anhebung, damit Zähler und Audit-Eintrag gemeinsam committen oder zurückrollen.
public protocol CounterAuditHook: Sendable {
    func counterRaised(_ event: CounterAuditEvent, on db: any SQLDatabase) async throws
}

/// Zähler: ein Statement, atomar durch die Zeilensperre des Upserts. Rückgabe ist die vergebene Nummer (ab 1).
/// Mit `on:` läuft die Vergabe in einer fremden Transaktion; Rollback setzt den Zählerstand zurück.
public struct CounterService: Sendable {
    package let db: any SQLDatabase
    package let auditHook: (any CounterAuditHook)?
    public init(_ db: any SQLDatabase, auditHook: (any CounterAuditHook)? = nil) { self.db = db; self.auditHook = auditHook }

    public func next(tenant: UUID, key: String) async throws -> Int64 {
        try await next(tenant: tenant, key: key, on: db)
    }

    public func next(tenant: UUID, key: CounterKey, on tx: (any SQLDatabase)? = nil) async throws -> Int64 {
        try await next(tenant: tenant, key: key.rawValue, on: tx ?? db)
    }

    /// Hebt den Zähler auf mindestens `value` an (nie ab), z. B. nach Importen. Rückgabe: Stand danach.
    /// Bei tatsächlicher Änderung wird der Audit-Hook (falls gesetzt) auf derselben Verbindung aufgerufen.
    @discardableResult
    public func ensureAtLeast(tenant: UUID, key: CounterKey, value: Int64, reason: String = "ensureAtLeast",
                              on tx: (any SQLDatabase)? = nil) async throws -> Int64 {
        let db = tx ?? self.db
        let rawKey = key.rawValue
        let inserted = try await db.raw("""
            INSERT INTO counters (tenant_id, key, value) VALUES (\(bind: tenant), \(bind: rawKey), \(bind: value))
            ON CONFLICT (tenant_id, key) DO NOTHING RETURNING value
            """).first()
        var previous: Int64? = nil
        var result = value
        if inserted == nil {
            // Row exists: lock it, return old and new value in one statement.
            guard let row = try await db.raw("""
                UPDATE counters c SET value = GREATEST(c.value, \(bind: value))
                FROM (SELECT value FROM counters WHERE tenant_id = \(bind: tenant) AND key = \(bind: rawKey) FOR UPDATE) old
                WHERE c.tenant_id = \(bind: tenant) AND c.key = \(bind: rawKey)
                RETURNING old.value AS previous, c.value AS value
                """).first() else { throw Abort(.internalServerError) }
            previous = try row.decode(column: "previous", as: Int64.self)
            result = try row.decode(column: "value", as: Int64.self)
        }
        if previous != result, let auditHook {
            try await auditHook.counterRaised(
                CounterAuditEvent(tenant: tenant, key: rawKey, previous: previous, new: result, reason: reason), on: db)
        }
        return result
    }

    public func next(tenant: UUID, key: String, on tx: any SQLDatabase) async throws -> Int64 {
        let row = try await tx.raw("""
            INSERT INTO counters (tenant_id, key, value) VALUES (\(bind: tenant), \(bind: key), 1)
            ON CONFLICT (tenant_id, key) DO UPDATE SET value = counters.value + 1 RETURNING value
            """).first()
        guard let row else { throw Abort(.internalServerError) }
        return try row.decode(column: "value", as: Int64.self)
    }
}

public struct StoredResponse: Sendable, Equatable {
    public let status: Int; public let body: String
    package init(status: Int, body: String) { self.status = status; self.body = body }
}

public enum IdempotencyError: Error, Equatable { case keyReusedWithDifferentRequest, inProgress }

/// Idempotency-Key: gleicher Schlüssel + gleicher Request-Hash liefert die gespeicherte Antwort, ohne `work` erneut auszuführen.
/// WP-H12 (Codex-Befund 7): Fachänderung, Schlüssel und `done` liegen in einer Transaktion. Eine committete Zeile ohne `done` (`in_progress`) stammt aus
/// einer älteren Instanz und ist eine Lease (`locked_at`, DB-Zeit): Läuft sie über `leaseSeconds` hinaus, übernimmt die nächste Wiederholung mit gleichem
/// Hash atomar (`UPDATE ... RETURNING`, genau ein Gewinner). Alte Keys räumt `purgeExpired` ab (gelegentlich nebenbei beim Anlegen).
public struct IdempotencyService: Sendable {
    public static let header = "Idempotency-Key"
    package let db: any SQLDatabase
    let leaseSeconds: Int
    public static let defaultLeaseSeconds = 300
    public static let defaultRetentionSeconds = 7 * 86400
    public init(_ db: any SQLDatabase, leaseSeconds: Int = IdempotencyService.defaultLeaseSeconds) { self.db = db; self.leaseSeconds = max(1, leaseSeconds) }

    /// Gespeicherte Antwort, Übernahme einer abgelaufenen Lease (`nil`) oder Fehler.
    private func replayOrTakeover(tenant: UUID, key: String, requestHash: String) async throws -> StoredResponse? {
        guard let row = try await db.raw("""
            SELECT request_hash, state, response_status, response_body FROM idempotency_keys
            WHERE tenant_id = \(bind: tenant) AND key = \(bind: key)
            """).first() else { throw IdempotencyError.inProgress }   // zwischenzeitlich gelöscht (Fehlerpfad des Gewinners): Client wiederholt
        if try row.decode(column: "request_hash", as: String.self) != requestHash { throw IdempotencyError.keyReusedWithDifferentRequest }
        if try row.decode(column: "state", as: String.self) == "done" {
            return StoredResponse(status: try row.decode(column: "response_status", as: Int.self), body: try row.decode(column: "response_body", as: String.self))
        }
        let taken = try await db.raw("""
            UPDATE idempotency_keys SET locked_at = now()
            WHERE tenant_id = \(bind: tenant) AND key = \(bind: key) AND request_hash = \(bind: requestHash) AND state <> 'done'
              AND locked_at < now() - make_interval(secs => \(bind: leaseSeconds)) RETURNING key
            """).all()
        if taken.isEmpty { throw IdempotencyError.inProgress }
        return nil
    }

    /// `work` läuft in einer Transaktion zusammen mit dem Schreiben von Key und `done`: Absturz oder Fehler rollt alles zurück
    /// (kein Takeover nötig). Ein paralleler Aufruf wartet auf dem Unique-Index bis zum Commit und liefert dann die gespeicherte Antwort.
    public func executeAtomic(tenant: UUID, key: String, requestHash: String,
                              work: @escaping @Sendable (any SQLDatabase) async throws -> StoredResponse) async throws -> StoredResponse {
        guard let database = db as? any Database else { throw Abort(.internalServerError) }
        if Int.random(in: 0..<50) == 0 { _ = try? await purgeExpired() }   // Aufräumen nebenbei, vor der Transaktion, nie korrektheitsrelevant
        let replay: StoredResponse? = try await database.transaction { tx in
            let s = try sql(tx)
            let inserted = try await s.raw("""
                INSERT INTO idempotency_keys (tenant_id, key, request_hash) VALUES (\(bind: tenant), \(bind: key), \(bind: requestHash))
                ON CONFLICT DO NOTHING RETURNING key
                """).all()
            if inserted.isEmpty { return nil }
            let result = try await work(s)
            try await s.raw("""
                UPDATE idempotency_keys SET state = 'done', response_status = \(bind: result.status), response_body = \(bind: result.body)
                WHERE tenant_id = \(bind: tenant) AND key = \(bind: key)
                """).run()
            return result
        }
        if let replay { return replay }
        // Zeile existierte schon (committed): Wiederholung oder abgelaufene nicht-atomare Zeile aus der Zeit vor WP-H12
        if let stored = try await replayOrTakeover(tenant: tenant, key: key, requestHash: requestHash) { return stored }
        return try await executeAtomic(tenant: tenant, key: key, requestHash: requestHash, work: work, afterTakeover: true)
    }

    private func executeAtomic(tenant: UUID, key: String, requestHash: String, work: @escaping @Sendable (any SQLDatabase) async throws -> StoredResponse,
                               afterTakeover: Bool) async throws -> StoredResponse {
        guard let database = db as? any Database else { throw Abort(.internalServerError) }
        return try await database.transaction { tx in
            let s = try sql(tx)
            let result = try await work(s)
            try await s.raw("""
                UPDATE idempotency_keys SET state = 'done', response_status = \(bind: result.status), response_body = \(bind: result.body)
                WHERE tenant_id = \(bind: tenant) AND key = \(bind: key)
                """).run()
            return result
        }
    }

    /// Creates something for a request with an optional `Idempotency-Key`. Without the header `work` just runs in one transaction. With it the answer is stored
    /// together with the change: the same request under the same key gets that answer again, on any instance, and a failure takes the key back too.
    public static func create(_ req: Request, tenant: UUID, status: HTTPStatus = .created, work: @escaping @Sendable (any SQLDatabase) async throws -> String) async throws -> Response {
        let stored: StoredResponse
        if let key = req.headers.first(name: header) {
            guard !key.isEmpty, key.count <= 255 else { throw HubError(.badRequest, "idempotency_key_required") }
            var hash = SHA256()
            hash.update(data: Data("\(req.method.rawValue) \(req.url.path)?\(req.url.query ?? "")\n".utf8))
            if let body = req.body.data { hash.update(data: Data(buffer: body)) }
            stored = try await IdempotencyService(try sql(req.db)).executeAtomic(tenant: tenant, key: key, requestHash: hash.finalize().hexString) { s in
                StoredResponse(status: Int(status.code), body: try await work(s))
            }
        } else {
            stored = StoredResponse(status: Int(status.code), body: try await inTransaction(req.db, work))
        }
        var headers = HTTPHeaders()
        headers.contentType = .json
        return Response(status: HTTPStatus(statusCode: stored.status), headers: headers, body: .init(string: stored.body))
    }

    /// Löscht Keys, die älter als `retentionSeconds` sind (erledigte und dauerhaft hängende), höchstens `limit` je Aufruf. Rückgabe: Anzahl.
    @discardableResult
    public func purgeExpired(retentionSeconds: Int = IdempotencyService.defaultRetentionSeconds, limit: Int = 500) async throws -> Int {
        try await db.raw("""
            DELETE FROM idempotency_keys WHERE (tenant_id, key) IN (
              SELECT tenant_id, key FROM idempotency_keys WHERE created_at < now() - make_interval(secs => \(bind: retentionSeconds)) LIMIT \(bind: limit))
            RETURNING key
            """).all().count
    }
}

public struct ClaimedJob: Sendable {
    public let id: UUID
    public let kind: String
    public let payload: String
    /// Versuche inklusive dieses Abholens (1 beim ersten Mal).
    public let attempts: Int
}

/// Ergebnis von `JobService.fail`.
public enum JobFailOutcome: Sendable, Equatable { case retry, failedPermanent, notOwner }

/// Datenbank-Jobs mit Lease: `FOR UPDATE SKIP LOCKED`, Zeiten von der Datenbank (nie die Instanzuhr).
/// Zustände: `queued`, `running`, `done`, `failed_permanent` (Quarantäne nach `maxAttempts` Versuchen, WP-O1, ADR 0006).
/// Jeder Übergang ist idempotent: nur der Besitzer wirkt, jede Wiederholung ist ohne Effekt.
public struct JobService: Sendable {
    package let db: any SQLDatabase
    public let maxAttempts: Int
    public init(_ db: any SQLDatabase, maxAttempts: Int = 3) { self.db = db; self.maxAttempts = maxAttempts }

    /// `priority`: höhere Zahl zuerst (manuelle Uploads vor Massenimport), bei Gleichstand `run_at`, dann Anlage.
    @discardableResult
    public func enqueue(kind: String, payload: String = "{}", priority: Int = 0) async throws -> UUID {
        let id = UUID()
        try await db.raw("INSERT INTO jobs (id, kind, payload, priority) VALUES (\(bind: id), \(bind: kind), \(bind: payload), \(bind: priority))").run()
        return id
    }

    /// Holt den nächsten fälligen Job (optional nur bestimmter Arten). Ein Job, dessen Lease `maxAttempts`-mal ablief (Absturzschleife),
    /// wird nicht erneut vergeben, sondern `failed_permanent`.
    public func claim(owner: String, leaseSeconds: Int, kinds: [String]? = nil) async throws -> ClaimedJob? {
        try await db.raw("""
            UPDATE jobs SET state = 'failed_permanent', lease_owner = NULL, lease_until = NULL, finished_at = now(), last_error = 'lease_expired'
            WHERE state = 'running' AND lease_until < now() AND attempts >= \(bind: maxAttempts)
            """).run()
        let kindFilter: SQLQueryString = (kinds?.isEmpty ?? true) ? "TRUE" : "kind IN (\(binds: kinds ?? []))"
        guard let row = try await db.raw("""
            UPDATE jobs SET state = 'running', lease_owner = \(bind: owner),
              lease_until = now() + make_interval(secs => \(bind: leaseSeconds)), attempts = attempts + 1
            WHERE id = (SELECT id FROM jobs WHERE state IN ('queued', 'running') AND run_at <= now()
                        AND (lease_until IS NULL OR lease_until < now()) AND attempts < \(bind: maxAttempts) AND \(kindFilter)
                        ORDER BY priority DESC, run_at, created_at FOR UPDATE SKIP LOCKED LIMIT 1)
            RETURNING id, kind, payload, attempts
            """).first() else { return nil }
        return ClaimedJob(id: try row.decode(column: "id", as: UUID.self), kind: try row.decode(column: "kind", as: String.self),
                          payload: try row.decode(column: "payload", as: String.self), attempts: try row.decode(column: "attempts", as: Int.self))
    }

    /// Nur der aktuelle Besitzer kann abschließen oder verlängern.
    public func complete(_ id: UUID, owner: String) async throws -> Bool {
        try await db.raw("""
            UPDATE jobs SET state = 'done', finished_at = now(), lease_owner = NULL, lease_until = NULL
            WHERE id = \(bind: id) AND lease_owner = \(bind: owner) AND lease_until >= now() RETURNING id
            """).all().count == 1
    }

    public func renew(_ id: UUID, owner: String, leaseSeconds: Int) async throws -> Bool {
        try await db.raw("""
            UPDATE jobs SET lease_until = now() + make_interval(secs => \(bind: leaseSeconds))
            WHERE id = \(bind: id) AND lease_owner = \(bind: owner) AND lease_until >= now() RETURNING id
            """).all().count == 1
    }

    /// Gibt die Lease frei (Graceful Shutdown); der Job wird sofort wieder abholbar und der Versuch zählt nicht.
    public func release(_ id: UUID, owner: String) async throws {
        try await db.raw("""
            UPDATE jobs SET lease_owner = NULL, lease_until = NULL, state = 'queued', attempts = GREATEST(attempts - 1, 0)
            WHERE id = \(bind: id) AND lease_owner = \(bind: owner) AND state = 'running'
            """).run()
    }

    /// Meldet Misserfolg (nur Besitzer, auch bei abgelaufener Lease, solange niemand übernahm). Wiederholung nach `retryAfterSeconds`;
    /// nach `maxAttempts` Versuchen oder mit `permanent` Quarantäne (`failed_permanent`). `code` ist ein kurzer Fehlercode, keine Nutzdaten.
    public func fail(_ id: UUID, owner: String, code: String, retryAfterSeconds: Int, permanent: Bool = false) async throws -> JobFailOutcome {
        let safe = String(code.unicodeScalars.filter { $0.isASCII && ($0.properties.isAlphabetic || $0.properties.numericType != nil || "_.-".unicodeScalars.contains($0)) }.prefix(64))
        guard let row = try await db.raw("""
            UPDATE jobs SET lease_owner = NULL, lease_until = NULL, last_error = \(bind: safe.isEmpty ? "error" : safe),
              state = CASE WHEN \(bind: permanent) OR attempts >= \(bind: maxAttempts) THEN 'failed_permanent' ELSE 'queued' END,
              finished_at = CASE WHEN \(bind: permanent) OR attempts >= \(bind: maxAttempts) THEN now() ELSE NULL END,
              run_at = now() + make_interval(secs => \(bind: retryAfterSeconds))
            WHERE id = \(bind: id) AND lease_owner = \(bind: owner) AND state = 'running' RETURNING state
            """).first() else { return .notOwner }
        return try row.decode(column: "state", as: String.self) == "failed_permanent" ? .failedPermanent : .retry
    }
}
