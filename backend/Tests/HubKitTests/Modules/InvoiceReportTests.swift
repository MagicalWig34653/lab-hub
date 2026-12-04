import XCTVapor
import Fluent
import SQLKit
@testable import HubCore
@testable import HubKit
@testable import HubModuleInvoice

/// WP-R7: Ausgaben (CRUD) und Berichte EÜR/USt über HTTP gegen echtes Postgres (zwei Instanzen). Nur synthetische Daten.
final class InvoiceReportTests: InvoicePaymentTestBase, @unchecked Sendable {

    var expenses: (Setup) -> String { { $0.base + "/expenses" } }

    func expense(_ s: Setup, _ gross: String, rate: String = "19", date: String = "2026-03-11", paid: String? = "2026-03-12", category: String = "office",
                 extra: [String: Any] = [:], via: Application? = nil) async throws -> [String: Any] {
        var body: [String: Any] = ["expense_date": date, "category": category, "gross_amount": gross, "tax_rate": rate, "supplier": "Bürobedarf Muster"]
        if let paid { body["paid_on"] = paid }
        for (k, v) in extra { body[k] = v }
        let r = try await call(via ?? app1, .POST, expenses(s), json: body, token: s.token)
        XCTAssertEqual(r.status, .created, "\(r.json)")
        return r.json
    }

    /// Finalisierte Rechnung mit einer Position netto `net` zum Satz `rate`.
    func taxedInvoice(_ s: Setup, net: String, rate: String, date: String = "2026-03-01", delivery: String? = nil) async throws -> String {
        var extra: [String: Any] = ["issue_date": date, "lines": [["kind": "item", "description": "Leistung", "quantity": "1", "unit_price": net, "tax_rate": rate]]]
        if let delivery { extra["delivery_date"] = delivery }
        return try await invoice(s, net, extra: extra)
    }

    func report(_ s: Setup, _ path: String, via: Application? = nil, token: String? = nil) async throws -> Resp {
        try await call(via ?? app2, .GET, s.base + "/reports/" + path, token: token ?? s.token)
    }

    func sourceIDs(_ r: Resp) -> Set<String> { Set((r.json["sources"] as? [[String: Any]] ?? []).compactMap { ($0["id"] as? String)?.uppercased() }) }
    func sub(_ r: Resp, _ key: String) -> [String: Any] { r.json[key] as? [String: Any] ?? [:] }

    // MARK: AK-R7-5 Ausgaben

