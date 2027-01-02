import Vapor
import Fluent
import SQLKit
import Crypto
import HubCore

// WP-D4: Job `dms.mail.poll` (Payload `{source_id, tenant_id}`). Ein Lauf = eine IMAP-Sitzung (implizites TLS), keine offenen Ports, kein Dauerprozess.
// Ablauf je Nachricht: `UID SEARCH UNSEEN` -> `UID FETCH BODY.PEEK[]` -> Anhänge (erlaubte Typen per Magic Bytes) und optional der Mailtext als PDF
// in die Aufnahme -> ERST NACH dem Commit der Dokumente die Nachricht als gelesen markieren und (falls konfiguriert) in `processed_mailbox` verschieben.
// Nie löschen. Stürzt der Lauf zwischen Commit und Markieren ab, findet die Wiederholung die Idempotenz-Einträge (Message-ID + Anhang-Hash) und legt nichts doppelt an.
// Fehler eines Laufs (Verbindung, Anmeldung, TLS) werden an der Quelle festgehalten und der nächste Lauf eingeplant (Rückstau mit steigendem Abstand);
// der Job selbst endet normal, damit die Job-Kette nie in der Quarantäne abreißt. Das Passwort wird nur im Speicher entschlüsselt und taucht in keinem Log auf.

enum DMSMailPoll {
    static let kind = "dms.mail.poll"

    static func handler(storeConfig: @escaping @Sendable () throws -> ObjectStoreConfig, box: SecretBox?, imap: IMAPOptions, limits: DMSSourceLimits) -> JobHandler {
        return { job, s in
            guard let payload = try? JSONDecoder().decode(DMSSources.SourcePayload.self, from: Data(job.payload.utf8)) else { throw PermanentJobError(code: "payload_invalid") }
            guard let db = s as? any Database else { throw PermanentJobError(code: "database_unavailable") }
            try await run(job: job, payload: payload, storeConfig: storeConfig, box: box, imap: imap, limits: limits, db: db, s: s)
        }
    }

    /// Zähler eines Laufs (die IMAP-Sitzung läuft in einer nebenläufigen Closure).
    final class Tally: @unchecked Sendable {
        private(set) var stats: [String: Int] = ["messages": 0, "ingested": 0, "duplicates": 0, "skipped": 0, "failed": 0]   // `existing` only with a rule: mails that matched before saving
        private(set) var failure: String?
        func add(_ key: String, _ n: Int) { stats[key, default: 0] += n }
        func fail(_ code: String) { if failure == nil { failure = code } }
    }

