import Foundation
import Fluent
import SQLKit
import HubCore

// Card 46E0D83B: documents as a source of reminders. Deadlines come only from recognised facts (or a person's own due date); what is missing
// is never guessed. The texts of the calculation are shown to people, therefore German.

/// The recognised facts of one document that deadlines are built from.
struct DMSDeadlineInput {
    var kind: String
    var facts: [ExtractedFact]
    /// A person's own due date wins over the recognised one.
    var ownDueDate: String?
    var text: String?
}

enum DMSDeadlines {
    static func detect(_ input: DMSDeadlineInput, document: UUID, today: String) -> [DetectedDeadline] {
        var out: [DetectedDeadline] = []
        func add(_ kind: ReminderKind, _ date: String, _ fact: ExtractedFact?, _ steps: [ReminderStep]) {
            guard date >= today, !out.contains(where: { $0.deadline == date && $0.kind != .cancellation }) else { return }
            out.append(DetectedDeadline(recordID: document, kind: kind, deadline: date, evidence: evidence(fact, input.text, steps)))
        }
        if let c = cancellation(input, today: today) {
            out.append(DetectedDeadline(recordID: document, kind: .cancellation, deadline: c.deadline, evidence: evidence(c.fact, input.text, c.steps)))
        }
        for f in input.facts where f.type == FactType.objectionDeadline.rawValue {
            guard let date = ReminderDay.date(f.value) else { continue }
            // A derived date (notice date plus period) says so in its reason.
            add(.objection, f.value, f, [f.confidence <= 0.5 ? ReminderStep("Berechnung", f.reason) : ReminderStep("Einspruchsfrist", ReminderDay.german(date))])
        }
        if input.kind != DocumentKind.contract.rawValue {
            if let own = input.ownDueDate, let date = ReminderDay.date(own) {
                add(.payment, own, nil, [ReminderStep("Von Hand eingetragen", ReminderDay.german(date))])
            } else if let f = input.facts.filter({ $0.type == FactType.dueDate.rawValue && $0.value >= today }).min(by: { $0.value < $1.value }),
                      let date = ReminderDay.date(f.value) {
                add(.payment, f.value, f, [ReminderStep("Zahlungsfrist", ReminderDay.german(date))])
            }
        }
        for f in input.facts where f.type == FactType.deadline.rawValue {
            guard let date = ReminderDay.date(f.value) else { continue }
            add(.deadline, f.value, f, [ReminderStep("Frist", ReminderDay.german(date))])
        }
        return out
    }

    private static func evidence(_ fact: ExtractedFact?, _ text: String?, _ steps: [ReminderStep]) -> ReminderEvidence {
        guard let source = fact?.source else { return ReminderEvidence(steps: steps) }
        var page: Int?
        // Page breaks are only known when the text keeps them (form feed, as pdftotext writes it).
        if let text, text.contains("\u{0C}") {
            let ns = text as NSString
            page = ns.substring(to: min(source.offset, ns.length)).components(separatedBy: "\u{0C}").count
        }
        return ReminderEvidence(excerpt: source.excerpt, offset: source.offset, page: page, steps: steps)
    }

    // MARK: Cancellation

    private struct Period {
        let count: Int, unit: Character
        init?(_ iso: String) {
            guard iso.hasPrefix("P"), let unit = iso.last, "DWMY".contains(unit), let n = Int(iso.dropFirst().dropLast()), n > 0, n <= 999 else { return nil }
            count = n; self.unit = unit
        }
        var text: String {
            let one = count == 1
            let name = switch unit { case "D": one ? "Tag" : "Tage"; case "W": one ? "Woche" : "Wochen"; case "M": one ? "Monat" : "Monate"; default: one ? "Jahr" : "Jahre" }
            return "\(count) \(name)"
        }
        /// `sign` 1 forwards, -1 backwards. In months and years the last day of a month stays the last day of a month.
        func shift(_ date: Date, _ sign: Int) -> Date {
            switch unit {
            case "D": return ReminderDay.adding(days: sign * count, to: date)
            case "W": return ReminderDay.adding(days: sign * count * 7, to: date)
            default:
                let months = sign * count * (unit == "Y" ? 12 : 1)
                guard ReminderDay.isLastOfMonth(date) else { return ReminderDay.adding(months: months, to: date) }
                let firstOfNext = ReminderDay.adding(days: 1, to: date)
                return ReminderDay.adding(days: -1, to: ReminderDay.adding(months: months, to: firstOfNext))
            }
        }
    }

