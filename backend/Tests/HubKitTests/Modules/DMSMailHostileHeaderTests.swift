import XCTVapor
import Fluent
import SQLKit
@testable import HubCore
@testable import HubKit
@testable import HubModuleDMS

// Card 28112A40: whatever a stranger writes into a mail, it must be imported. A mail that fails to store stays unseen,
// is retried forever and, once `max_per_run` of them pile up, keeps every newer mail out.

final class DMSMailHostileHeaderTests: DMSSourceTestBase {
    /// "q̈": one grapheme, two code points, no precomposed form (NFC keeps both). Postgres counts code points.
    static let decomposed = "q\u{308}"

    func mail(from: String = "Billing <billing@example.org>", subject: String = "Unterlagen", messageID: String = "<h1@example.org>",
              body: String = "Guten Tag", attachment: String? = nil) -> Data {
        var lines = ["From: \(from)", "To: mail@example.org", "Subject: \(subject)", "Message-ID: \(messageID)", "Date: Sun, 8 Nov 2026 10:00:00 +0100",
                     "MIME-Version: 1.0", "Content-Type: multipart/mixed; boundary=\"h\"", "", "--h", "Content-Type: text/plain; charset=utf-8", "", body, ""]
        if let attachment {
            lines += ["--h", "Content-Type: application/pdf", "Content-Disposition: attachment; filename=\"\(attachment)\"", "Content-Transfer-Encoding: base64", "",
                      pdf("hostile").base64EncodedString(), ""]
        }
        lines += ["--h--", ""]
        return Data(lines.joined(separator: "\r\n").utf8)
    }

    /// Imports one mail twice, as a whole (.eml) and as the PDF of its text (one source each, a source never stores both), and expects that nothing failed.
    @discardableResult
    func assertImported(_ raw: Data, file: StaticString = #filePath, line: UInt = #line) async throws -> World {
        let w = try await world()
        for (whole, name) in [(true, "Whole"), (false, "Text")] {
            let r = try await call(app1, .POST, base(w.tenantA) + "/sources", json: ["kind": "folder", "name": name, "config": ["path": "scan"]], token: w.alice.token)
            let row = try await DMSSources.row(UUID(uuidString: r.json["id"] as! String)!, tenant: UUID(uuidString: w.tenantA)!, on: sql(app1.db(.psql)))!
            let config = MailSourceConfig(host: "127.0.0.1", port: 993, username: "x", mailbox: "INBOX", processed_mailbox: nil, interval_seconds: 60, include_body: !whole,
                                          sender_contains: nil, subject_contains: nil, max_per_run: 50, keep_mail: whole ? "always" : "never")
            let result = try await DMSMailPoll.process(raw: raw, source: row, config: config, limits: limits(), objectStore: ObjectStoreConfig(kind: .db),
                                                       db: app1.db(.psql), requestID: "card-28112a40")
            XCTAssertEqual(result.failed, 0, "the mail must not stay unseen", file: file, line: line)
            XCTAssertGreaterThan(result.ingested, 0, file: file, line: line)
        }
        return w
    }

    func testNulInSenderAddress() async throws {
        try await assertImported(mail(from: "Billing <bil\u{0}ling@example.org>"))
        try await aEq(try await count("dms_ingest_items", where: "sender = 'billing@example.org'"), 2)
    }

    func testNulFromEncodedWordsInSenderAndSubject() async throws {
        try await assertImported(mail(from: "=?utf-8?Q?bil=00ling@example.org?=", subject: "=?utf-8?Q?Rech=00nung?="))
        try await aEq(try await count("dms_documents", where: "title = 'Rechnung'"), 2)
    }

    func testNulInMessageID() async throws {
        try await assertImported(mail(messageID: "<h\u{0}2@example.org>"))
        try await aEq(try await count("dms_ingest_items", where: "origin_ref LIKE 'mail:<h2@example.org>%'"), 2)
    }

