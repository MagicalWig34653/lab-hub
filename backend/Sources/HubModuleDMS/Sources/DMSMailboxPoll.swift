import Vapor
import Fluent
import SQLKit
import Crypto
import HubCore

// Card 96C2AA27: the run of a mailbox with several folders. Per folder: the server searches (date boundary first, so older mails are never fetched),
// then only mails without a mark are looked at; structure before content. Marks live per folder, UIDVALIDITY and kind of work, never by time or `\Seen`.
// A mail that failed gets no mark and is tried again. Loosening a boundary or a filter simply finds more mails without a mark.

enum DMSMailboxPoll {
    /// Mails of one folder in one run; the next run follows at once while there is more.
    static let portion = 50
    static let logKept = 50

    // MARK: Which mails

    /// Search criterion of the date boundary: by the date of the mail, without a `Date` header by the day the server received it.
    static func boundary(_ since: String?) -> String? {
        since.flatMap(MailDay.init).map { "OR SENTSINCE \($0.imap) (SINCE \($0.imap) NOT HEADER \"Date\" \"\")" }
    }

    /// `all`: inside the boundary and through the filter. `ruled`: those of them the server-side conditions of the mail-as-PDF rule name.
    static func selection(_ folder: MailFolderSettings, _ session: IMAPSession) async throws -> (all: Set<UInt32>, ruled: Set<UInt32>) {
        let bound = boundary(folder.since)
        let filter = bound.map { " " + $0 } ?? ""
        var all: Set<UInt32>
        if let only = folder.only { all = try await session.matches(only.conditions, all: only.match == "all", filter: filter) }
        else { all = try await session.search(bound ?? "ALL") }
        guard folder.mail_pdf == "rule", let rule = folder.rule else { return (all, []) }
        let server = rule.conditions.filter { $0.type != "business" }
        if server.isEmpty { return (all, rule.match == "all" ? all : []) }
        return (all, try await session.matches(server, all: rule.match == "all", filter: filter).intersection(all))
    }

    private struct Lanes {
        let mail: String, text: String, checked: String
        init(_ folder: MailFolderSettings, wire: String) {
            // one list per choice of attachments, so that switching a kind on finds the mails that have it
            mail = "mail:\(folder.pdf ? "p" : "")\(folder.images ? "i" : "")\t\(wire)"
            text = "text\t\(wire)"
            let rule = folder.rule.map { r in r.match + r.conditions.map { "\($0.type)=\($0.value)" }.joined(separator: "\u{1F}") } ?? ""
            checked = "checked:\(DMSSourceIngest.itemKey(rule).prefix(12))\t\(wire)"
        }
    }

    // MARK: Run

    struct Context {
        let source: DMSSourceRow
        let limits: DMSSourceLimits
        let objectStore: ObjectStoreConfig
        let db: any Database
        let requestID: String
        let maxBytes: Int
    }

    /// One session over all folders. Returns whether mails wait for the next portion.
    static func run(_ config: MailboxConfig, password: String, imap: IMAPOptions, context: Context, tally: DMSMailPoll.Tally) async throws -> Bool {
        try await IMAPClient.withSession(host: config.host, port: config.port, user: config.username, password: password, options: imap) { session in
            var more = false
            for folder in config.folders {
                try Task.checkCancellation()
                do { if try await process(folder, session: session, context: context, tally: tally) { more = true } }
                catch let e as IMAPError where [.mailbox, .searchNotSupported, .protocolError].contains(e) { tally.fail(e.code) }
            }
            return more
        }
    }