    private static func cancellation(_ input: DMSDeadlineInput, today: String) -> (deadline: String, fact: ExtractedFact, steps: [ReminderStep])? {
        func first(_ type: FactType) -> ExtractedFact? { input.facts.first { $0.type == type.rawValue } }
        guard let noticeFact = first(.noticePeriod), let notice = Period(noticeFact.value), let now = ReminderDay.date(today) else { return nil }
        var steps: [ReminderStep] = []
        let start = first(.periodStart).flatMap { ReminderDay.date($0.value) }
        if let start { steps.append(ReminderStep("Beginn", ReminderDay.german(start))) }
        var end: Date
        if let e = first(.periodEnd).flatMap({ ReminderDay.date($0.value) }) {
            end = e
            steps.append(ReminderStep("Laufzeit", "endet am \(ReminderDay.german(end))"))
        } else if let start, let term = first(.term).flatMap({ Period($0.value) }) {
            end = ReminderDay.adding(days: -1, to: term.unit == "D" || term.unit == "W"
                ? term.shift(start, 1) : ReminderDay.adding(months: term.count * (term.unit == "Y" ? 12 : 1), to: start))
            steps.append(ReminderStep("Laufzeit", "\(term.text), endet am \(ReminderDay.german(end))"))
        } else { return nil }

        var last = notice.shift(end, -1)
        if last < now {
            guard first(.autoRenewal)?.value == "true", let renewal = renewal(first(.autoRenewal), input.text) else { return nil }
            var rounds = 0
            while last < now, rounds < 200 {
                end = renewal.shift(end, 1)
                last = notice.shift(end, -1)
                rounds += 1
            }
            guard last >= now else { return nil }
            steps.append(ReminderStep("Verlängerung", "um \(renewal.text) bis \(ReminderDay.german(end))"))
        }
        steps.append(ReminderStep("Kündigungsfrist", "\(notice.text) vor dem Ende"))
        steps.append(ReminderStep("Letzter Tag", ReminderDay.german(last)))
        return (ReminderDay.text(last), noticeFact, steps)
    }

    private static let renewalBy = try! NSRegularExpression(pattern: "(?<![\\p{L}])(um|for|by)\\s{1,3}(?:jeweils\\s{1,3})?", options: [.caseInsensitive])

    /// The length of a renewal, only if the sentence of the renewal names it ("verlängert sich um 12 Monate").
    private static func renewal(_ fact: ExtractedFact?, _ text: String?) -> Period? {
        guard let source = fact?.source, let text else { return nil }
        let ns = text as NSString
        guard source.offset < ns.length else { return nil }
        var window = ns.substring(with: NSRange(location: source.offset, length: min(160, ns.length - source.offset)))
        if let end = window.range(of: "[.!?](\\s|$)", options: .regularExpression) { window = String(window[..<end.lowerBound]) }
        let sentence = window as NSString
        for m in renewalBy.matches(in: window, range: NSRange(location: 0, length: sentence.length)) {
            let after = m.range.location + m.range.length
            let rest = NSRange(location: after, length: sentence.length - after)
            if let hit = ExtractionParsers.durations(sentence, range: rest).first, hit.range.location - after <= 2 { return Period(hit.iso) }
        }
        return nil
    }

    // MARK: Source

    static let recordType = "dms.document"