    private static func run(job: ClaimedJob, payload: DMSSources.SourcePayload, storeConfig: () throws -> ObjectStoreConfig, box: SecretBox?, imap: IMAPOptions,
                            limits: DMSSourceLimits, db: any Database, s: any SQLDatabase) async throws {
        let tenant = payload.tenant_id
        guard let source = try await DMSSources.row(payload.source_id, tenant: tenant, on: s), source.kind == .mail, source.enabled,
              try await DMSSources.dmsActive(tenant: tenant, on: s) else { return }   // gelöscht/abgeschaltet: Kette endet
        if let mailbox = MailboxConfig.of(source.configJSON) {
            try await runMailbox(mailbox, source: source, job: job, storeConfig: storeConfig, box: box, imap: imap, limits: limits, db: db, s: s)
            return
        }
        let config = try source.decode(MailSourceConfig.self)
        let tally = Tally()
        var failure: String?
        do {
            let password = try password(of: source, box: box)
            let objectStore = try storeConfig()
            // WP-H10: die Betreiber-Allowlist gilt auch im Worker (nicht nur beim Speichern); Port- und Zielprüfung macht `IMAPClient.withSession` vor dem Connect.
            guard DMSSources.hostAllowed(config.host) else { throw IMAPError.hostNotAllowed }
            // The rule looks before any mail moves: afterwards the inbox would be empty for it. It has a session of its own, because an answer that breaks it off must not stop the attachments.
            var looked: (unseen: Set<UInt32>, folders: [RuleFolder])?
            if let rule = config.body_rule, !rule.conditions.isEmpty {
                do {
                    looked = try await IMAPClient.withSession(host: config.host, port: config.port, user: config.username, password: password, options: imap) { session in
                        try await session.select(config.mailbox, readOnly: true)
                        let unseen = Set(try await session.searchUnseen(from: config.sender_contains, subject: config.subject_contains))
                        let folders = try await applyRule(rule, source: source, config: config, session: session, tally: tally, db: db)
                        try await session.select(config.mailbox, readOnly: true)   // leave the rule folder: a server may take it as in use after the logout, and deleting it then fails
                        return (unseen, folders)
                    }
                } catch let e as IMAPError where [.protocolError, .responseTooLarge, .tooLarge].contains(e) { tally.fail(e.code) }
            }
            let found = looked?.folders ?? [], seenByRule = looked?.unseen
            try await IMAPClient.withSession(host: config.host, port: config.port, user: config.username, password: password, options: imap) { session in
                try await session.select(config.mailbox)
                // A mail that came after the rule had looked waits for the next run.
                let uids = try await session.searchUnseen(from: config.sender_contains, subject: config.subject_contains).filter { seenByRule?.contains($0) ?? true }
                let inbox = MailBodyRule.normalized(config.mailbox)
                let requestID = "mail-\(job.id.uuidString.prefix(8).lowercased())"
                let progress = MailRuleProgress(source: source)
                for uid in uids.prefix(config.max_per_run) {
                    try Task.checkCancellation()
                    tally.add("messages", 1)
                    if let size = try await session.size(of: uid), size > imap.maxMessageBytes { tally.add("skipped", 1); tally.add("failed", 1); try await settle(uid, session, config); continue }
                    let raw = try await session.fetch(uid)
                    let rule = found.first { $0.mailbox == inbox && $0.matches.contains(uid) }
                    let result = try await process(raw: raw, source: source, config: config, limits: limits, objectStore: objectStore, db: db, requestID: requestID,
                                                   body: config.include_body || rule?.pending.contains(uid) == true)
                    tally.add("ingested", result.ingested); tally.add("duplicates", result.duplicates)
                    tally.add("skipped", result.skipped); tally.add("failed", result.failed)
                    guard result.failed == 0 else { tally.fail(result.errorCode ?? "ingest_failed"); continue }   // fehlgeschlagene (z. B. Quota) bleiben ungelesen und werden wiederholt
                    if let rule {
                        if rule.pending.contains(uid) { try await progress.done(uid, mailbox: inbox, on: s) }
                        else if config.processed_mailbox?.isEmpty == false { try await progress.passOver(itemKey: bodyKey(result.messageKey), on: s) }
                    }
                    try await settle(uid, session, config)
                }
                // Everything else the rule found, read or not. Unread mails of the inbox wait for their turn above.
                // Drawn at random: mails that fail again and again must not take every place of every run.
                var left = config.max_per_run
                for folder in found {
                    let todo = folder.pending.subtracting(folder.mailbox == inbox ? uids : []).shuffled().prefix(left).sorted()
                    guard !todo.isEmpty else { continue }
                    left -= todo.count
                    try await session.select(folder.mailbox, readOnly: true)
                    for uid in todo {
                        try Task.checkCancellation()
                        guard let size = try await session.size(of: uid) else { continue }   // gone in the meantime
                        tally.add("messages", 1)
                        if size > imap.maxMessageBytes { tally.add("skipped", 1); try await progress.done(uid, mailbox: folder.mailbox, on: s); continue }
                        let raw: Data
                        do { raw = try await session.fetch(uid) } catch let e as IMAPError where e == .protocolError { tally.add("failed", 1); tally.fail(e.code); continue }
                        let result = try await processBody(raw: raw, source: source, limits: limits, objectStore: objectStore, db: db, requestID: requestID)
                        tally.add("ingested", result.ingested); tally.add("duplicates", result.duplicates); tally.add("skipped", result.skipped); tally.add("failed", result.failed)
                        if result.failed == 0 { try await progress.done(uid, mailbox: folder.mailbox, on: s) } else { tally.fail(result.errorCode ?? "ingest_failed") }
                    }
                }
            }
            failure = tally.failure
        } catch {
            failure = try code(of: error)
        }
        try await finish(source: source, job: job, stats: tally.stats, failure: failure ?? tally.failure, interval: config.interval_seconds, db: db, s: s)
    }