    /// AK-R7-5: Ausgaben anlegen, lesen, ändern, löschen; der Server rechnet Netto und Vorsteuer; Prüfungen; Mandantentrennung (404) und Rechte (403).
    func testAKR7_5_ExpensesCrudValidationTenancyAndRights() async throws {
        let s = try await setup()
        let e = try await expense(s, "59.50")
        XCTAssertEqual(num(e["net_amount"]), dec("50.00")); XCTAssertEqual(num(e["tax_amount"]), dec("9.50")); XCTAssertEqual(num(e["gross_amount"]), dec("59.50"))
        XCTAssertEqual(e["category"] as? String, "office"); XCTAssertEqual(e["currency"] as? String, "EUR")
        let id = try XCTUnwrap(e["id"] as? String), one = expenses(s) + "/\(id)"
        let list = try await call(app2, .GET, expenses(s), token: s.token)
        XCTAssertEqual(list.status, .ok); XCTAssertEqual(items(list).count, 1)
        let patched = try await call(app2, .PATCH, one, json: ["paid_on": NSNull(), "tax_amount": "9.49"], token: s.token)
        XCTAssertEqual(patched.status, .ok, "\(patched.json)")
        XCTAssertNil(patched.json["paid_on"] as? String); XCTAssertEqual(num(patched.json["tax_amount"]), dec("9.49")); XCTAssertEqual(num(patched.json["net_amount"]), dec("50.01"))
        XCTAssertEqual(patched.json["rev"] as? Int, 2)
        // Prüfungen
        let base: [String: Any] = ["expense_date": "2026-03-11", "category": "office", "gross_amount": "10.00", "tax_rate": "19"]
        func post(_ change: [String: Any]) async throws -> Resp {
            var b = base; for (k, v) in change { b[k] = v }
            return try await call(app1, .POST, expenses(s), json: b, token: s.token)
        }
        assertField(try await post(["gross_amount": "-1"]), "gross_amount", "invalid")
        assertField(try await post(["gross_amount": 1.5]), "gross_amount", "invalid")
        assertField(try await post(["tax_amount": "10.01"]), "tax_amount", "invalid")
        assertField(try await post(["tax_rate": "0", "tax_amount": "0.50"]), "tax_amount", "invalid")
        assertField(try await post(["category": "yacht"]), "category", "invalid")
        assertField(try await post(["expense_date": "2026-02-30"]), "expense_date", "invalid")
        assertField(try await post(["net_amount": "8.40"]), "net_amount", "unknown_field")
        // Mandantentrennung
        let second = try await call(app1, .POST, "api/v1/tenants", json: ["name": "Zweiter Mandant"], token: s.token)
        let tenantB = try XCTUnwrap(second.json["id"] as? String)
        try await setModule(tenantB, true, by: s.w.alice)
        let foreign = "api/v1/tenants/\(tenantB)/invoice/expenses"
        try await aEq((try await call(app1, .GET, foreign + "/\(id)", token: s.token)).status, .notFound)
        try await aEq((try await call(app1, .PATCH, foreign + "/\(id)", json: ["category": "rent"], token: s.token)).status, .notFound)
        try await aEq((try await call(app1, .DELETE, foreign + "/\(id)", token: s.token)).status, .notFound)
        try await aEq(items(try await call(app1, .GET, foreign, token: s.token)).count, 0)
        let foreignReport = try await call(app1, .GET, "api/v1/tenants/\(tenantB)/invoice/reports/euer?year=2026", token: s.token)
        XCTAssertEqual(foreignReport.status, .ok); XCTAssertEqual(sourceIDs(foreignReport), [])
        // Rechte
        let member = try await addUser("member", handle: "member", tenant: s.w.tenantA, by: s.w.alice)
        let advisor = try await addUser("tax_advisor", handle: "advisor", tenant: s.w.tenantA, by: s.w.alice)
        let viewer = try await addUser("customer_viewer", handle: "viewer", tenant: s.w.tenantA, by: s.w.alice)
        try await aEq((try await call(app1, .GET, one, token: member.token)).status, .ok)
        try await aEq((try await call(app1, .POST, expenses(s), json: base, token: member.token)).status, .forbidden)
        try await aEq((try await call(app1, .PATCH, one, json: ["category": "rent"], token: advisor.token)).status, .forbidden)
        try await aEq((try await call(app1, .GET, one, token: viewer.token)).status, .forbidden)
        try await aEq((try await report(s, "euer?year=2026", token: advisor.token)).status, .ok)
        try await aEq((try await report(s, "vat?period=2026-Q1", token: viewer.token)).status, .forbidden)
        // Löschen
        try await aEq((try await call(app1, .DELETE, one, token: s.token)).status, .noContent)
        try await aEq((try await call(app2, .GET, one, token: s.token)).status, .notFound)
    }

    // MARK: AK-R7-6 EÜR über die API

