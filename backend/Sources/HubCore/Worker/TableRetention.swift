import Fluent
import SQLKit

/// Card D7342E93: the one cleanup step for the helper tables of the core (`auth_challenges`, `sessions`, `rate_limit_events`, `jobs`). Every worker runs it,
/// whatever its job kinds are (`JobWorker.housekeeping`). Safe with any number of workers: times come from the database, a portion is locked with
/// `SKIP LOCKED`, and a second run finds nothing left to do.
package enum TableRetention {
    /// Rows per table and pass. Small, so that no pass holds locks for long.
    static let portion = 500
    /// How long a finished job that nothing refers to stays. Open question F-45: the period is a proposal until the owner confirms it.
    static let finishedJobDays = 30
    /// A request that passed the expiry check a moment ago may still be using its row.
    static let expiryGraceSeconds = 3600

    /// One portion per table. `true`: at least one table may have more.
    package static let step: Housekeeping = { s in
        var more = false
        for remove in [challenges, rateLimitEvents, sessions, jobs] {
            try Task.checkCancellation()
            if try await remove(s) >= portion { more = true }
        }
        return more
    }

    /// An expired challenge can no longer be redeemed, used or not.
    @Sendable static func challenges(_ s: any SQLDatabase) async throws -> Int {
        try await s.raw("""
            WITH old AS MATERIALIZED (SELECT id FROM auth_challenges WHERE expires_at < now() - make_interval(secs => \(bind: expiryGraceSeconds))
              LIMIT \(bind: portion) FOR UPDATE SKIP LOCKED)
            DELETE FROM auth_challenges c USING old WHERE c.id = old.id RETURNING c.id
            """).all().count
    }

    /// Events outside the longest window count for no limit. The table has no key; its rows are never updated, so `ctid` is stable.
    @Sendable static func rateLimitEvents(_ s: any SQLDatabase) async throws -> Int {
        try await s.raw("""
            WITH old AS MATERIALIZED (SELECT ctid AS loc FROM rate_limit_events WHERE occurred_at < now() - make_interval(secs => \(bind: RateLimiter.longestWindowSeconds))
              LIMIT \(bind: portion) FOR UPDATE SKIP LOCKED)
            DELETE FROM rate_limit_events e USING old WHERE e.ctid = old.loc RETURNING 1 AS x
            """).all().count
    }

    /// Expired sessions, signed out or not. The latest one of each account stays: the user list shows from it when the account was last seen.
    @Sendable static func sessions(_ s: any SQLDatabase) async throws -> Int {
        try await s.raw("""
            WITH old AS MATERIALIZED (SELECT id FROM sessions o WHERE o.expires_at < now() - make_interval(secs => \(bind: expiryGraceSeconds))
                AND EXISTS (SELECT 1 FROM sessions n WHERE n.user_id = o.user_id AND (n.last_seen_at, n.id) > (o.last_seen_at, o.id))
              LIMIT \(bind: portion) FOR UPDATE OF o SKIP LOCKED)
            DELETE FROM sessions x USING old WHERE x.id = old.id RETURNING x.id
            """).all().count
    }

    /// Finished jobs that no other table refers to. `failed_permanent` stays.
    @Sendable static func jobs(_ s: any SQLDatabase) async throws -> Int {
        var unreferenced: SQLQueryString = "TRUE"
        for r in try await jobReferences(s) {
            unreferenced += " AND NOT EXISTS (SELECT 1 FROM \(ident: r.table) r WHERE r.\(ident: r.column) = j.id)"
        }
        return try await s.raw("""
            WITH old AS MATERIALIZED (SELECT j.id FROM jobs j WHERE j.state = 'done' AND j.finished_at < now() - make_interval(days => \(bind: finishedJobDays)::int) AND \(unreferenced)
              LIMIT \(bind: portion) FOR UPDATE OF j SKIP LOCKED)
            DELETE FROM jobs x USING old WHERE x.id = old.id RETURNING x.id
            """).all().count
    }

    struct JobReference: Equatable { let table: String; let column: String }

    /// Modules refer to jobs without a foreign key, always in a uuid column whose name ends in `job_id`. Read from the catalog: the core names no module, and a
    /// worker still running the previous version respects a table that came with the new one.
    static func jobReferences(_ s: any SQLDatabase) async throws -> [JobReference] {
        try await s.raw("""
            SELECT c.relname::text AS t, a.attname::text AS col FROM pg_attribute a JOIN pg_class c ON c.oid = a.attrelid
            WHERE c.relnamespace = current_schema()::regnamespace AND c.relkind IN ('r', 'p') AND a.attnum > 0 AND NOT a.attisdropped
              AND a.atttypid = 'uuid'::regtype AND a.attname ~ '(^|_)job_id$'
            ORDER BY 1, 2
            """).all().map { JobReference(table: try $0.decode(column: "t", as: String.self), column: try $0.decode(column: "col", as: String.self)) }
    }
}

/// Indexes for the cleanup step. Expand-only, no data is changed; older instances are not affected.
struct AddTableRetentionIndexes: AsyncMigration {
    let name = "033_table_retention"
    func prepare(on db: any Database) async throws {
        try await run(db, [
            "CREATE INDEX auth_challenges_expires ON auth_challenges (expires_at)",
            "CREATE INDEX rate_limit_events_occurred ON rate_limit_events (occurred_at)",
            "CREATE INDEX sessions_expires ON sessions (expires_at)",
            "CREATE INDEX sessions_last_seen ON sessions (user_id, last_seen_at, id)",
            "CREATE INDEX jobs_finished ON jobs (finished_at) WHERE state = 'done'"])
    }
    func revert(on db: any Database) async throws {
        try await run(db, ["DROP INDEX jobs_finished", "DROP INDEX sessions_last_seen", "DROP INDEX sessions_expires", "DROP INDEX rate_limit_events_occurred",
                           "DROP INDEX auth_challenges_expires"])
    }
}