    private static func process(_ folder: MailFolderSettings, session: IMAPSession, context: Context, tally: DMSMailPoll.Tally) async throws -> Bool {
        let wire = MailBodyRule.wire(folder.path)
        try await session.select(wire, readOnly: folder.after == "keep")
        let (all, ruled) = try await selection(folder, session)
        guard MailRuleProgress.fits(all.count, after: 0) else { tally.fail("rule_too_many_mails"); return false }
        let marks = MailRuleProgress(source: context.source)
        let validity = session.uidValidity.flatMap(Int64.init) ?? 0
        let lanes = Lanes(folder, wire: wire)
        let db = context.db, s = try sql(db)
        func open(_ lane: String) async throws -> Set<UInt32> { try await marks.open(mailbox: lane, validity: validity, matches: all, baseline: false, on: db).pending }

        let forAttachments = folder.pdf || folder.images ? try await open(lanes.mail) : []
        let forText = folder.mail_pdf == "never" ? [] : try await open(lanes.text)
        let conditions = folder.rule?.conditions ?? []
        let business = folder.mail_pdf == "rule" && conditions.contains { $0.type == "business" }
        let every = folder.rule?.match == "all"
        // mails whose text has to be read for the rule: the server cannot answer "looks like a business document"
        var unchecked: Set<UInt32> = []
        if business { unchecked = forText.filter { every ? ruled.contains($0) : !ruled.contains($0) }.intersection(try await open(lanes.checked)) }
        let textWanted: Set<UInt32> = switch folder.mail_pdf {
        case "always": forText
        case "rule": business && every ? [] : forText.intersection(ruled)
        default: []
        }
        let pending = forAttachments.union(textWanted).union(unchecked)
        let failedBefore = Set(try await s.raw("SELECT uid FROM dms_mail_log WHERE source_id = \(bind: context.source.id) AND mailbox = \(bind: wire) AND error IS NOT NULL").all()
            .map { UInt32(clamping: try $0.decode(column: "uid", as: Int64.self)) })
        // errors of mails that have left the folder are history, not something to try again
        for uid in failedBefore.subtracting(all) {
            try await s.raw("DELETE FROM dms_mail_log WHERE source_id = \(bind: context.source.id) AND mailbox = \(bind: wire) AND uid = \(bind: Int64(uid)) AND error IS NOT NULL").run()
        }
        // mails that failed before go last: they must not take every place of every run
        let ordered = pending.subtracting(failedBefore).sorted() + pending.intersection(failedBefore).sorted()
        var worked = 0
        for uid in ordered.prefix(portion) {
            try Task.checkCancellation()
            let attachments = forAttachments.contains(uid), check = unchecked.contains(uid)
            var text = textWanted.contains(uid)
            // one mail the server cannot hand out is noted and tried again later; it must not stop the others
            func broken(_ e: IMAPError) async throws {
                tally.add("failed", 1); tally.fail(e.code)
                try await log(uid, wire: wire, folder: folder, mail: nil, taken: Taken(), error: e.code, context: context)
            }
            if !text, !check {
                let found: (size: Int, parts: [MailPart])
                do {
                    guard let next = try await session.structure(of: uid) else { continue }   // gone in the meantime
                    found = next
                } catch let e as IMAPError where e == .protocolError { try await broken(e); continue }
                if !MailPart.mayHold(found.parts, pdf: folder.pdf, images: folder.images) {
                    try await marks.done(uid, mailbox: lanes.mail, on: s); worked += 1; continue
                }
            }
            let size: Int
            do {
                guard let next = try await session.size(of: uid) else { continue }
                size = next
            } catch let e as IMAPError where e == .protocolError { try await broken(e); continue }
            tally.add("messages", 1)
            if size > context.maxBytes {
                tally.add("skipped", 1); tally.fail("imap_message_too_large")
                try await log(uid, wire: wire, folder: folder, mail: nil, taken: Taken(), error: "imap_message_too_large", context: context)
                for lane in [lanes.mail, lanes.text, lanes.checked] { try await marks.done(uid, mailbox: lane, on: s) }
                worked += 1; continue
            }
            let raw: Data
            do { raw = try await session.fetch(uid) } catch let e as IMAPError where e == .protocolError { try await broken(e); continue }
            let mail = MailParser.parse(raw)
            if check, DocumentExtractor.extract(ExtractionInput(text: mail.indexText, subject: mail.subject, sender: mail.from)).kind != .other { text = true }
            let taken = await take(mail, raw: raw, folder: folder, attachments: attachments, text: text, context: context)
            tally.add("ingested", taken.result.ingested); tally.add("duplicates", taken.result.duplicates)
            tally.add("skipped", taken.result.skipped); tally.add("failed", taken.result.failed)
            if taken.result.failed > 0 {
                let code = taken.result.errorCode ?? "ingest_failed"
                tally.fail(code)
                try await log(uid, wire: wire, folder: folder, mail: mail, taken: taken, error: code, context: context)
                continue
            }
            // "only what was chosen changes", and only for a mail something came from
            if taken.result.ingested + taken.result.duplicates > 0 {
                do { try await settle(uid, folder: folder, session: session) }
                catch let e as IMAPError where [.mailbox, .protocolError].contains(e) {
                    let code = folder.after == "move" ? "imap_move_failed" : "imap_mark_failed"
                    tally.fail(code); try await log(uid, wire: wire, folder: folder, mail: mail, taken: taken, error: code, context: context)
                    continue
                }
            }
            if taken.result.ingested > 0 || failedBefore.contains(uid) { try await log(uid, wire: wire, folder: folder, mail: mail, taken: taken, error: nil, context: context) }
            if attachments { try await marks.done(uid, mailbox: lanes.mail, on: s) }
            // the mark the hub sets itself must not count for the rule of this folder
            if text || (folder.after == "flag" && folder.mail_pdf != "never" && taken.result.ingested + taken.result.duplicates > 0) { try await marks.done(uid, mailbox: lanes.text, on: s) }
            if check { try await marks.done(uid, mailbox: lanes.checked, on: s) }
            worked += 1
        }
        return ordered.count > portion && worked > 0
    }