    private static func password(of source: DMSSourceRow, box: SecretBox?) throws -> String {
        guard let box else { throw IMAPError(code: "secret_key_missing") }
        guard let sealed = source.secretEnc else { throw IMAPError(code: "secret_missing") }
        do { return try box.open(sealed, tenant: source.tenant, source: source.id) } catch { throw IMAPError(code: "secret_unreadable") }
    }

    /// The error code a failed run leaves at the source; a cancelled run stays cancelled.
    private static func code(of error: any Error) throws -> String {
        switch error {
        case is CancellationError: throw CancellationError()
        case let e as IMAPError: e.code
        case let e as HubError: e.code == "storage_quota_exceeded" ? "storage_quota_exceeded" : "ingest_failed"
        default: "poll_failed"
        }
    }

    /// Card 96C2AA27: a mailbox with folders.
    private static func runMailbox(_ config: MailboxConfig, source: DMSSourceRow, job: ClaimedJob, storeConfig: () throws -> ObjectStoreConfig, box: SecretBox?, imap: IMAPOptions,
                                   limits: DMSSourceLimits, db: any Database, s: any SQLDatabase) async throws {
        let tally = Tally()
        var failure: String?, more = false
        do {
            let password = try password(of: source, box: box)
            let context = DMSMailboxPoll.Context(source: source, limits: limits, objectStore: try storeConfig(), db: db,
                                                 requestID: "mail-\(job.id.uuidString.prefix(8).lowercased())", maxBytes: imap.maxMessageBytes)
            guard DMSSources.hostAllowed(config.host) else { throw IMAPError.hostNotAllowed }
            more = try await DMSMailboxPoll.run(config, password: password, imap: imap, context: context, tally: tally)
        } catch {
            failure = try code(of: error)
        }
        try await finish(source: source, job: job, stats: tally.stats, failure: failure ?? tally.failure, interval: config.interval_seconds, more: more && failure == nil, db: db, s: s)
    }

    /// Markiert als gelesen und verschiebt (nie löschen). Fehler hier brechen den Lauf nicht ab: die Idempotenz verhindert Doppelaufnahme.
    private static func settle(_ uid: UInt32, _ session: IMAPSession, _ config: MailSourceConfig) async throws {
        try await session.markSeen(uid)
        if let target = config.processed_mailbox, !target.isEmpty { try await session.moveOrCopy(uid, to: target) }
    }

    /// Mails of one folder that match the rule, and those of them that still need work.
    struct RuleFolder: Sendable { let mailbox: String, matches: Set<UInt32>, pending: Set<UInt32> }

    /// Looks into every folder of the rule without changing it. A missing folder is an error of the source, but the others still count.
    private static func applyRule(_ rule: MailBodyRule, source: DMSSourceRow, config: MailSourceConfig, session: IMAPSession, tally: Tally, db: any Database) async throws -> [RuleFolder] {
        let progress = MailRuleProgress(source: source)
        var found: [RuleFolder] = []
        for scope in rule.scopes(own: [config.mailbox] + [config.processed_mailbox].compactMap { $0 }.filter { !$0.isEmpty }) {
            do { try await session.select(scope.mailbox, readOnly: true) }
            catch let e as IMAPError where e == .mailbox { tally.fail(scope.named ? "rule_folder_not_found" : IMAPError.mailbox.code); continue }
            let matches: Set<UInt32>
            do { matches = try await session.matches(scope, all: rule.match == "all", from: config.sender_contains, subject: config.subject_contains) }
            catch let e as IMAPError where e == .searchNotSupported { tally.fail(e.code); continue }
            guard MailRuleProgress.fits(matches.count, after: found.reduce(0) { $0 + $1.matches.count }) else { tally.fail("rule_too_many_mails"); continue }
            let (pending, existing) = try await progress.open(mailbox: scope.mailbox, validity: session.uidValidity.flatMap(Int64.init) ?? 0, matches: matches, on: db)
            if existing > 0 { tally.add("existing", existing) }
            found.append(RuleFolder(mailbox: scope.mailbox, matches: matches, pending: pending))
        }
        return found
    }

    struct MessageResult {
        var ingested = 0, duplicates = 0, skipped = 0, failed = 0
        var errorCode: String?
        var messageKey = ""

