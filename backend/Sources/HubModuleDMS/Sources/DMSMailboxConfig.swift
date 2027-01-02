import Foundation
import Fluent
import HubCore

// Card 96C2AA27: one mailbox, several folders, each with its own settings. A mail source with `folders` runs in `DMSMailboxPoll`;
// one without keeps the behaviour it had (`DMSMailPoll`) until somebody saves it in the new form.

struct MailFolderSettings: Codable, Sendable, Equatable {
    /// Folder name as people read it.
    var path: String
    var pdf: Bool
    var images: Bool
    var mail_pdf: String            // never, rule, always
    /// Conditions of `mail_pdf == rule`: flag, sender, subject, business.
    var rule: MailBodyRule?
    /// The unchanged mail as a file next to its PDF.
    var original: Bool
    /// `YYYY-MM-DD`: mails before this day are not even fetched. nil: older mails too.
    var since: String?
    /// Only these mails: flag, sender, subject.
    var only: MailBodyRule?
    var after: String               // keep, read, flag, move
    var flag_color: String?
    var move_to: String?
}

struct MailboxConfig: Codable, Sendable, Equatable {
    var host: String
    var port: Int
    var username: String
    var interval_seconds: Int
    var folders: [MailFolderSettings]

    static let maxFolders = 20

    /// `nil` for a source that has the old form.
    static func of(_ json: String) -> MailboxConfig? { try? JSONDecoder().decode(MailboxConfig.self, from: Data(json.utf8)) }

    static func folders(_ raw: Any?) throws -> [MailFolderSettings] {
        let field = "config.folders"
        guard let list = raw as? [Any], !list.isEmpty else { throw DMSError.invalid(field, "required") }
        guard list.count <= maxFolders else { throw DMSError.invalid(field, "too_many") }
        let folders = try list.enumerated().map { try folder($1, "\(field).\($0)") }
        guard Set(folders.map { MailBodyRule.wire($0.path) }).count == folders.count else { throw DMSError.invalid(field, "folder_twice") }
        return folders
    }

    static func folder(_ raw: Any?, _ field: String) throws -> MailFolderSettings {
        guard let o = raw as? [String: Any] else { throw DMSError.invalid(field) }
        let keys = ["path", "pdf", "images", "mail_pdf", "rule", "original", "since", "only", "after", "flag_color", "move_to"]
        for key in o.keys where !keys.contains(key) { throw DMSError.invalid("\(field).\(key)", "unknown") }
        func absent(_ key: String) -> Bool { o[key] == nil || o[key] is NSNull }
        func flag(_ key: String, _ fallback: Bool) throws -> Bool {
            if absent(key) { return fallback }
            guard let b = o[key] as? Bool else { throw DMSError.invalid("\(field).\(key)") }
            return b
        }
        func name(_ key: String) throws -> String {
            guard let s = o[key] as? String, !s.trimmingCharacters(in: .whitespaces).isEmpty, s.unicodeScalars.count <= 200, ModifiedUTF7.encode(s).utf8.count <= 256,
                  !s.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else { throw DMSError.invalid("\(field).\(key)") }
            return s
        }
        func choice(_ key: String, _ values: [String], _ fallback: String) throws -> String {
            if absent(key) { return fallback }
            guard let s = o[key] as? String, values.contains(s) else { throw DMSError.invalid("\(field).\(key)") }
            return s
        }
        func conditions(_ key: String, types: Set<String>) throws -> MailBodyRule? {
            if absent(key) { return nil }
            guard let r = o[key] as? [String: Any], Set(r.keys) == ["match", "conditions"], let match = r["match"] as? String, ["any", "all"].contains(match),
                  let list = r["conditions"] as? [[String: Any]], !list.isEmpty, list.count <= MailBodyRule.maxConditions else { throw DMSError.invalid("\(field).\(key)") }
            let parsed = try list.map { c -> MailBodyRule.Condition in
                guard c.count == 2, let type = c["type"] as? String, let value = c["value"] as? String, types.contains(type),
                      type == "business" ? value == "document" : MailBodyRule.accepted(type, value) else { throw DMSError.invalid("\(field).\(key)", "condition") }
                return .init(type: type, value: value)
            }
            return MailBodyRule(match: match, conditions: parsed)
        }

        let path = try name("path")
        let mailPDF = try choice("mail_pdf", ["never", "rule", "always"], "never")
        let rule = mailPDF == "rule" ? try conditions("rule", types: ["flag", "sender", "subject", "business"]) : nil
        guard mailPDF != "rule" || rule != nil else { throw DMSError.invalid("\(field).rule", "required") }
        var since: String?
        if !absent("since") {
            guard let s = o["since"] as? String, MailDay(s) != nil else { throw DMSError.invalid("\(field).since") }
            since = s
        }
        let after = try choice("after", ["keep", "read", "flag", "move"], "keep")
        var color: String?
        if after == "flag", !absent("flag_color") {
            guard let c = o["flag_color"] as? String, MailFlagColor(rawValue: c) != nil else { throw DMSError.invalid("\(field).flag_color") }
            color = c
        }
        var target: String?
        if after == "move" {
            target = try name("move_to")
            guard MailBodyRule.wire(target!) != MailBodyRule.wire(path) else { throw DMSError.invalid("\(field).move_to", "same_folder") }
        }
        return MailFolderSettings(path: path, pdf: try flag("pdf", true), images: try flag("images", false), mail_pdf: mailPDF, rule: rule,
                                  original: mailPDF == "never" ? false : try flag("original", false), since: since,
                                  only: try conditions("only", types: ["flag", "sender", "subject"]), after: after, flag_color: color, move_to: target)
    }
}