    private static func settle(_ uid: UInt32, folder: MailFolderSettings, session: IMAPSession) async throws {
        switch folder.after {
        case "read": try await session.markSeen(uid)
        case "flag": try await session.mark(uid, color: folder.flag_color.flatMap(MailFlagColor.init(rawValue:)))
        case "move": try await session.moveOrCopy(uid, to: MailBodyRule.wire(folder.move_to ?? ""))
        default: break
        }
    }

    // MARK: Taking in

    struct Taken {
        var result = DMSMailPoll.MessageResult()
        var pdfs = 0, images = 0, mailPDF = false
    }

    /// One mail: the wanted attachments, its text as a PDF, the mail as it is. Never twice: by message id and by content, over all folders.
    static func take(_ mail: ParsedMail, raw: Data, folder: MailFolderSettings, attachments: Bool, text: Bool, context: Context) async -> Taken {
        let messageKey = DMSMailPoll.messageKey(mail, raw: raw), idRef = String(messageKey.prefix(300))
        let header = DMSSourceIngest.MailHeader(subject: mail.subject, date: mail.date)
        let title = String((mail.subject?.isEmpty == false ? mail.subject! : "Mail").prefix(300))
        let source = context.source, db = context.db
        var taken = Taken()
        func ingest(_ data: Data, filename: String, title: String, key: String, origin: String, kind: DMSFileKind? = nil, mailText: DMSSourceIngest.MailText? = nil) async throws -> SourceIngestOutcome {
            try await DMSSourceIngest.ingest(bytes: data, filename: filename, title: title, itemKey: { _ in key }, sender: mail.from, header: header, originRef: origin,
                                             source: source, ingestSource: .mail, limits: context.limits, config: context.objectStore, requestID: context.requestID,
                                             kind: kind, mail: mailText, db: db)
        }
        let wholeKey = DMSSourceIngest.itemKey("maileml", messageKey), bodyKey = DMSSourceIngest.itemKey("mailbody", messageKey)
        if text {
            let body = mail.textBody?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            await taken.result.attempt {
                // the poll before the folders kept some mails only as .eml: that document is this mail
                if try await DMSSourceIngest.existingDocument(source: context.source, key: wholeKey, db: context.db) != nil,
                   try await DMSSourceIngest.existingDocument(source: context.source, key: bodyKey, db: context.db) == nil { return .duplicate }
                let pdf = MailBodyPDF.render(subject: mail.subject, from: mail.from, to: mail.to, date: mail.date, body: body)
                let outcome = try await ingest(pdf, filename: "mail.pdf", title: title, key: bodyKey, origin: "mail:\(idRef)#body")
                if case .ingested = outcome { taken.mailPDF = true }
                return outcome
            }
            if folder.original {
                let name = DMSSourceIngest.cleanName(mail.subject.map { String($0.prefix(100)) + ".eml" }) ?? "mail.eml"
                await taken.result.attempt {
                    try await ingest(raw, filename: name, title: title, key: wholeKey, origin: "mail:\(idRef)", kind: .eml,
                                     mailText: .init(text: mail.indexText, html: mail.htmlBody.map { Data($0.utf8) }))
                }
            }
        }
        if attachments {
            var index = 0
            for attachment in mail.attachments {
                index += 1
                if attachment.isInline, attachment.hasContentID, attachment.contentType.hasPrefix("image/") { continue }
                let kind = DMSFileKind.sniff(Array(attachment.data.prefix(DMSFileKind.sniffLength)))
                let picture = kind.map { $0 != .pdf } ?? attachment.contentType.hasPrefix("image/")
                guard picture ? folder.images : folder.pdf else { continue }
                let name = DMSSourceIngest.cleanName(attachment.filename), number = index
                let digest = SHA256.hash(data: attachment.data).hexString
                await taken.result.attempt {
                    // taken in by this mailbox under the key it used before the folders: still the same file
                    let old = DMSSourceIngest.itemKey("mail", messageKey, digest)
                    if try await DMSSourceIngest.existingDocument(source: source, key: old, db: db) != nil { return .duplicate }
                    let outcome = try await ingest(attachment.data, filename: name ?? "", title: DMSSourceIngest.title(fromFilename: name, fallback: "Mailanhang"),
                                                   key: DMSSourceIngest.itemKey("mailfile", digest), origin: "mail:\(idRef)#\(number)")
                    if case .ingested = outcome { if picture { taken.images += 1 } else { taken.pdfs += 1 } }
                    return outcome
                }
            }
        }
        // A link that fails (missing right, deleted document) never loses the documents.
        do { try await link(messageKey: messageKey, idRef: idRef, bodyKey: bodyKey, wholeKey: wholeKey, context: context) }
        catch { Logger(label: "dms.source").warning("mail documents not linked", metadata: ["source": "\(source.id)"]) }
        return taken
    }