    func testNulInTextKeepsLineBreaks() async throws {
        try await assertImported(mail(body: "Zeile eins\r\nZeile\u{0} zwei"))
        guard try await count("dms_document_texts") > 0 else { return XCTFail("no text stored") }
        let text = try await scalar("SELECT text AS v FROM dms_document_texts LIMIT 1", as: String.self)
        XCTAssertTrue(text.replacingOccurrences(of: "\r", with: "").contains("Zeile eins\nZeile zwei"), text)
    }

    // Guard only: the HTML text extraction already dropped NUL before card 28112A40.
    func testNulFromHTMLEntity() async throws {
        let raw = Data(["From: billing@example.org", "Subject: HTML", "Message-ID: <h3@example.org>", "Content-Type: text/html; charset=utf-8", "",
                        "<p>Guten&#0; Tag</p>", ""].joined(separator: "\r\n").utf8)
        try await assertImported(raw)
    }

    func testLongDecomposedSubject() async throws {
        try await assertImported(mail(subject: String(repeating: Self.decomposed, count: 300)))
        try await aEq(try await count("dms_documents", where: "char_length(title) = 300"), 2)
    }

    func testLongEmojiSubject() async throws {
        try await assertImported(mail(subject: String(repeating: "👨‍👩‍👧", count: 100)))
    }

    func testLongDecomposedAttachmentName() async throws {
        try await assertImported(mail(attachment: String(repeating: Self.decomposed, count: 200) + ".pdf"))
    }

    func testLongDecomposedSenderAndMessageID() async throws {
        let long = String(repeating: Self.decomposed, count: 200)
        try await assertImported(mail(from: "\(long)@example.org", messageID: "<\(long)\(long)@example.org>"))
    }

    /// Imports the .eml with its text and expects the text in the search index (the database has two size limits for it).
    func assertLongTextImported(_ body: String, file: StaticString = #filePath, line: UInt = #line) async throws {
        let w = try await world()
        let r = try await call(app1, .POST, base(w.tenantA) + "/sources", json: ["kind": "folder", "name": "Mail", "config": ["path": "scan"]], token: w.alice.token)
        let row = try await DMSSources.row(UUID(uuidString: r.json["id"] as! String)!, tenant: UUID(uuidString: w.tenantA)!, on: sql(app1.db(.psql)))!
        let config = MailSourceConfig(host: "127.0.0.1", port: 993, username: "x", mailbox: "INBOX", processed_mailbox: nil, interval_seconds: 60, include_body: false,
                                      sender_contains: nil, subject_contains: nil, max_per_run: 50, keep_mail: "always")
        var large = limits(); large.maxUploadBytes = 20_000_000
        let result = try await DMSMailPoll.process(raw: mail(body: body), source: row, config: config, limits: large, objectStore: ObjectStoreConfig(kind: .db),
                                                   db: app1.db(.psql), requestID: "card-28112a40")
        XCTAssertEqual(result.failed, 0, "the mail must not stay unseen", file: file, line: line)
        XCTAssertEqual(result.ingested, 1, file: file, line: line)
        try await aEq(try await count("dms_document_texts", where: "text LIKE '%Unterlagen%' AND text LIKE '%anfang0%'"), 1, "the start of the text is searchable")
    }

    /// Over 3,000,000 characters (column check) and over 1 MB of distinct words (tsvector limit).
    func testVeryLongMailText() async throws {
        try await assertLongTextImported("anfang0 " + (0..<320_000).map { "wort\($0)" }.joined(separator: " "))
    }

    /// Worst case for the tsvector: hyphenated words are indexed whole and in parts, and each letter takes several bytes.
    func testLongHyphenatedMultibyteMailText() async throws {
        try await assertLongTextImported("anfang0 " + (0..<60_000).map { "жжжж\($0)-щщщщ\($0)-юююю\($0)" }.joined(separator: " "))
    }

    /// A rule's title template runs during the import, so its result has to fit the column too.
    func testRuleTitleTemplateFitsTheColumn() {
        let title = DMSRuleEngine.render("{filename}", filename: String(repeating: Self.decomposed, count: 300), match: "", date: nil)
        XCTAssertEqual(title?.unicodeScalars.count, 300)
    }
}