        mutating func attempt(_ work: () async throws -> SourceIngestOutcome) async {
            do {
                switch try await work() {
                case .ingested: ingested += 1
                case .duplicate: duplicates += 1
                case .unsupportedType, .tooLarge: skipped += 1
                }
            } catch let e as HubError { failed += 1; errorCode = e.code == "storage_quota_exceeded" ? e.code : "ingest_failed" } catch { failed += 1; errorCode = "ingest_failed" }
        }
    }

    static func messageKey(_ mail: ParsedMail, raw: Data) -> String {
        mail.messageID ?? "nomsgid:" + DMSSourceIngest.itemKey(String(decoding: raw.prefix(4096), as: UTF8.self), "\(raw.count)")
    }
    private static func bodyKey(_ messageKey: String) -> String { DMSSourceIngest.itemKey("mailbody", messageKey) }
    private static func wholeMailKey(_ messageKey: String) -> String { DMSSourceIngest.itemKey("maileml", messageKey) }

    /// Only the text of a mail the rule found. A mail that is stored as a whole holds its text already.
    static func processBody(raw: Data, source: DMSSourceRow, limits: DMSSourceLimits, objectStore: ObjectStoreConfig, db: any Database, requestID: String) async throws -> MessageResult {
        let mail = MailParser.parse(raw)
        var result = MessageResult(messageKey: messageKey(mail, raw: raw))
        try await ingestBody(mail, into: &result, source: source, limits: limits, objectStore: objectStore, db: db, requestID: requestID)
        if result.ingested + result.duplicates + result.failed + result.skipped == 0 { result.skipped += 1 }   // no text
        return result
    }

    private static func ingestBody(_ mail: ParsedMail, into result: inout MessageResult, source: DMSSourceRow, limits: DMSSourceLimits, objectStore: ObjectStoreConfig, db: any Database, requestID: String) async throws {
        guard let body = mail.textBody?.trimmingCharacters(in: .whitespacesAndNewlines), !body.isEmpty else { return }
        if try await DMSSourceIngest.existingDocument(source: source, key: wholeMailKey(result.messageKey), db: db) != nil { result.duplicates += 1; return }
        let pdf = MailBodyPDF.render(subject: mail.subject, from: mail.from, date: mail.date, body: body)
        let key = bodyKey(result.messageKey), idRef = String(result.messageKey.prefix(300))
        await result.attempt {
            try await DMSSourceIngest.ingest(bytes: pdf, filename: "mail.pdf", title: String((mail.subject?.isEmpty == false ? mail.subject! : "Mail").prefix(300)),
                                             itemKey: { _ in key }, sender: mail.from, header: .init(subject: mail.subject, date: mail.date), originRef: "mail:\(idRef)#body",
                                             source: source, ingestSource: .mail, limits: limits, config: objectStore, requestID: requestID, db: db)
        }
    }

