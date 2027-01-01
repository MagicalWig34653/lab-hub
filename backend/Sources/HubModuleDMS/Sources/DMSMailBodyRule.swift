import Foundation
import Fluent
import SQLKit
import HubCore

// Card 2769FC47: rules that decide for which mails the text becomes a PDF. Attachments and the whole mail do not depend on them.
//
// The rule looks at folders, flags, sender and subject, no matter whether a mail was read: people mark or move a mail after reading it. Everything is
// read with EXAMINE and BODY.PEEK, so neither flags nor places change. Conditions without a folder hold for the folder of the source and the folder its
// worked through mails go to. Every condition is one plain search and the sets are combined here, so the server needs no search grammar beyond RFC 3501.

struct MailBodyRule: Codable, Sendable, Equatable {
    struct Condition: Codable, Sendable, Equatable {
        var type: String   // folder, flag, sender, subject
        var value: String  // folder: name as people read it; flag: `any` or a colour
    }
    var match: String      // any, all
    var conditions: [Condition]

    static let maxConditions = 20

    /// One folder to look into. `conditions` empty: every mail in it matches.
    struct Scope: Equatable { var mailbox: String; var conditions: [Condition]; var named: Bool }

    /// Folders by their name on the wire, each once. `own`: folder of the source and folder for worked through mails.
    func scopes(own: [String]) -> [Scope] {
        let folders = conditions.filter { $0.type == "folder" }.map { Self.wire($0.value) }
        let rest = conditions.filter { $0.type != "folder" }
        if conditions.isEmpty { return [] }
        if match == "all" {
            if let folder = folders.first { return [Scope(mailbox: folder, conditions: rest, named: true)] }
            return Self.unique(own).map { Scope(mailbox: $0, conditions: rest, named: false) }
        }
        let named = Self.unique(folders)
        return named.map { Scope(mailbox: $0, conditions: [], named: true) }
            + (rest.isEmpty ? [] : Self.unique(own).filter { !named.contains($0) }.map { Scope(mailbox: $0, conditions: rest, named: false) })
    }

    static func wire(_ name: String) -> String { normalized(ModifiedUTF7.encode(name)) }
    /// INBOX is the only name that ignores case (RFC 3501 5.1).
    static func normalized(_ wire: String) -> String { wire.uppercased() == "INBOX" ? "INBOX" : wire }
    private static func unique(_ names: [String]) -> [String] { names.map(normalized).reduce(into: []) { if !$0.contains($1) { $0.append($1) } } }

    // MARK: Check when saving

    static func validate(_ raw: Any?) throws -> MailBodyRule? {
        guard let raw, !(raw is NSNull) else { return nil }
        guard let object = raw as? [String: Any] else { throw DMSError.invalid("config.body_rule") }
        for key in object.keys where !["match", "conditions"].contains(key) { throw DMSError.invalid("config.body_rule.\(key)", "unknown") }
        guard let match = object["match"] as? String, ["any", "all"].contains(match) else { throw DMSError.invalid("config.body_rule.match") }
        let field = "config.body_rule.conditions"
        guard let list = object["conditions"] as? [Any] else { throw DMSError.invalid(field) }
        guard list.count <= maxConditions else { throw DMSError.invalid(field, "too_many") }
        let conditions = try list.map { item -> Condition in
            guard let c = item as? [String: Any], c.count == 2, let type = c["type"] as? String, let value = c["value"] as? String, accepted(type, value) else { throw DMSError.invalid(field) }
            return Condition(type: type, value: value)
        }
        guard match == "any" || Set(conditions.filter { $0.type == "folder" }.map { wire($0.value) }).count <= 1 else { throw DMSError.invalid(field, "two_folders") }
        return MailBodyRule(match: match, conditions: conditions)
    }

    static func accepted(_ type: String, _ value: String) -> Bool {
        guard !value.trimmingCharacters(in: .whitespaces).isEmpty, !value.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else { return false }
        switch type {
        case "folder": return value.unicodeScalars.count <= 200 && ModifiedUTF7.encode(value).utf8.count <= 256
        case "flag": return value == "any" || MailFlagColor(rawValue: value) != nil
        case "sender", "subject": return value.unicodeScalars.count <= 100
        default: return false
        }
    }
}

