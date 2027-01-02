import Foundation
import Fluent
import SQLKit
import Vapor

// Card 46E0D83B: deadlines and reminders, one building block for all modules. A module announces its records with `HubModule.reminderSources`;
// routes and tools call `Reminders` with the sources the caller may see.

public enum ReminderKind: String, Sendable, CaseIterable, Codable {
    /// A plain reminder has a day to be reminded and no deadline; every other kind has a fixed deadline.
    case reminder, payment, cancellation, objection, deadline
}

public struct ReminderStep: Codable, Sendable, Equatable {
    public let label: String, value: String
    public init(_ label: String, _ value: String) { self.label = label; self.value = value }
}

/// Where a recognised deadline was found and how it was calculated.
public struct ReminderEvidence: Codable, Sendable, Equatable {
    public var excerpt: String?
    public var offset: Int?
    public var page: Int?
    public var steps: [ReminderStep]
    public init(excerpt: String? = nil, offset: Int? = nil, page: Int? = nil, steps: [ReminderStep]) {
        self.excerpt = excerpt; self.offset = offset; self.page = page; self.steps = steps
    }
}

/// A deadline a module recognised in one of its records. Only ever shown as a suggestion.
public struct DetectedDeadline: Sendable {
    public let recordID: UUID
    public let kind: ReminderKind
    public let deadline: String
    public let evidence: ReminderEvidence
    public init(recordID: UUID, kind: ReminderKind, deadline: String, evidence: ReminderEvidence) {
        self.recordID = recordID; self.kind = kind; self.deadline = deadline; self.evidence = evidence
    }
}

public struct ReminderRecord: Sendable {
    public let title: String
    public let detail: String?
    public init(title: String, detail: String? = nil) { self.title = title; self.detail = detail }
}

/// One kind of record that reminders can belong to, announced by its module.
public struct ReminderSource: Sendable {
    public let type: String
    public let readPermission: String
    public let writePermission: String
    /// The records among `ids` that exist in the tenant and are not deleted.
    public let records: @Sendable (_ tenant: UUID, _ ids: [UUID], _ db: any SQLDatabase) async throws -> [UUID: ReminderRecord]
    /// Deadlines recognised in one record (or in all, `record == nil`) as of `today` (yyyy-MM-dd).
    public let deadlines: @Sendable (_ tenant: UUID, _ record: UUID?, _ today: String, _ db: any SQLDatabase) async throws -> [DetectedDeadline]

    public init(type: String, readPermission: String, writePermission: String,
                records: @escaping @Sendable (UUID, [UUID], any SQLDatabase) async throws -> [UUID: ReminderRecord],
                deadlines: @escaping @Sendable (UUID, UUID?, String, any SQLDatabase) async throws -> [DetectedDeadline]) {
        self.type = type; self.readPermission = readPermission; self.writePermission = writePermission; self.records = records; self.deadlines = deadlines
    }
}

public struct ReminderItem: Content, Sendable {
    public let id: UUID
    public let record_type: String
    public let record_id: UUID
    public let record_title: String
    public let record_detail: String?
    public let kind: String
    public let title: String
    public let deadline_on: String?
    public let remind_on: String
    /// The day the list is ordered by: the deadline, for a plain reminder its reminder day.
    public let date: String
    /// `overdue`, `soon` (within 14 days) or `later`.
    public let group: String
    public let done_at: String?
    public let rev: Int
    public let evidence: ReminderEvidence?
}

public struct ReminderSuggestion: Content, Sendable {
    public let key: String
    public let record_type: String
    public let record_id: UUID
    public let record_title: String
    public let record_detail: String?
    public let kind: String
    public let title: String
    public let deadline_on: String?
    public let remind_on: String
    /// `document` (recognised in the record) or `ai` (proposed by an assistant).
    public let source: String
    public let evidence: ReminderEvidence
}

public struct ReminderList: Content, Sendable { public let items: [ReminderItem]; public let has_more: Bool }
public struct ReminderSuggestionList: Content, Sendable { public let items: [ReminderSuggestion]; public let has_more: Bool }

