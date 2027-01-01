import XCTVapor
import SQLKit
@testable import HubCore
@testable import HubKit
@testable import HubModuleDMS

// Card 7FD9FC8C: mail programs may embed a document (`Content-Disposition: inline` with a Content-ID); only embedded images
// (signatures, logos) are left out. The generated PDF of the mail text uses the WinAnsi characters of its font. All data is made up.

final class DMSMailInlineTests: DMSSourceTestBase {
    func embeddedMail(_ parts: [(name: String, type: String, data: Data)]) -> Data {
        var lines = ["From: billing@example.org", "To: mail@example.org", "Subject: Unterlagen", "Message-ID: <inline-1@example.org>", "MIME-Version: 1.0",
                     "Content-Type: multipart/related; boundary=\"r\"", "", "--r", "Content-Type: text/plain; charset=utf-8", "", "Guten Tag", ""]
        for (n, part) in parts.enumerated() {
            lines += ["--r", "Content-Type: \(part.type); name=\"\(part.name)\"", "Content-Disposition: inline; filename=\"\(part.name)\"", "Content-ID: <part\(n)@example.org>",
                      "Content-Transfer-Encoding: base64", "", part.data.base64EncodedString()]
        }
        lines += ["--r--", ""]
        return Data(lines.joined(separator: "\r\n").utf8)
    }

    func testInlinePDFWithContentIDBecomesADocumentAndInlineImageDoesNot() async throws {
        let w = try await world()
        let r = try await call(app1, .POST, base(w.tenantA) + "/sources", json: ["kind": "folder", "name": "Mail", "config": ["path": "scan"]], token: w.alice.token)
        let row = try await DMSSources.row(UUID(uuidString: r.json["id"] as! String)!, tenant: UUID(uuidString: w.tenantA)!, on: sql(app1.db(.psql)))!
        let config = MailSourceConfig(host: "127.0.0.1", port: 993, username: "x", mailbox: "INBOX", processed_mailbox: nil, interval_seconds: 60, include_body: false,
                                      sender_contains: nil, subject_contains: nil, max_per_run: 50, keep_mail: "never")
        let raw = embeddedMail([("rechnung.pdf", "application/pdf", pdf("inline")), ("logo.png", "image/png", png("logo"))])
        let result = try await DMSMailPoll.process(raw: raw, source: row, config: config, limits: limits(), objectStore: ObjectStoreConfig(kind: .db),
                                                   db: app1.db(.psql), requestID: "card-7fd9fc8c")
        XCTAssertEqual(result.ingested, 1)
        XCTAssertEqual(result.skipped, 1)
        XCTAssertEqual(result.failed, 0)
        try await aEq(try await count("dms_documents"), 1)
        try await aEq(try await count("dms_documents", where: "title = 'rechnung'"), 1)
    }
}

final class DMSMailBodyPDFTests: XCTestCase {
    func testEuroDashAndGermanQuotesAreWrittenAsWinAnsi() {
        let pdf = MailBodyPDF.render(subject: nil, from: nil, date: nil, body: "Betrag 12,00 € – „Miete“ ‚Mai‘ für (Büro) \u{4E16}")
        XCTAssertNotNil(pdf.range(of: Data("12,00 ".utf8) + Data([0x80, 0x20, 0x96, 0x20, 0x84]) + Data("Miete".utf8) + Data([0x93, 0x20, 0x82]) + Data("Mai".utf8) + Data([0x91])),
                        "euro sign, dash and quotes")
        XCTAssertNotNil(pdf.range(of: Data("f".utf8) + Data([0xFC]) + Data("r \\(B".utf8) + Data([0xFC]) + Data("ro\\) ?".utf8)), "umlauts, brackets, unknown characters")
    }
}