/// Colours of a marked mail. Apple Mail: `\Flagged` plus three bits as keywords (draft-ietf-mailmaint-messageflag-mailboxattribute, 3.1; without `\Flagged`
/// the bits do not count, and no bit at all is red, so a plain star is red too). Thunderbird: the five standard tags `$label1`…`$label5` with the
/// default colours of `mailnews.js`.
enum MailFlagColor: String, CaseIterable {
    case red, orange, yellow, green, blue, purple, gray

    var appleBits: [Bool] {
        switch self {
        case .red: [false, false, false]
        case .orange: [true, false, false]
        case .yellow: [false, true, false]
        case .green: [true, true, false]
        case .blue: [false, false, true]
        case .purple: [true, false, true]
        case .gray: [false, true, true]
        }
    }
    var thunderbirdLabel: String? {
        switch self {
        case .red: "$label1"
        case .orange: "$label2"
        case .green: "$label3"
        case .blue: "$label4"
        case .purple: "$label5"
        case .yellow, .gray: nil
        }
    }
    var appleSearch: String { "FLAGGED " + appleBits.enumerated().map { "\($1 ? "KEYWORD" : "UNKEYWORD") $MailFlagBit\($0)" }.joined(separator: " ") }
}

/// Folder names on the wire (RFC 3501 5.1.3): printable ASCII as it is, `&` as `&-`, the rest as UTF-16 in base64 with `,` instead of `/`.
enum ModifiedUTF7 {
    static func encode(_ name: String) -> String {
        var out = "", pending: [UInt16] = []
        func flush() {
            guard !pending.isEmpty else { return }
            let bytes = Data(pending.flatMap { [UInt8($0 >> 8), UInt8($0 & 0xFF)] })
            out += "&" + bytes.base64EncodedString().replacingOccurrences(of: "=", with: "").replacingOccurrences(of: "/", with: ",") + "-"
            pending = []
        }
        for unit in name.utf16 {
            if (0x20...0x7E).contains(unit) { flush(); out += unit == 0x26 ? "&-" : String(UnicodeScalar(UInt8(unit))) } else { pending.append(unit) }
        }
        flush()
        return out
    }

    /// `nil` unless the name is written the one correct way, so that encoding it again reaches the same folder.
    static func decode(_ wire: String) -> String? {
        var out = "", rest = Substring(wire)
        while let amp = rest.firstIndex(of: "&") {
            out += rest[..<amp]
            guard let end = rest[amp...].firstIndex(of: "-") else { return nil }
            let code = rest[rest.index(after: amp)..<end]
            if code.isEmpty { out += "&" } else {
                let padded = code.replacingOccurrences(of: ",", with: "/")
                guard let data = Data(base64Encoded: padded + String(repeating: "=", count: (4 - padded.count % 4) % 4)), data.count % 2 == 0 else { return nil }
                let bytes = [UInt8](data)
                out += String(decoding: stride(from: 0, to: bytes.count, by: 2).map { UInt16(bytes[$0]) << 8 | UInt16(bytes[$0 + 1]) }, as: UTF16.self)
            }
            rest = rest[rest.index(after: end)...]
        }
        out += rest
        return encode(out) == wire ? out : nil
    }
}

struct MailFolder: Codable, Sendable, Equatable { let name: String; let delimiter: String? }

// MARK: What a source already knows