public struct ReminderDraft: Sendable {
    public var recordType: String, recordID: UUID, kind: String, title: String, deadline: String?, remind: String?
    public init(recordType: String, recordID: UUID, kind: String, title: String, deadline: String?, remind: String?) {
        self.recordType = recordType; self.recordID = recordID; self.kind = kind; self.title = title; self.deadline = deadline; self.remind = remind
    }
}

public struct ReminderActor: Sendable {
    public let tenant: UUID, user: UUID, requestID: String
    public init(tenant: UUID, user: UUID, requestID: String) { self.tenant = tenant; self.user = user; self.requestID = requestID }
}

/// A calendar day as `yyyy-MM-dd` (Gregorian, no time zone).
public enum ReminderDay {
    private static var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }
    public static func date(_ s: String) -> Date? {
        let parts = s.split(separator: "-", omittingEmptySubsequences: false)
        guard s.count == 10, parts.count == 3, let y = Int(parts[0]), let m = Int(parts[1]), let d = Int(parts[2]), y >= 1900, y <= 9999,
              let date = calendar.date(from: DateComponents(year: y, month: m, day: d)), text(date) == s else { return nil }
        return date
    }
    public static func text(_ date: Date) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year!, c.month!, c.day!)
    }
    public static func isLastOfMonth(_ date: Date) -> Bool { calendar.component(.month, from: adding(days: 1, to: date)) != calendar.component(.month, from: date) }
    public static func adding(days: Int = 0, months: Int = 0, to date: Date) -> Date {
        calendar.date(byAdding: DateComponents(month: months, day: days), to: date)!
    }
    /// `02.04.2027`, for texts shown to people.
    public static func german(_ date: Date) -> String {
        text(date).split(separator: "-").reversed().joined(separator: ".")
    }
    public static func checked(_ s: String, _ field: String) throws -> String {
        guard date(s) != nil else { throw HubError.invalid(field, "invalid") }
        return s
    }
}

public enum Reminders {
    static let maxItems = 1_000, maxProposalsPerRecord = 20, soonDays = 14, leadDays = 14

