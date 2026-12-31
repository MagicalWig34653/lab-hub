import XCTVapor
import Fluent
import SQLKit
@testable import HubCore
@testable import HubKit
@testable import HubModuleInvoice

/// Card 4251CA76 (WP-H3): deleting a customer removes the personal details everywhere, only the empty row stays. All data is synthetic.
/// Every detail of a contact carries a marker, so that the whole database can be searched for what is left.
final class InvoiceContactErasureTests: InvoicePaymentTestBase, @unchecked Sendable {
    func details(_ marker: String, iban: String, vat: String? = nil) -> [String: Any] {
        var body: [String: Any] = ["kind": "person", "display_name": "\(marker) Anzeige", "first_name": "\(marker) Vor", "last_name": "\(marker) Nach", "is_customer": true, "is_supplier": true,
                                   "note": "\(marker) Notiz", "aliases": ["\(marker) Alias"], "emails": [["email": "\(marker)@example.org", "label": "\(marker) Büro"]],
                                   "addresses": [["label": "\(marker) Haus", "street": "\(marker)weg 1", "postal_code": "12345", "city": "\(marker)stadt", "country": "DE"]],
                                   "bank_accounts": [["iban": iban, "bic": "COBADEFFXXX", "holder": "\(marker) Inhaber"]]]
        if let vat { body["vat_id"] = vat }
        return body
    }

    func contact(_ s: Setup, _ body: [String: Any], key: String? = nil) async throws -> String {
        let r = try await call(app1, .POST, contacts(s), json: body, token: s.token, headers: key.map { ["Idempotency-Key": $0] } ?? [:])
        XCTAssertEqual(r.status, .created, "\(r.json)")
        return r.json["id"] as? String ?? ""
    }
    func contacts(_ s: Setup) -> String { "api/v1/tenants/\(s.w.tenantA)/contacts" }
    func merge(_ s: Setup, _ source: String, into target: String) async throws {
        try await aEq(try await call(app1, .POST, contacts(s) + "/\(target)/merge", json: ["source_id": source], token: s.token).status, .ok)
    }

    /// Tables with a row that contains one of the texts in any column.
    func tables(with texts: String...) async throws -> [String] {
        let names = try await db.raw("SELECT table_name AS t FROM information_schema.tables WHERE table_schema = current_schema() AND table_type = 'BASE TABLE' ORDER BY 1").all()
            .map { try $0.decode(column: "t", as: String.self) }
        var hits: [String] = []
        for name in names where try await count(name, where: texts.map { "\(name)::text ILIKE '%\($0)%'" }.joined(separator: " OR ")) > 0 { hits.append(name) }
        return hits
    }

    func testDeletedCustomerLeavesNoDetailsAnywhere() async throws {
        let s = try await setup()
        let ibans = ["DE89370400440532013000", "DE02120300000000202051", "DE75512108001245126199"]
        let target = try await contact(s, details("Zaunhof", iban: ibans[0], vat: "DE123456789"), key: "c-target")
        let first = try await contact(s, details("Altbach", iban: ibans[1]), key: "c-first"), second = try await contact(s, details("Mittelau", iban: ibans[2]))
        // Another customer whose stored answer names the first one as a possible duplicate; it stays complete.
        var neighbour = details("Nachbar", iban: "DE12500105170648489890"); neighbour["vat_id"] = "DE123456789"
        let other = try await contact(s, neighbour, key: "c-other")

        let finished = try await invoice(s, extra: ["contact_id": target])
        let before = try await call(app1, .GET, s.docs + "/\(finished)", token: s.token)
        let open = try await draft(s, extra: ["contact_id": target])
        let preview = try await call(app1, .POST, s.docs + "/\(open)/preview", json: [String: Any](), token: s.token)
        XCTAssertTrue((200..<300).contains(Int(preview.status.code)), "\(preview.json)")
        let order = try await draft(s, kind: "order_confirmation")
        try await aEq(try await finalize(s, order).status, .ok)
        let foreign = try await call(app1, .POST, s.base + "/foreign-orders", json: ["document_id": order, "supplier_id": target, "what": "Flyer"], token: s.token, headers: ["Idempotency-Key": "fo"])
        XCTAssertEqual(foreign.status, .created, "\(foreign.json)")

        // A chain: first into second, second into the target.
        try await merge(s, first, into: second); try await merge(s, second, into: target)
        let markers = ["Zaunhof", "Altbach", "Mittelau"]
        try await aEq(try await tables(with: "Altbach").isEmpty, false)

        // Two people delete at the same time on two instances: one does it, the other finds nothing.
        let path = contacts(s) + "/\(target)", token = s.token
        let answers = try await parallel(2) { i in try await self.call(i == 0 ? self.app1 : self.app2, .DELETE, path, token: token) }
        XCTAssertEqual(answers.map { Int($0.status.code) }.sorted(), [204, 404])

        // Only the finished invoice keeps its own copy of the recipient.
        for text in ["Altbach", "Mittelau"] + ibans { try await aEq(try await tables(with: text), [], text) }
        try await aEq(try await tables(with: "Zaunhof"), ["invoice_documents"])
        try await aEq(try await count("invoice_documents", where: "invoice_documents::text ILIKE '%Zaunhof%' AND id <> '\(finished)'"), 0)
        let after = try await call(app2, .GET, s.docs + "/\(finished)", token: s.token)
        for field in ["number", "content_hash", "gross_total"] { XCTAssertEqual(after.json[field] as? String, before.json[field] as? String, field) }
        XCTAssertNotNil(before.json["content_hash"] as? String)
        XCTAssertEqual(after.json["recipient"] as? NSDictionary, before.json["recipient"] as? NSDictionary)

        // The empty rows stay, for the merged ones too, and nobody can open them.
        for id in [target, first, second] {
            try await aEq(try await count("contacts", where: """
                id = '\(id)' AND display_name = 'Gelöschter Kontakt' AND deleted_at IS NOT NULL AND first_name IS NULL AND last_name IS NULL AND company_name IS NULL AND vat_id IS NULL AND note IS NULL
                """), 1, id)
            try await aEq(try await call(app2, .GET, contacts(s) + "/\(id)", token: s.token).status, .notFound)
        }
        for marker in markers { try await aEq(items(try await call(app1, .GET, contacts(s) + "?q=\(marker)", token: s.token)).count, 0, marker) }

        // Repeating the request that created the contact neither returns the details nor creates it again.
        let replay = try await call(app2, .POST, contacts(s), json: details("Zaunhof", iban: ibans[0], vat: "DE123456789"), token: s.token, headers: ["Idempotency-Key": "c-target"])
        XCTAssertEqual(replay.status, .notFound); XCTAssertEqual(replay.problemCode, "not_found")
        // The neighbour is untouched, also in its stored answer.
        let kept = try await call(app2, .POST, contacts(s), json: neighbour, token: s.token, headers: ["Idempotency-Key": "c-other"])
        XCTAssertEqual(kept.status, .created); XCTAssertEqual(kept.json["id"] as? String, other); XCTAssertEqual(kept.json["note"] as? String, "Nachbar Notiz")
        for table in ["contact_addresses", "contact_emails", "contact_bank_accounts", "contact_aliases"] { try await aEq(try await count(table, where: "contact_id = '\(other)'"), 1, table) }
    }