/// A calendar day as `YYYY-MM-DD`, written the IMAP way (`1-Jan-2027`).
struct MailDay {
    let imap: String
    init?(_ text: String) {
        let parts = text.split(separator: "-", omittingEmptySubsequences: false).compactMap { Int($0) }
        guard text.count == 10, parts.count == 3, (1970...2999).contains(parts[0]), (1...12).contains(parts[1]), (1...31).contains(parts[2]) else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        guard let date = calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2])), calendar.component(.day, from: date) == parts[2] else { return nil }
        imap = "\(parts[2])-\(["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"][parts[1] - 1])-\(parts[0])"
    }
}

/// Marks of a folder live in the tables of the mail rules (card 2769FC47), one list per kind of work; the log names what came in last.
struct CreateDMSMailFolders: AsyncMigration {
    let name = "dms_062_mail_folders"
    func prepare(on db: any Database) async throws {
        try await run(db, [
            // a list is a folder name plus what it is about, so longer than a folder name
            "ALTER TABLE dms_mail_rule_folders DROP CONSTRAINT dms_mail_rule_folders_mailbox_check, ADD CONSTRAINT dms_mail_rule_folders_mailbox_check CHECK (char_length(mailbox) <= 300)",
            """
            CREATE TABLE dms_mail_log (tenant_id uuid NOT NULL, source_id uuid NOT NULL, mailbox text NOT NULL CHECK (char_length(mailbox) <= 256), uid bigint NOT NULL,
              folder text NOT NULL CHECK (char_length(folder) <= 200), subject text CHECK (char_length(subject) <= 300), sender text CHECK (char_length(sender) <= 320),
              pdfs integer NOT NULL DEFAULT 0, images integer NOT NULL DEFAULT 0, mail_pdf boolean NOT NULL DEFAULT false,
              error text CHECK (error IS NULL OR error ~ '^[a-z0-9_.]{1,64}$'), created_at timestamptz NOT NULL DEFAULT now(),
              PRIMARY KEY (source_id, mailbox, uid), FOREIGN KEY (tenant_id, source_id) REFERENCES dms_sources (tenant_id, id) ON DELETE CASCADE)
            """,
            // before the core removes the addresses of a deleted contact (its trigger runs afterwards)
            """
            CREATE OR REPLACE FUNCTION dms_forget_contact_mail_log() RETURNS trigger LANGUAGE plpgsql AS $$
            BEGIN
              DELETE FROM dms_mail_log l WHERE l.tenant_id = NEW.tenant_id AND lower(l.sender) IN (SELECT lower(e.email) FROM contact_emails e
                JOIN contacts c ON c.id = e.contact_id WHERE c.tenant_id = NEW.tenant_id AND (c.id = NEW.id OR c.merged_into = NEW.id));
              RETURN NEW;
            END $$
            """,
            """
            CREATE OR REPLACE TRIGGER dms_forget_contact_mail_log BEFORE UPDATE OF deleted_at ON contacts FOR EACH ROW WHEN (NEW.deleted_at IS NOT NULL)
              EXECUTE FUNCTION dms_forget_contact_mail_log()
            """])
    }
    func revert(on db: any Database) async throws {
        try await run(db, ["DROP TRIGGER IF EXISTS dms_forget_contact_mail_log ON contacts", "DROP FUNCTION dms_forget_contact_mail_log()", "DROP TABLE dms_mail_log",
                           "DELETE FROM dms_mail_rule_folders WHERE char_length(mailbox) > 256",
                           "ALTER TABLE dms_mail_rule_folders DROP CONSTRAINT dms_mail_rule_folders_mailbox_check, ADD CONSTRAINT dms_mail_rule_folders_mailbox_check CHECK (char_length(mailbox) <= 256)"])
    }
}