    private static func title(_ raw: String) throws -> String {
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines).precomposedStringWithCanonicalMapping
        guard !t.isEmpty, t.count <= 300, !t.unicodeScalars.contains(where: { $0.value < 32 && $0 != "\n" }) else { throw HubError.invalid("title", "invalid") }
        return t
    }

    private static func today(_ s: String?, on db: any SQLDatabase) async throws -> String {
        if let s { return try ReminderDay.checked(s, "today") }
        guard let r = try await db.raw("SELECT current_date::text AS d").first() else { throw Abort(.internalServerError) }
        return try r.decode(column: "d", as: String.self)
    }

    private struct Row {
        let id: UUID, recordType: String, recordID: UUID, status: String, kind: String, title: String
        let deadline: String?, remind: String, key: String?, doneAt: Date?, rev: Int, evidence: ReminderEvidence?
        init(_ r: any SQLRow) throws {
            id = try r.decode(column: "id", as: UUID.self)
            recordType = try r.decode(column: "record_type", as: String.self)
            recordID = try r.decode(column: "record_id", as: UUID.self)
            status = try r.decode(column: "status", as: String.self)
            kind = try r.decode(column: "kind", as: String.self)
            title = try r.decode(column: "title", as: String.self)
            deadline = try r.decode(column: "deadline", as: String?.self)
            remind = try r.decode(column: "remind", as: String.self)
            key = try r.decode(column: "suggestion_key", as: String?.self)
            doneAt = try r.decode(column: "done_at", as: Date?.self)
            rev = Int(try r.decode(column: "rev", as: Int32.self))
            evidence = try r.decode(column: "evidence", as: String?.self).flatMap { try? JSONDecoder().decode(ReminderEvidence.self, from: Data($0.utf8)) }
        }
    }

    private static let columns: SQLQueryString =
        "id, record_type, record_id, status, kind, title, deadline_on::text AS deadline, remind_on::text AS remind, suggestion_key, done_at, rev, evidence::text AS evidence"

    private static func item(_ row: Row, _ record: ReminderRecord, today: String) -> ReminderItem {
        let date = row.deadline ?? row.remind
        let soon = ReminderDay.date(today).map { ReminderDay.text(ReminderDay.adding(days: soonDays, to: $0)) } ?? today
        return ReminderItem(id: row.id, record_type: row.recordType, record_id: row.recordID, record_title: record.title, record_detail: record.detail,
                            kind: row.kind, title: row.title, deadline_on: row.deadline, remind_on: row.remind, date: date,
                            group: date < today ? "overdue" : date <= soon ? "soon" : "later",
                            done_at: row.doneAt.map { $0.ISO8601Format() }, rev: row.rev, evidence: row.evidence)
    }

    private static func records(_ sources: [ReminderSource], _ ids: [String: Set<UUID>], tenant: UUID, on db: any SQLDatabase) async throws -> [String: [UUID: ReminderRecord]] {
        var out: [String: [UUID: ReminderRecord]] = [:]
        for source in sources {
            guard let wanted = ids[source.type], !wanted.isEmpty else { continue }
            out[source.type] = try await source.records(tenant, Array(wanted), db)
        }
        return out
    }

    /// The record must exist in the tenant and not be deleted, otherwise 404 (no hint whether it exists elsewhere).
    private static func requireRecord(_ source: ReminderSource, _ id: UUID, tenant: UUID, on db: any SQLDatabase) async throws -> ReminderRecord {
        guard let record = try await source.records(tenant, [id], db)[id] else { throw HubError(.notFound, "not_found") }
        return record
    }

    private static func audit(_ action: String, _ id: UUID, _ actor: ReminderActor, on db: any SQLDatabase) async throws {
        try await AuditLog.record(AuditEvent(action: action, actor: actor.user, tenant: actor.tenant, subjectType: "reminder", subjectID: id.uuidString,
                                             requestID: actor.requestID), on: db)
    }

    // MARK: Read

    /// Open (or done) reminders of the records the caller may see, by date.
    public static func list(tenant: UUID, sources: [ReminderSource], recordType: String? = nil, recordID: UUID? = nil, done: Bool = false, today day: String? = nil,
                            on db: any Database) async throws -> ReminderList {
        let s = try sql(db)
        let today = try await today(day, on: s)
        let types = sources.map(\.type).filter { recordType == nil || $0 == recordType }
        guard !types.isEmpty else { return ReminderList(items: [], has_more: false) }
        let rows = try await s.raw("""
            SELECT \(columns) FROM reminders WHERE tenant_id = \(bind: tenant) AND status = \(bind: done ? "done" : "open") AND record_type = ANY(\(bind: types)::text[])
              AND (\(bind: recordID)::uuid IS NULL OR record_id = \(bind: recordID)::uuid)
            ORDER BY COALESCE(deadline_on, remind_on), created_at, id LIMIT \(bind: maxItems + 1)
            """).all().map(Row.init)
        let found = try await records(sources, Dictionary(grouping: rows, by: \.recordType).mapValues { Set($0.map(\.recordID)) }, tenant: tenant, on: s)
        let items = rows.prefix(maxItems).compactMap { row in found[row.recordType]?[row.recordID].map { item(row, $0, today: today) } }
        return ReminderList(items: items, has_more: rows.count > maxItems)
    }

    /// Recognised deadlines nobody has decided on and open proposals of assistants. Nothing here is stored as a reminder.
    public static func suggestions(tenant: UUID, sources: [ReminderSource], recordType: String? = nil, recordID: UUID? = nil, today day: String? = nil,
                                   on db: any Database) async throws -> ReminderSuggestionList {
        let s = try sql(db)
        let today = try await today(day, on: s)
        var wanted = sources.filter { recordType == nil || $0.type == recordType }
        if let recordID, recordType != nil, let source = wanted.first { _ = try await requireRecord(source, recordID, tenant: tenant, on: s) }
        if recordID != nil, recordType == nil { wanted = [] }
        var out: [ReminderSuggestion] = []
        for source in wanted {
            let decided = Set(try await s.raw("""
                SELECT record_id::text || ' ' || suggestion_key AS k FROM reminders WHERE tenant_id = \(bind: tenant) AND record_type = \(bind: source.type)
                  AND suggestion_key IS NOT NULL AND (\(bind: recordID)::uuid IS NULL OR record_id = \(bind: recordID)::uuid)
                """).all().map { try $0.decode(column: "k", as: String.self) })
            let detected = try await source.deadlines(tenant, recordID, today, s).filter { !decided.contains("\($0.recordID.uuidString.lowercased()) \(key($0))") }
            let proposals = try await s.raw("""
                SELECT \(columns) FROM reminders WHERE tenant_id = \(bind: tenant) AND record_type = \(bind: source.type) AND status = 'proposed'
                  AND (\(bind: recordID)::uuid IS NULL OR record_id = \(bind: recordID)::uuid) ORDER BY created_at, id LIMIT \(bind: maxItems)
                """).all().map(Row.init)
            let found = try await source.records(tenant, Array(Set(detected.map(\.recordID) + proposals.map(\.recordID))), s)
            out += detected.compactMap { d in found[d.recordID].map { suggestion(d, source.type, $0, today: today) } }
            out += proposals.compactMap { p in
                found[p.recordID].map { record in
                    ReminderSuggestion(key: p.key ?? "", record_type: source.type, record_id: p.recordID, record_title: record.title, record_detail: record.detail,
                                       kind: p.kind, title: p.title, deadline_on: p.deadline, remind_on: p.remind, source: "ai", evidence: p.evidence ?? ReminderEvidence(steps: []))
                }
            }
        }
        out.sort { ($0.deadline_on ?? $0.remind_on, $0.record_id.uuidString, $0.key) < ($1.deadline_on ?? $1.remind_on, $1.record_id.uuidString, $1.key) }
        return ReminderSuggestionList(items: Array(out.prefix(maxItems)), has_more: out.count > maxItems)
    }

    private static func key(_ d: DetectedDeadline) -> String { "\(d.kind.rawValue):\(d.deadline)" }

    /// Two weeks before the deadline, never in the past.
    private static func defaultReminder(_ deadline: String, today: String) -> String {
        guard let date = ReminderDay.date(deadline) else { return deadline }
        return max(today, ReminderDay.text(ReminderDay.adding(days: -leadDays, to: date)))
    }

    private static func suggestion(_ d: DetectedDeadline, _ type: String, _ record: ReminderRecord, today: String) -> ReminderSuggestion {
        ReminderSuggestion(key: key(d), record_type: type, record_id: d.recordID, record_title: record.title, record_detail: record.detail, kind: d.kind.rawValue,
                           title: record.title, deadline_on: d.deadline, remind_on: defaultReminder(d.deadline, today: today), source: "document", evidence: d.evidence)
    }

    // MARK: Write

    private static func checked(_ draft: ReminderDraft) throws -> (kind: ReminderKind, title: String, deadline: String?, remind: String) {
        guard let kind = ReminderKind(rawValue: draft.kind) else { throw HubError.invalid("kind", "invalid") }
        let title = try title(draft.title)
        let deadline = try draft.deadline.map { try ReminderDay.checked($0, "deadline_on") }
        let remind = try draft.remind.map { try ReminderDay.checked($0, "remind_on") }
        if kind == .reminder, deadline != nil { throw HubError.invalid("deadline_on", "not_allowed") }
        if kind != .reminder, deadline == nil { throw HubError.invalid("deadline_on", "required") }
        guard let day = remind ?? deadline else { throw HubError.invalid("remind_on", "required") }
        return (kind, title, deadline, day)
    }

    public static func create(_ draft: ReminderDraft, source: ReminderSource, actor: ReminderActor, on db: any Database) async throws -> ReminderItem {
        let c = try checked(draft)
        return try await transaction(db) { s in
            let record = try await requireRecord(source, draft.recordID, tenant: actor.tenant, on: s)
            guard let r = try await s.raw("""
                INSERT INTO reminders (tenant_id, record_type, record_id, status, kind, title, deadline_on, remind_on, created_by)
                VALUES (\(bind: actor.tenant), \(bind: source.type), \(bind: draft.recordID), 'open', \(bind: c.kind.rawValue), \(bind: c.title),
                        \(bind: c.deadline)::text::date, \(bind: c.remind)::text::date, \(bind: actor.user)) RETURNING \(columns)
                """).first() else { throw Abort(.internalServerError) }
            let row = try Row(r)
            try await audit("reminder.created", row.id, actor, on: s)
            return item(row, record, today: try await today(nil, on: s))
        }
    }

    /// An assistant's proposal. It waits for a person and is kept once for the same record, kind, day and title. `reason` is shown with it.
    public static func propose(_ draft: ReminderDraft, reason: String, source: ReminderSource, actor: ReminderActor, on db: any Database) async throws -> ReminderSuggestion {
        let c = try checked(draft)
        let reason = reason.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !reason.isEmpty, reason.count <= 500 else { throw HubError.invalid("reason", "invalid") }
        return try await transaction(db) { s in
            let record = try await requireRecord(source, draft.recordID, tenant: actor.tenant, on: s)
            try await s.raw("SELECT pg_advisory_xact_lock(hashtextextended(\(bind: "reminder-proposal:" + draft.recordID.uuidString), 0))").run()
            let existing = try await s.raw("""
                SELECT \(columns) FROM reminders WHERE tenant_id = \(bind: actor.tenant) AND record_type = \(bind: source.type) AND record_id = \(bind: draft.recordID)
                  AND status = 'proposed' ORDER BY created_at, id
                """).all().map(Row.init)
            var row = existing.first { $0.kind == c.kind.rawValue && $0.title == c.title && $0.deadline == c.deadline && (c.deadline != nil || $0.remind == c.remind) }
            if row == nil {
                guard existing.count < maxProposalsPerRecord else { throw HubError.invalid("document_id", "too_many") }
                let evidence = ReminderEvidence(steps: [ReminderStep("Begründung", reason)])
                let json = String(decoding: try JSONEncoder().encode(evidence), as: UTF8.self)
                guard let r = try await s.raw("""
                    INSERT INTO reminders (tenant_id, record_type, record_id, status, kind, title, deadline_on, remind_on, suggestion_key, evidence, created_by)
                    VALUES (\(bind: actor.tenant), \(bind: source.type), \(bind: draft.recordID), 'proposed', \(bind: c.kind.rawValue), \(bind: c.title),
                            \(bind: c.deadline)::text::date, \(bind: c.remind)::text::date, 'proposal:' || gen_random_uuid()::text, \(bind: json)::jsonb, \(bind: actor.user))
                    RETURNING \(columns)
                    """).first() else { throw Abort(.internalServerError) }
                row = try Row(r)
                try await audit("reminder.proposed", row!.id, actor, on: s)
            }
            let p = row!
            return ReminderSuggestion(key: p.key ?? "", record_type: source.type, record_id: p.recordID, record_title: record.title, record_detail: record.detail,
                                      kind: p.kind, title: p.title, deadline_on: p.deadline, remind_on: p.remind, source: "ai", evidence: p.evidence ?? ReminderEvidence(steps: []))
        }
    }

    /// A person takes a suggestion over or drops it. A recognised deadline is computed again here, so a client cannot invent one.
    public static func decide(key wanted: String, recordID: UUID, accept: Bool, remind: String?, source: ReminderSource, actor: ReminderActor, today day: String?,
                              on db: any Database) async throws -> ReminderItem {
        let remind = try remind.map { try ReminderDay.checked($0, "remind_on") }
        let status = accept ? "open" : "dismissed"
        return try await transaction(db) { s in
            let today = try await today(day, on: s)
            let record = try await requireRecord(source, recordID, tenant: actor.tenant, on: s)
            var row = try await s.raw("""
                UPDATE reminders SET status = \(bind: status), remind_on = COALESCE(\(bind: remind)::text::date, remind_on), rev = rev + 1, updated_at = now()
                WHERE tenant_id = \(bind: actor.tenant) AND record_type = \(bind: source.type) AND record_id = \(bind: recordID) AND suggestion_key = \(bind: wanted)
                  AND status = 'proposed' RETURNING \(columns)
                """).first()
            if row == nil, let d = try await source.deadlines(actor.tenant, recordID, today, s).first(where: { key($0) == wanted }) {
                let json = String(decoding: try JSONEncoder().encode(d.evidence), as: UTF8.self)
                row = try await s.raw("""
                    INSERT INTO reminders (tenant_id, record_type, record_id, status, kind, title, deadline_on, remind_on, suggestion_key, evidence, created_by)
                    VALUES (\(bind: actor.tenant), \(bind: source.type), \(bind: recordID), \(bind: status), \(bind: d.kind.rawValue), \(bind: String(record.title.prefix(300))),
                            \(bind: d.deadline)::text::date, \(bind: remind ?? defaultReminder(d.deadline, today: today))::text::date, \(bind: wanted), \(bind: json)::jsonb, \(bind: actor.user))
                    ON CONFLICT (tenant_id, record_type, record_id, suggestion_key) DO NOTHING RETURNING \(columns)
                    """).first()
            }
            guard let row else { throw HubError(.notFound, "not_found") }
            let out = try Row(row)
            try await audit(accept ? "reminder.accepted" : "reminder.dismissed", out.id, actor, on: s)
            return item(out, record, today: today)
        }
    }

    /// Locks a reminder of one of the sources; anything else is 404.
    private static func locked(_ id: UUID, sources: [ReminderSource], tenant: UUID, on s: any SQLDatabase) async throws -> (Row, ReminderSource, ReminderRecord) {
        guard let r = try await s.raw("SELECT \(columns) FROM reminders WHERE tenant_id = \(bind: tenant) AND id = \(bind: id) FOR UPDATE").first() else {
            throw HubError(.notFound, "not_found")
        }
        let row = try Row(r)
        guard let source = sources.first(where: { $0.type == row.recordType }) else { throw HubError(.notFound, "not_found") }
        return (row, source, try await requireRecord(source, row.recordID, tenant: tenant, on: s))
    }

    /// Reminds on another day and/or ticks off. The deadline cannot be changed.
    public static func update(_ id: UUID, remind: String?, done: Bool?, rev: Int?, sources: [ReminderSource], mayWrite: @Sendable (ReminderSource) -> Bool,
                              actor: ReminderActor, on db: any Database) async throws -> ReminderItem {
        let remind = try remind.map { try ReminderDay.checked($0, "remind_on") }
        guard remind != nil || done != nil else { throw HubError.invalid("remind_on", "nothing_to_change") }
        return try await transaction(db) { s in
            let (row, source, record) = try await locked(id, sources: sources, tenant: actor.tenant, on: s)
            guard mayWrite(source) else { throw HubError(.forbidden, "forbidden") }
            guard row.status == "open" || row.status == "done" else { throw HubError(.notFound, "not_found") }
            if let rev, rev != row.rev { throw HubError(.preconditionFailed, "precondition_failed") }
            let status = done.map { $0 ? "done" : "open" } ?? row.status
            guard let r = try await s.raw("""
                UPDATE reminders SET remind_on = COALESCE(\(bind: remind)::text::date, remind_on), status = \(bind: status),
                  done_at = CASE WHEN \(bind: status) = 'done' THEN COALESCE(done_at, now()) END,
                  done_by = CASE WHEN \(bind: status) = 'done' THEN COALESCE(done_by, \(bind: actor.user)) END,
                  rev = rev + 1, updated_at = now()
                WHERE tenant_id = \(bind: actor.tenant) AND id = \(bind: id) RETURNING \(columns)
                """).first() else { throw Abort(.internalServerError) }
            try await audit("reminder.updated", id, actor, on: s)
            return item(try Row(r), record, today: try await today(nil, on: s))
        }
    }

    /// Removes a reminder. One that came from a suggestion becomes that suggestion again (undo).
    public static func delete(_ id: UUID, sources: [ReminderSource], mayWrite: @Sendable (ReminderSource) -> Bool, actor: ReminderActor, on db: any Database) async throws {
        try await transaction(db) { s in
            let (row, source, _) = try await locked(id, sources: sources, tenant: actor.tenant, on: s)
            guard mayWrite(source) else { throw HubError(.forbidden, "forbidden") }
            if row.key?.hasPrefix("proposal:") == true, row.status != "proposed" {
                try await s.raw("""
                    UPDATE reminders SET status = 'proposed', done_at = NULL, done_by = NULL, rev = rev + 1, updated_at = now()
                    WHERE tenant_id = \(bind: actor.tenant) AND id = \(bind: id)
                    """).run()
            } else {
                try await s.raw("DELETE FROM reminders WHERE tenant_id = \(bind: actor.tenant) AND id = \(bind: id)").run()
            }
            try await audit("reminder.deleted", id, actor, on: s)
        }
    }

    private static func transaction<T: Sendable>(_ db: any Database, _ body: @escaping @Sendable (any SQLDatabase) async throws -> T) async throws -> T {
        try await db.transaction { tx in try await body(try sql(tx)) }
    }
}