    /// Verarbeitet eine Nachricht (ohne IMAP). Ein Element, das nach dem Commit erneut kommt, zählt als Duplikat.
    static func process(raw: Data, source: DMSSourceRow, config: MailSourceConfig, limits: DMSSourceLimits, objectStore: ObjectStoreConfig, db: any Database, requestID: String,
                        body: Bool? = nil) async throws -> MessageResult {
        let mail = MailParser.parse(raw)
        let messageKey = messageKey(mail, raw: raw)
        let idRef = String(messageKey.prefix(300))
        let header = DMSSourceIngest.MailHeader(subject: mail.subject, date: mail.date)
        var result = MessageResult(messageKey: messageKey)
        // WP-D7: Die Mail selbst ist das Original (.eml, byte-identisch). Ob sie abgelegt wird, bestimmt `keep_mail`; im Standard (`relevant`), wenn der Mailtext
        // (Betreff + Text bzw. aus HTML abgeleiteter Text) als Dokumentart erkannt wird. Der Text kommt in den Suchindex, der HTML-Teil als Derivat (nie aktiv ausgeliefert).
        let indexText = mail.indexText
        let mode = config.keep_mail ?? "relevant"
        // One mail is one document: once its text came in as a PDF, the whole mail is not stored on top, and the other way round (below).
        let hasText = try await DMSSourceIngest.existingDocument(source: source, key: bodyKey(messageKey), db: db) != nil
        let wanted = mode == "always" || (mode == "relevant" && DocumentExtractor.extract(ExtractionInput(text: indexText, subject: mail.subject, sender: mail.from)).kind != .other)
        let keep = wanted && !hasText
        var mailDocument: UUID?
        var wholeFailed = false
        if keep {
            let eml = wholeMailKey(messageKey)
            let subjectName = DMSSourceIngest.cleanName(mail.subject.map { String($0.prefix(100)) + ".eml" }) ?? "mail.eml"
            await result.attempt {
                let htmlData = mail.htmlBody.map { Data($0.utf8) }
                let outcome = try await DMSSourceIngest.ingest(bytes: raw, filename: subjectName, title: String((mail.subject?.isEmpty == false ? mail.subject! : "Mail").prefix(300)),
                                                               itemKey: { _ in eml }, sender: mail.from, header: header, originRef: "mail:\(idRef)", source: source, ingestSource: .mail, limits: limits,
                                                               config: objectStore, requestID: requestID, kind: .eml, mail: .init(text: indexText, html: htmlData), db: db)
                if case .ingested(let id) = outcome { mailDocument = id }
                return outcome
            }
            wholeFailed = result.failed > 0
            if mailDocument == nil { mailDocument = try? await DMSSourceIngest.existingDocument(source: source, key: eml, db: db) }   // Wiederholung: Mail-Dokument gibt es schon
        }
        let linkTarget = mailDocument
        let actor = source.createdBy, tenant = source.tenant
        var index = 0
        for attachment in mail.attachments {
            index += 1
            if attachment.isInline, attachment.hasContentID, attachment.contentType.hasPrefix("image/") { result.skipped += 1; continue }   // eingebettete Bilder (Signaturen, Logos)
            let name = DMSSourceIngest.cleanName(attachment.filename)
            await result.attempt {
                try await DMSSourceIngest.ingest(bytes: attachment.data, filename: name, title: DMSSourceIngest.title(fromFilename: name, fallback: "Mailanhang"),
                                                 itemKey: { DMSSourceIngest.itemKey("mail", messageKey, $0) }, sender: mail.from, header: header, originRef: "mail:\(idRef)#\(index)",
                                                 source: source, ingestSource: .mail, limits: limits, config: objectStore, requestID: requestID,
                                                 afterCreate: linkTarget.map { mailID in { @Sendable attachmentID, tx in
                                                     // Verknüpfung Anhang -> Mail (Art `mail_attachment`), Quelle `system`; in der Transaktion der Aufnahme
                                                     _ = try await LinkService.create(tenant: tenant, actor: actor, body: LinkBody(from_type: "dms.document", from_id: attachmentID, to_type: "dms.document",
                                                                                                                                   to_id: mailID, kind: "mail_attachment", source: "system"), requestID: requestID, on: tx)
                                                 } }, db: db)
            }
        }
        // A whole mail that failed is tried again; one that may not be stored (upload limit) leaves its text.
        if body ?? config.include_body, mailDocument == nil, !wholeFailed { try await ingestBody(mail, into: &result, source: source, limits: limits, objectStore: objectStore, db: db, requestID: requestID) }
        return result
    }

    private static func finish(source: DMSSourceRow, job: ClaimedJob, stats: [String: Int], failure: String?, interval: Int, more: Bool = false, db: any Database, s: any SQLDatabase) async throws {
        let tenant = source.tenant
        // Rückstau bei Fehlern: Intervall * 2^(Folgefehler), höchstens 1 Stunde (Folgefehler = Fehler im letzten Lauf -> grob verdoppeln)
        var computed = more ? 0 : interval
        if failure != nil, !more {
            let previousError = try await s.raw("SELECT last_status = 'error' AS e FROM dms_sources WHERE tenant_id = \(bind: tenant) AND id = \(bind: source.id)").first()?.decode(column: "e", as: Bool?.self) ?? false
            computed = min(3600, interval * ((previousError ?? false) ? 4 : 2))
        }
        // A rule that was changed during this run must see the mail box as it is now, not after the next interval.
        let epoch = try await DMSSources.row(source.id, tenant: tenant, on: s)?.ruleEpoch
        let delay = epoch == source.ruleEpoch ? computed : 0
        _ = try await dmsTransaction(db) { _, t in
            try await DMSSources.record(source.id, tenant: tenant, stats: stats, error: failure, on: t)
            try await DMSSources.schedule(source: source.id, tenant: tenant, delaySeconds: delay, expedite: false, afterJob: job.id, on: t)
            return 0
        }
    }
}