    /// Attachments belong to the PDF of their mail (or to the stored mail), also when the mail brought them in from another folder before.
    private static func link(messageKey: String, idRef: String, bodyKey: String, wholeKey: String, context: Context) async throws {
        let source = context.source, db = context.db
        var found = try await DMSSourceIngest.existingDocument(source: source, key: bodyKey, db: db)
        if found == nil { found = try await DMSSourceIngest.existingDocument(source: source, key: wholeKey, db: db) }
        guard let anchor = found else { return }
        let rows = try await sql(db).raw("""
            SELECT DISTINCT i.document_id FROM dms_ingest_items i JOIN dms_source_items s ON s.document_id = i.document_id AND s.tenant_id = i.tenant_id
            WHERE i.tenant_id = \(bind: source.tenant) AND s.source_id = \(bind: source.id) AND i.source = 'mail' AND i.document_id <> \(bind: anchor)
              AND regexp_replace(i.origin_ref, '#([0-9]+|body)$', '') = \(bind: "mail:\(idRef)")
              AND NOT EXISTS (SELECT 1 FROM links l WHERE l.tenant_id = i.tenant_id AND l.kind = 'mail_attachment' AND l.from_id = i.document_id AND l.to_id = \(bind: anchor))
            """).all()
        for row in rows {
            let document = try row.decode(column: "document_id", as: UUID.self)
            try await dmsTransaction(db) { tx, _ in
                _ = try await LinkService.create(tenant: source.tenant, actor: source.createdBy, body: LinkBody(from_type: "dms.document", from_id: document, to_type: "dms.document",
                                                                                                              to_id: anchor, kind: "mail_attachment", source: "system"), requestID: context.requestID, on: tx)
            }
        }
    }