struct CreateDMSMailBodyRules: AsyncMigration {
    let name = "dms_057_mail_body_rules"
    func prepare(on db: any Database) async throws {
        try await run(db, [
            // epoch: counts up when a rule starts anew; baseline: mails that matched before saving stay out
            "ALTER TABLE dms_sources ADD COLUMN mail_rule_epoch integer NOT NULL DEFAULT 0, ADD COLUMN mail_rule_baseline boolean NOT NULL DEFAULT true",
            """
            CREATE TABLE dms_mail_rule_folders (tenant_id uuid NOT NULL, source_id uuid NOT NULL, epoch integer NOT NULL, mailbox text NOT NULL CHECK (char_length(mailbox) <= 256),
              uid_validity bigint NOT NULL, PRIMARY KEY (source_id, epoch, mailbox),
              FOREIGN KEY (tenant_id, source_id) REFERENCES dms_sources (tenant_id, id) ON DELETE CASCADE)
            """,
            // mails of a folder that match and need no more work (matched before saving, or taken in); gone as soon as they no longer match
            """
            CREATE TABLE dms_mail_rule_known (tenant_id uuid NOT NULL, source_id uuid NOT NULL, epoch integer NOT NULL, mailbox text NOT NULL, uid bigint NOT NULL,
              PRIMARY KEY (source_id, epoch, mailbox, uid), FOREIGN KEY (source_id, epoch, mailbox) REFERENCES dms_mail_rule_folders (source_id, epoch, mailbox) ON DELETE CASCADE)
            """])
    }
    func revert(on db: any Database) async throws {
        try await run(db, ["DROP TABLE dms_mail_rule_known", "DROP TABLE dms_mail_rule_folders", "ALTER TABLE dms_sources DROP COLUMN mail_rule_epoch, DROP COLUMN mail_rule_baseline"])
    }
}

/// Progress of a rule in the database. All writes carry the epoch of the run, so a run that started before a change never touches the new rule.
struct MailRuleProgress: Sendable {
    let source: DMSSourceRow
    /// Marks one source may hold over all folders of its rule.
    static let maxMails = 200_000
    static func fits(_ matches: Int, after known: Int) -> Bool { matches + known <= maxMails }

    /// Starts the rule anew. `includeExisting`: mails that match already come in as well.
    static func restart(_ id: UUID, tenant: UUID, includeExisting: Bool, on s: any SQLDatabase) async throws {
        try await s.raw("UPDATE dms_sources SET mail_rule_epoch = mail_rule_epoch + 1, mail_rule_baseline = \(bind: !includeExisting) WHERE tenant_id = \(bind: tenant) AND id = \(bind: id)").run()
        try await s.raw("DELETE FROM dms_mail_rule_folders WHERE tenant_id = \(bind: tenant) AND source_id = \(bind: id)").run()
        // marks for moved mails that matched before (see `passOver`) belong to the old rule
        try await s.raw("DELETE FROM dms_source_items WHERE tenant_id = \(bind: tenant) AND source_id = \(bind: id) AND document_id IS NULL").run()
    }

    /// Compares what matches now with what is known: returns the mails to work on and how many were set aside because they matched before saving.
    func open(mailbox: String, validity: Int64, matches: Set<UInt32>, baseline override: Bool? = nil, on db: any Database) async throws -> (pending: Set<UInt32>, existing: Int) {
        let tenant = source.tenant, id = source.id, epoch = source.ruleEpoch, baseline = override ?? source.ruleBaseline
        return try await dmsTransaction(db) { _, s in
            try await s.raw("DELETE FROM dms_mail_rule_folders WHERE source_id = \(bind: id) AND (epoch < \(bind: epoch) OR (epoch = \(bind: epoch) AND mailbox = \(bind: mailbox) AND uid_validity <> \(bind: validity)))").run()
            let fresh = try await s.raw("""
                INSERT INTO dms_mail_rule_folders (tenant_id, source_id, epoch, mailbox, uid_validity) VALUES (\(bind: tenant), \(bind: id), \(bind: epoch), \(bind: mailbox), \(bind: validity))
                ON CONFLICT DO NOTHING RETURNING mailbox
                """).first() != nil
            if fresh, baseline {
                try await Self.insert(matches, mailbox: mailbox, source: source, on: s)
                return ([], matches.count)
            }
            let known = Set(try await s.raw("SELECT uid FROM dms_mail_rule_known WHERE source_id = \(bind: id) AND epoch = \(bind: epoch) AND mailbox = \(bind: mailbox)").all().map { UInt32(clamping: try $0.decode(column: "uid", as: Int64.self)) })
            let gone = known.subtracting(matches).map(Int64.init)
            if !gone.isEmpty {
                try await s.raw("DELETE FROM dms_mail_rule_known WHERE source_id = \(bind: id) AND epoch = \(bind: epoch) AND mailbox = \(bind: mailbox) AND uid = ANY(\(bind: gone))").run()
            }
            return (matches.subtracting(known), 0)
        }
    }