    static let source = ReminderSource(type: recordType, readPermission: "dms.document.read", writePermission: "dms.document.update",
        records: { tenant, ids, s in
            var out: [UUID: ReminderRecord] = [:]
            for r in try await s.raw("""
                SELECT d.id, d.title, c.display_name AS sender FROM dms_documents d
                LEFT JOIN contacts c ON c.tenant_id = d.tenant_id AND c.id = d.correspondent_id AND c.deleted_at IS NULL
                WHERE d.tenant_id = \(bind: tenant) AND d.id = ANY(\(bind: ids)::uuid[]) AND d.trashed_at IS NULL
                """).all() {
                out[try r.decode(column: "id", as: UUID.self)] = ReminderRecord(title: try r.decode(column: "title", as: String.self),
                                                                                detail: try r.decode(column: "sender", as: String?.self))
            }
            return out
        },
        deadlines: { tenant, record, today, s in
            // Only documents that can have a deadline from today on are read. A filed record of another module keeps its dates there.
            let rows = try await s.raw("""
                SELECT d.id, e.kind, e.facts::text AS facts, c.due_date::text AS own_due FROM dms_documents d
                JOIN dms_extractions e ON e.tenant_id = d.tenant_id AND e.document_id = d.id
                LEFT JOIN dms_corrections c ON c.tenant_id = d.tenant_id AND c.document_id = d.id
                WHERE d.tenant_id = \(bind: tenant) AND d.trashed_at IS NULL AND (\(bind: record)::uuid IS NULL OR d.id = \(bind: record)::uuid)
                  AND NOT EXISTS (SELECT 1 FROM document_filings f WHERE f.tenant_id = d.tenant_id AND f.document_id = d.id)
                  AND (c.due_date >= \(bind: today)::text::date OR jsonb_path_exists(e.facts,
                        '$[*] ? (@.type == "notice_period" || ((@.type == "due_date" || @.type == "deadline" || @.type == "objection_deadline") && @.value >= $today))',
                        jsonb_build_object('today', \(bind: today)::text)))
                ORDER BY d.created_at DESC, d.id LIMIT 2000
                """).all()
            var out: [DetectedDeadline] = []
            for r in rows {
                let id = try r.decode(column: "id", as: UUID.self)
                let facts = (try? JSONDecoder().decode([ExtractedFact].self, from: Data(try r.decode(column: "facts", as: String.self).utf8))) ?? []
                var input = DMSDeadlineInput(kind: try r.decode(column: "kind", as: String.self), facts: facts,
                                             ownDueDate: try r.decode(column: "own_due", as: String?.self))
                if facts.contains(where: { $0.type == FactType.noticePeriod.rawValue }) {
                    input.text = try await s.raw("SELECT text FROM dms_document_texts WHERE tenant_id = \(bind: tenant) AND document_id = \(bind: id) ORDER BY version DESC LIMIT 1")
                        .first()?.decode(column: "text", as: String.self)
                }
                out += detect(input, document: id, today: today)
            }
            return out
        })
}

/// A purged document takes its reminders with it: titles and passages are copies of its content. Expand-only (one trigger).
struct CreateDMSReminderCleanup: AsyncMigration {
    let name = "dms_062_reminder_cleanup"

    func prepare(on db: any Database) async throws {
        try await run(db, [
            """
            CREATE OR REPLACE FUNCTION dms_remove_reminders() RETURNS trigger LANGUAGE plpgsql AS $$
            BEGIN
              DELETE FROM reminders WHERE tenant_id = OLD.tenant_id AND record_type = 'dms.document' AND record_id = OLD.id;
              RETURN OLD;
            END $$
            """,
            "CREATE TRIGGER dms_documents_remove_reminders AFTER DELETE ON dms_documents FOR EACH ROW EXECUTE FUNCTION dms_remove_reminders()"])
    }

    func revert(on db: any Database) async throws {
        try await run(db, ["DROP TRIGGER dms_documents_remove_reminders ON dms_documents", "DROP FUNCTION dms_remove_reminders()"])
    }
}