    /// AK-R7-6: EÜR über HTTP entspricht dem Vektor `euer-basic-standard`; Herkunftsposten sind die echten Zuordnungen und Ausgaben; Jahresgrenze.
    func testAKR7_6_EuerOverHttp() async throws {
        let s = try await setup()
        let doc = try await taxedInvoice(s, net: "100", rate: "19")
        let pid = try await payment(s, "119", on: "2026-03-10")
        let alloc = try await allocate(s, pid, doc, "119")
        XCTAssertEqual(alloc.status, .created, "\(alloc.json)")
        let e1 = try await expense(s, "59.50"), e2 = try await expense(s, "9.50", rate: "0", date: "2026-04-10", paid: "2026-04-10", category: "vat_payment")
        _ = try await expense(s, "11.90", date: "2025-12-30", paid: "2025-12-31")      // Vorjahr
        _ = try await expense(s, "23.80", date: "2026-05-01", paid: nil)               // unbezahlt
        let r = try await report(s, "euer?year=2026")
        XCTAssertEqual(r.status, .ok, "\(r.json)")
        XCTAssertEqual(num(sub(r, "income")["net"]), dec("100")); XCTAssertEqual(num(sub(r, "income")["vat"]), dec("19")); XCTAssertEqual(num(sub(r, "income")["total"]), dec("119"))
        XCTAssertEqual(num(sub(r, "expenses")["net"]), dec("50")); XCTAssertEqual(num(sub(r, "expenses")["input_vat"]), dec("9.50"))
        XCTAssertEqual(num(sub(r, "expenses")["vat_payments"]), dec("9.50")); XCTAssertEqual(num(sub(r, "expenses")["total"]), dec("69"))
        XCTAssertEqual(num(r.json["profit"]), dec("50"))
        XCTAssertEqual((r.json["period"] as? [String: Any])?["from"] as? String, "2026-01-01")
        let allocationID = try XCTUnwrap(((alloc.json["allocations"] as? [[String: Any]])?.first?["id"] as? String)?.uppercased())
        XCTAssertEqual(sourceIDs(r), [allocationID, (e1["id"] as? String ?? "").uppercased(), (e2["id"] as? String ?? "").uppercased()])
        let income = try XCTUnwrap((r.json["sources"] as? [[String: Any]])?.first { $0["kind"] as? String == "allocation" })
        XCTAssertEqual((income["document_id"] as? String)?.uppercased(), doc.uppercased())
        XCTAssertEqual(income["number"] as? String, "RE-0001")
        XCTAssertFalse((income["method"] as? String ?? "").isEmpty, "Rechenweg je Posten")
        XCTAssertFalse((r.json["notes"] as? [String] ?? []).isEmpty, "Annahmen stehen im Bericht")
        // Vorjahr: nur die Ausgabe vom 31.12.2025
        let prior = try await report(s, "euer?period=2025")
        XCTAssertEqual(num(sub(prior, "expenses")["total"]), dec("11.90")); XCTAssertEqual(num(sub(prior, "income")["total"]), 0)
        try await aEq((try await report(s, "euer?year=20x6")).status, .unprocessableEntity)
        try await aEq((try await report(s, "euer")).status, .unprocessableEntity)
    }

    // MARK: AK-R7-7 USt über die API