    private static func log(_ uid: UInt32, wire: String, folder: MailFolderSettings, mail: ParsedMail?, taken: Taken, error: String?, context: Context) async throws {
        let s = try sql(context.db), source = context.source
        try await s.raw("""
            INSERT INTO dms_mail_log (tenant_id, source_id, mailbox, uid, folder, subject, sender, pdfs, images, mail_pdf, error)
            VALUES (\(bind: source.tenant), \(bind: source.id), \(bind: wire), \(bind: Int64(uid)), \(bind: folder.path), \(bind: mail?.subject), \(bind: mail?.from.map { String($0.prefix(320)) }),
              \(bind: taken.pdfs), \(bind: taken.images), \(bind: taken.mailPDF), \(bind: error))
            ON CONFLICT (source_id, mailbox, uid) DO UPDATE SET folder = excluded.folder, subject = excluded.subject, sender = excluded.sender,
              pdfs = excluded.pdfs, images = excluded.images, mail_pdf = excluded.mail_pdf, error = excluded.error, created_at = now()
            """).run()
        try await s.raw("""
            DELETE FROM dms_mail_log WHERE source_id = \(bind: source.id) AND error IS NULL AND (mailbox, uid) NOT IN
              (SELECT mailbox, uid FROM dms_mail_log WHERE source_id = \(bind: source.id) AND error IS NULL ORDER BY created_at DESC LIMIT \(unsafeRaw: String(logKept)))
            """).run()
    }

    // MARK: Preview

    struct PreviewMail: Content, Sendable {
        var subject: String?, sender: String?, date: String?
        var flagged: Bool
        /// Fails "only these mails".
        var filtered: Bool
        var mail_pdf: Bool
        /// The mail becomes a PDF only if it looks like a business document, which is read during the import.
        var business_check: Bool
        var pdfs: Int, images: Int
    }

    /// What the settings would do with the newest mails of the folder. Read only: structure and envelope, never content, never older than the boundary.
    static func preview(_ folder: MailFolderSettings, _ session: IMAPSession, count: Int = 8) async throws -> [PreviewMail] {
        try await session.select(MailBodyRule.wire(folder.path), readOnly: true)
        let bound = boundary(folder.since)
        let inside = try await session.search(bound ?? "ALL")
        let newest = Array(inside.sorted().suffix(count))
        let (all, ruled) = try await selection(folder, session)
        let rule = folder.rule, every = rule?.match == "all"
        let business = folder.mail_pdf == "rule" && rule?.conditions.contains { $0.type == "business" } == true
        return try await session.overview(of: newest).map { mail in
            let taken = all.contains(mail.uid)
            let named = ruled.contains(mail.uid)
            let mailPDF = taken && (folder.mail_pdf == "always" || (folder.mail_pdf == "rule" && named && !(business && every)))
            return PreviewMail(subject: mail.subject, sender: mail.sender, date: mail.date, flagged: mail.flagged, filtered: !taken,
                               mail_pdf: mailPDF, business_check: taken && business && !mailPDF && (!every || named),
                               pdfs: taken && folder.pdf ? mail.parts.filter(\.isPDF).count : 0,
                               images: taken && folder.images ? mail.parts.filter { $0.type == "image" && !$0.isEmbeddedPicture }.count : 0)
        }
    }
}