    /// What was deleted before this version is erased once by the migrations, with everything merged into it.
    func testEarlierDeletionsAreErasedByTheMigration() async throws {
        let s = try await setup(), database = app1.db(.psql)
        let migrations: [any AsyncMigration] = [CreateContactErasure(), CreateInvoiceContactErasure()]
        for m in migrations.reversed() { try await m.revert(on: database) }
        let old = try await contact(s, details("Zaunhof", iban: "DE89370400440532013000", vat: "DE123456789"), key: "c-old")
        let source = try await contact(s, details("Altbach", iban: "DE02120300000000202051"))
        let active = try await contact(s, details("Nachbar", iban: "DE12500105170648489890"))
        try await merge(s, source, into: old)
        try await db.raw("UPDATE contacts SET deleted_at = '2026-12-01T10:00:00Z' WHERE id = \(bind: UUID(uuidString: old)!)").run()
        try await aEq(try await tables(with: "Zaunhof").contains("contacts"), true)

        for m in migrations { try await m.prepare(on: database) }
        try await aEq(try await tables(with: "Zaunhof", "Altbach", "DE89370400440532013000", "DE02120300000000202051"), [])
        try await aEq(try await count("contacts", where: "display_name = 'Gelöschter Kontakt' AND deleted_at = '2026-12-01T10:00:00Z' AND id IN ('\(old)', '\(source)')"), 2)
        try await aEq(try await call(app1, .GET, contacts(s) + "/\(active)", token: s.token).json["note"] as? String, "Nachbar Notiz")
        for m in migrations { try await m.prepare(on: database) }  // a repeated attempt after a broken off update works
    }

    /// A repeated takeover from another program does not bring a deleted customer back, also not one merged away before.
    func testTakeoverDoesNotBringDeletedCustomersBack() async throws {
        let s = try await setup()
        let customers: [[String: Any]] = [["origin_ref": "old:1", "name": "Zaunhof GmbH", "note": "Zaunhof Notiz", "emails": [["email": "zaunhof@example.org"]]], ["origin_ref": "old:2", "name": "Altbach GmbH"]]
        func takeOver(_ app: Application) async throws -> [String: Any] {
            let r = try await call(app, .POST, s.base + "/takeover", json: ["format": "lab-hub-master-data", "version": 1, "dry_run": false, "customers": customers], token: s.token)
            XCTAssertEqual(r.status, .ok, "\(r.json)")
            return r.json["customers"] as? [String: Any] ?? [:]
        }
        try await aEq(try await takeOver(app1)["created"] as? Int, 2)
        let target = try await scalar("SELECT id::text AS v FROM contacts WHERE display_name = 'Zaunhof GmbH'", as: String.self)
        try await merge(s, try await scalar("SELECT id::text AS v FROM contacts WHERE display_name = 'Altbach GmbH'", as: String.self), into: target)
        try await aEq(try await call(app1, .DELETE, contacts(s) + "/\(target)", token: s.token).status, .noContent)
        let rows = try await count("contacts")
        let again = try await takeOver(app2)
        XCTAssertEqual(again["present"] as? Int, 2); XCTAssertEqual(again["created"] as? Int, 0)
        try await aEq(try await count("contacts"), rows)
        try await aEq(try await tables(with: "Zaunhof", "Altbach"), [])
    }
}