    /// AK-R7-7: USt-Bericht über HTTP: Soll nach Leistungsdatum, Ist nach Zahlung, Vorsteuer nach Rechnungsdatum, § 19 UStG ohne Steuer und ohne Vorsteuer.
    func testAKR7_7_VatOverHttp() async throws {
        let s = try await setup()
        let period = try await call(app1, .POST, s.base + "/tax-periods", json: ["regime": "small_business", "valid_from": "2026-01-01", "valid_to": "2026-06-30"], token: s.token)
        XCTAssertEqual(period.status, .created, "\(period.json)")
        let small = try await taxedInvoice(s, net: "300", rate: "0", date: "2026-02-01")
        _ = try await expense(s, "23.80", date: "2026-03-01")                                        // § 19: keine Vorsteuer
        let standard = try await taxedInvoice(s, net: "100", rate: "19", date: "2026-11-23", delivery: "2026-10-31")
        let zero = try await taxedInvoice(s, net: "80", rate: "0", date: "2026-10-15")
        let input = try await expense(s, "59.50", date: "2026-11-05", paid: "2026-12-20")
        let pid = try await payment(s, "119", on: "2026-12-01")
        try await aEq((try await allocate(s, pid, standard, "119")).status, .created)

        let q1 = try await report(s, "vat?period=2026-Q1")
        XCTAssertEqual(q1.status, .ok, "\(q1.json)")
        XCTAssertEqual(q1.json["basis"] as? String, "accrual")
        XCTAssertEqual(num(q1.json["small_business_revenue"]), dec("300")); XCTAssertEqual(num(q1.json["input_tax"]), 0); XCTAssertEqual(num(q1.json["output_tax"]), 0)
        XCTAssertTrue(sourceIDs(q1).contains(small.uppercased()))

        let q4 = try await report(s, "vat?period=2026-Q4&basis=accrual")
        let outputs = q4.json["outputs"] as? [[String: Any]] ?? []
        XCTAssertEqual(outputs.count, 1); XCTAssertEqual(num(outputs.first?["rate"]), dec("19"))
        XCTAssertEqual(num(outputs.first?["net"]), dec("100")); XCTAssertEqual(num(outputs.first?["tax"]), dec("19"))
        XCTAssertEqual(num(q4.json["input_tax"]), dec("9.50")); XCTAssertEqual(num(q4.json["payable"]), dec("9.50"))
        XCTAssertEqual(num(q4.json["zero_rate_undecided"]), dec("80"))
        XCTAssertEqual(sourceIDs(q4), [standard.uppercased(), zero.uppercased(), (input["id"] as? String ?? "").uppercased()])
        // Soll: Leistung im Oktober, Rechnung im November
        let october = try await report(s, "vat?period=2026-10")
        XCTAssertEqual(num(october.json["output_tax"]), dec("19"))
        // Ist: Zahlung im Dezember
        let cashNov = try await report(s, "vat?period=2026-11&basis=cash"), cashDec = try await report(s, "vat?period=2026-12&basis=cash")
        XCTAssertEqual(num(cashNov.json["output_tax"]), 0); XCTAssertEqual(num(cashNov.json["input_tax"]), dec("9.50"))
        XCTAssertEqual(num(cashDec.json["output_tax"]), dec("19")); XCTAssertEqual(cashDec.json["basis"] as? String, "cash")
        try await aEq((try await report(s, "vat?period=2026-Q5")).status, .unprocessableEntity)
        try await aEq((try await report(s, "vat?period=2026&basis=soll")).status, .unprocessableEntity)
    }

    // MARK: AK-R7-8 Zwei Instanzen

    /// AK-R7-8: Ausgaben parallel über zwei Instanzen anlegen; der Bericht ist eine reine Berechnung und auf beiden Instanzen gleich.
    func testAKR7_8_TwoInstances() async throws {
        let s = try await setup()
        let rs = try await parallel(10) { i in
            try await self.call(i % 2 == 0 ? self.app1 : self.app2, .POST, self.expenses(s),
                                json: ["expense_date": "2026-07-0\(i % 9 + 1)", "paid_on": "2026-07-10", "category": "travel", "gross_amount": "11.90", "tax_rate": "19"], token: s.token)
        }
        XCTAssertEqual(rs.filter { $0.status == .created }.count, 10)
        let a = try await report(s, "euer?year=2026", via: app1), b = try await report(s, "euer?year=2026", via: app2)
        XCTAssertEqual(num(sub(a, "expenses")["total"]), dec("119")); XCTAssertEqual(num(sub(a, "expenses")["net"]), dec("100"))
        XCTAssertEqual(sub(a, "expenses") as NSDictionary, sub(b, "expenses") as NSDictionary)
        XCTAssertEqual(sourceIDs(a), sourceIDs(b))
    }

    // MARK: AK-R7-9 Migration

    /// AK-R7-9: Migration `invoice_042_expenses` ist Expand-only, rückbaubar und wieder anwendbar.
    func testAKR7_9_MigrationRevertAndReapply() async throws {
        _ = try await world(enable: false)
        try await aEq(try await count("information_schema.tables", where: "table_name = 'invoice_expenses'"), 1)
        try await aEq(try await count("_fluent_migrations", where: "name = 'invoice_042_expenses'"), 1)
        let m = try XCTUnwrap(InvoiceModule().migrations.first { $0.name == "invoice_042_expenses" } as? any AsyncMigration), database = app1.db(.psql)
        try await m.revert(on: database)
        try await aEq(try await count("information_schema.tables", where: "table_name = 'invoice_expenses'"), 0)
        try await m.prepare(on: database)
        try await aEq(try await count("information_schema.tables", where: "table_name = 'invoice_expenses'"), 1)
    }
}