    func done(_ uid: UInt32, mailbox: String, on s: any SQLDatabase) async throws { try await Self.insert([uid], mailbox: mailbox, source: source, on: s) }

    /// A mail that matched before saving gets a new number when the hub moves it. This mark keeps it out under its new number, too.
    func passOver(itemKey: String, on s: any SQLDatabase) async throws {
        try await s.raw("""
            INSERT INTO dms_source_items (tenant_id, source_id, item_key) SELECT tenant_id, id, \(bind: itemKey) FROM dms_sources
            WHERE tenant_id = \(bind: source.tenant) AND id = \(bind: source.id) AND mail_rule_epoch = \(bind: source.ruleEpoch) ON CONFLICT DO NOTHING
            """).run()
    }

    private static func insert(_ uids: Set<UInt32>, mailbox: String, source: DMSSourceRow, on s: any SQLDatabase) async throws {
        guard !uids.isEmpty else { return }
        try await s.raw("""
            INSERT INTO dms_mail_rule_known (tenant_id, source_id, epoch, mailbox, uid)
            SELECT f.tenant_id, f.source_id, f.epoch, f.mailbox, u FROM dms_mail_rule_folders f, unnest(\(bind: uids.map(Int64.init))) AS u
            WHERE f.source_id = \(bind: source.id) AND f.epoch = \(bind: source.ruleEpoch) AND f.mailbox = \(bind: mailbox) ON CONFLICT DO NOTHING
            """).run()
    }
}

// MARK: Searching

extension IMAPSession {
    /// Mails of the selected folder that fit the scope and the filters of the source.
    func matches(_ scope: MailBodyRule.Scope, all: Bool, from: String?, subject: String?) async throws -> Set<UInt32> {
        var filter = ""
        if let from { filter += " FROM \(try Self.quote(from))" }
        if let subject { filter += " SUBJECT \(try Self.quote(subject))" }
        guard !scope.conditions.isEmpty else { return try await search("ALL" + filter) }
        return try await matches(scope.conditions, all: all, filter: filter)
    }

    /// `filter` goes with every search: empty, or starting with a space.
    func matches(_ conditions: [MailBodyRule.Condition], all: Bool, filter: String) async throws -> Set<UInt32> {
        var result: Set<UInt32>?
        for condition in conditions {
            let found = try await matches(condition, filter: filter)
            result = result.map { all ? $0.intersection(found) : $0.union(found) } ?? found
        }
        return result ?? []
    }

    private func matches(_ condition: MailBodyRule.Condition, filter: String) async throws -> Set<UInt32> {
        switch condition.type {
        case "sender": return try await search("FROM", text: condition.value, filter: filter)
        case "subject": return try await search("SUBJECT", text: condition.value, filter: filter)
        case "flag":
            if let color = MailFlagColor(rawValue: condition.value) {
                return try await search(color.appleSearch + filter).union(try await tagged(color.thunderbirdLabel.map { [$0] } ?? [], filter: filter))
            }
            return try await search("FLAGGED" + filter).union(try await tagged(MailFlagColor.allCases.compactMap(\.thunderbirdLabel), filter: filter))
        default: throw IMAPError.protocolError
        }
    }

    /// Thunderbird tags are on top of `\Flagged`: a server that knows no keywords just has none.
    private func tagged(_ labels: [String], filter: String) async throws -> Set<UInt32> {
        var found: Set<UInt32> = []
        for label in labels {
            do { found.formUnion(try await search("KEYWORD \(label)" + filter)) } catch let e as IMAPError where e == .searchNotSupported { return found }
        }
        return found
    }
}
