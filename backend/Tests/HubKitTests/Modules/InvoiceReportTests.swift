import XCTVapor
import Fluent
import SQLKit
@testable import HubCore
@testable import HubKit
@testable import HubModuleInvoice

/// WP-R7: Ausgaben (CRUD) und Berichte EÜR/USt über HTTP gegen echtes Postgres (zwei Instanzen). Nur synthetische Daten.
final class InvoiceReportTests: InvoicePaymentTestBase, @unchecked Sendable {

    static let creditNoteHint = "Gutschriften stehen im Zeitraum der ursprünglichen Leistung. Bei einem späteren Nachlass oder einer Rückzahlung gehört die Minderung in den Zeitraum dieser Änderung (§ 17 UStG). Bitte vor der Voranmeldung prüfen."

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

    // MARK: WP-R7 Rest

    func testAKR7_17_TenantVatBasisOverHttp() async throws {
        let s = try await setup()
        let settings = s.base + "/settings/reporting"
        let defaults = try await call(app2, .GET, settings, token: s.token)
        XCTAssertEqual(defaults.status, .ok)
        XCTAssertEqual(defaults.json["vat_basis"] as? String, "accrual")
        let updated = try await call(app1, .PUT, settings, json: [
            "vat_basis": "cash", "vat_valid_from": "2026-01-01"
        ], token: s.token)
        XCTAssertEqual(updated.status, .ok, "\(updated.json)")
        let read = try await call(app2, .GET, settings, token: s.token)
        XCTAssertEqual(read.json["vat_valid_from"] as? String, "2026-01-01")

        let oldInvoice = try await taxedInvoice(s, net: "100", rate: "19", date: "2025-12-10")
        let newInvoice = try await taxedInvoice(s, net: "200", rate: "19", date: "2026-01-15")
        let oldPayment = try await payment(s, "119", on: "2026-02-01")
        let newPayment = try await payment(s, "238", on: "2026-02-01")
        try await aEq((try await allocate(s, oldPayment, oldInvoice, "119")).status, .created)
        try await aEq((try await allocate(s, newPayment, newInvoice, "238")).status, .created)
        let december = try await report(s, "vat?period=2025-12")
        XCTAssertEqual(december.json["basis"] as? String, "accrual")
        XCTAssertEqual(num(december.json["output_tax"]), dec("19"))
        let january = try await report(s, "vat?period=2026-01")
        XCTAssertEqual(january.json["basis"] as? String, "cash")
        XCTAssertEqual(num(january.json["output_tax"]), 0)
        let february = try await report(s, "vat?period=2026-02")
        XCTAssertEqual(num(february.json["output_tax"]), dec("38"))
        let comparison = try await report(s, "vat?period=2026-01&basis=accrual")
        XCTAssertEqual(num(comparison.json["output_tax"]), dec("38"))

        // The credit note period hint applies to accrual taxation only, and not to the income report.
        func hints(_ r: Resp) -> Int { (r.json["notes"] as? [String] ?? []).filter { $0 == Self.creditNoteHint }.count }
        XCTAssertEqual(hints(december), 1)
        XCTAssertEqual((december.json["notes"] as? [String])?.first, Self.creditNoteHint)
        XCTAssertEqual(hints(comparison), 1)
        XCTAssertEqual(hints(january), 0)
        try await aEq(hints(try await report(s, "euer?year=2026")), 0)
        var headers = HTTPHeaders()
        headers.bearerAuthorization = BearerAuthorization(token: s.token)
        for (path, expected) in [("vat?period=2025-12", true), ("vat?period=2026-01", false)] {
            try await app2.test(.GET, s.base + "/reports/" + path + "&format=csv", headers: headers) { response async throws in
                XCTAssertEqual(String(decoding: response.body.readableBytesView, as: UTF8.self).contains(Self.creditNoteHint), expected, path)
            }
        }

        let member = try await addUser("member", handle: "report-member", tenant: s.w.tenantA, by: s.w.alice)
        try await aEq((try await call(app2, .PUT, settings, json: ["vat_basis": "accrual"], token: member.token)).status, .forbidden)
        let other = try await call(app1, .POST, "api/v1/tenants", json: ["name": "Zweiter Mandant"], token: s.token)
        let tenantID = try XCTUnwrap(other.json["id"] as? String)
        try await setModule(tenantID, true, by: s.w.alice)
        let otherSettings = try await call(app2, .GET, base(tenantID) + "/settings/reporting", token: s.token)
        XCTAssertEqual(otherSettings.json["vat_basis"] as? String, "accrual")
        let invalid = try await call(app1, .PUT, settings, json: [
            "vat_basis": "cash", "vat_valid_from": "2026-02-01"
        ], token: s.token)
        assertField(invalid, "vat_valid_from", "invalid")
    }

    func testAKR7_18_ManualYearOnlyChangesEuerOverHttp() async throws {
        let s = try await setup()
        let doc = try await taxedInvoice(s, net: "100", rate: "19", date: "2025-12-20")
        let pid = try await payment(s, "119", on: "2026-01-10", extra: ["assigned_year": 2025])
        try await aEq((try await allocate(s, pid, doc, "119")).status, .created)
        let moved = try await expense(s, "12", rate: "0", date: "2025-12-30", paid: "2026-01-10",
                                      category: "vat_payment", extra: ["assigned_year": 2025])
        let rent = try await expense(s, "23.80", date: "2026-01-01", paid: "2025-12-22",
                                     category: "rent", extra: ["assigned_year": 2026])
        _ = try await expense(s, "8", rate: "0", date: "2025-12-30", paid: "2026-01-03")
        let prior = try await report(s, "euer?year=2025")
        let current = try await report(s, "euer?year=2026")
        XCTAssertEqual(num(sub(prior, "income")["total"]), dec("119"))
        XCTAssertEqual(num(sub(prior, "expenses")["vat_payments"]), dec("12"))
        XCTAssertEqual(num(sub(current, "income")["total"]), 0)
        XCTAssertEqual(num(sub(current, "expenses")["total"]), dec("31.80"))
        let source = try XCTUnwrap((prior.json["sources"] as? [[String: Any]])?.first { $0["kind"] as? String == "allocation" })
        XCTAssertEqual(source["date"] as? String, "2026-01-10")
        XCTAssertEqual(source["assigned_year"] as? Int, 2025)
        XCTAssertTrue((source["method"] as? String ?? "").contains("2025"))

        let currentVat = try await report(s, "vat?period=2026-01&basis=cash")
        XCTAssertEqual(num(currentVat.json["output_tax"]), dec("19"))
        XCTAssertEqual(num(currentVat.json["input_tax"]), dec("3.80"))
        let movedID = try XCTUnwrap(moved["id"] as? String)
        let invalid = try await call(app2, .PATCH, expenses(s) + "/" + movedID, json: ["paid_on": "2026-01-11"], token: s.token)
        assertField(invalid, "assigned_year", "invalid")
        let rentID = try XCTUnwrap(rent["id"] as? String)
        let cleared = try await call(app2, .PATCH, expenses(s) + "/" + rentID, json: ["assigned_year": NSNull()], token: s.token)
        XCTAssertEqual(cleared.status, .ok)
        let after = try await report(s, "euer?year=2025")
        XCTAssertEqual(num(sub(after, "expenses")["total"]), dec("35.80"))
        let invalidPayment = try await call(app1, .POST, s.payments, json: [
            "paid_on": "2025-12-21", "amount": "10", "assigned_year": 2026
        ], token: s.token)
        assertField(invalidPayment, "assigned_year", "invalid")
    }

    func testAKR7_24_ExistingPaymentCanBeAssignedWithoutChangingTheBooking() async throws {
        let s = try await setup()
        let doc = try await taxedInvoice(s, net: "100", rate: "19", date: "2025-12-10")
        let paymentID = try await payment(s, "119", on: "2026-01-03")
        try await aEq((try await allocate(s, paymentID, doc, "119")).status, .created)
        let path = s.payments + "/" + paymentID + "/assigned-year"
        let initial = try await report(s, "euer?year=2026")
        XCTAssertEqual(num(sub(initial, "income")["total"]), dec("119"))

        let member = try await addUser("member", handle: "payment-year-member", tenant: s.w.tenantA, by: s.w.alice)
        try await aEq((try await call(app2, .PUT, path, json: ["assigned_year": 2025], token: member.token)).status, .forbidden)
        let other = try await call(app1, .POST, "api/v1/tenants", json: ["name": "Zweiter Mandant"], token: s.token)
        let tenantID = try XCTUnwrap(other.json["id"] as? String)
        try await setModule(tenantID, true, by: s.w.alice)
        try await aEq((try await call(app2, .PUT, base(tenantID) + "/payments/" + paymentID + "/assigned-year",
                                     json: ["assigned_year": 2025], token: s.token)).status, .notFound)
        let invalid = try await call(app2, .PUT, path, json: ["assigned_year": 2024], token: s.token)
        assertField(invalid, "assigned_year", "invalid")

        let feedPath = s.base + "/sync/changes?kinds=payment"
        let before = try await call(app1, .GET, feedPath, token: s.token)
        let cursor = try XCTUnwrap(before.json["next_cursor"] as? String)
        let moved = try await call(app2, .PUT, path, json: ["assigned_year": 2025], token: s.token)
        XCTAssertEqual(moved.status, .ok)
        XCTAssertEqual(moved.json["assigned_year"] as? Int, 2025)
        XCTAssertEqual(moved.json["paid_on"] as? String, "2026-01-03")
        XCTAssertEqual(num(moved.json["amount"]), dec("119"))
        XCTAssertEqual((moved.json["allocations"] as? [Any])?.count, 1)
        let delta = try await call(app1, .GET, feedPath + "&cursor=" + cursor, token: s.token)
        XCTAssertEqual(items(delta).count, 1)
        XCTAssertEqual((items(delta).first?["data"] as? [String: Any])?["assigned_year"] as? Int, 2025)
        let prior = try await report(s, "euer?year=2025", via: app1)
        XCTAssertEqual(num(sub(prior, "income")["total"]), dec("119"))
        let cash = try await report(s, "vat?period=2026-01&basis=cash", via: app1)
        XCTAssertEqual(num(cash.json["output_tax"]), dec("19"))

        try await aEq((try await call(app1, .PUT, path, json: ["assigned_year": NSNull()], token: s.token)).status, .ok)
        let cleared = try await report(s, "euer?year=2026")
        XCTAssertEqual(num(sub(cleared, "income")["total"]), dec("119"))
    }

    func testAKR7_19_GwgAndPoolByAcquisitionYearOverHttp() async throws {
        let s = try await setup()
        let settings = s.base + "/settings/reporting"
        let updated = try await call(app1, .PUT, settings, json: [
            "vat_basis": "accrual", "gwg_limit": "300.00", "pool_years": [2026]
        ], token: s.token)
        XCTAssertEqual(updated.status, .ok, "\(updated.json)")
        let invalid = try await call(app1, .PUT, settings, json: [
            "vat_basis": "accrual", "gwg_limit": "800.01"
        ], token: s.token)
        assertField(invalid, "gwg_limit", "invalid")

        _ = try await expense(s, "500", rate: "0", date: "2025-01-01", paid: nil, extra: ["useful_life_years": 10])
        _ = try await expense(s, "1000", rate: "0", date: "2026-12-01", paid: nil, extra: ["useful_life_years": 10])
        _ = try await expense(s, "250", rate: "0", date: "2026-12-01", paid: nil, extra: ["useful_life_years": 10])
        let prior = try await report(s, "euer?year=2025")
        XCTAssertEqual(num(sub(prior, "expenses")["depreciation"]), dec("50"))
        let current = try await report(s, "euer?year=2026")
        XCTAssertEqual(num(sub(current, "expenses")["depreciation"]), dec("250"))
        XCTAssertEqual(num(sub(current, "expenses")["net"]), dec("250"))
        let next = try await report(s, "euer?year=2030")
        XCTAssertEqual(num(sub(next, "expenses")["depreciation"]), dec("250"))
        let later = try await report(s, "euer?year=2031")
        XCTAssertEqual(num(sub(later, "expenses")["depreciation"]), dec("50"))
    }

    func testAKR7_20_ReportExportOverHttp() async throws {
        let s = try await setup()
        _ = try await expense(s, "23.80", extra: ["reference": "=MUSTER", "supplier": "Muster, \"Büro\""])
        let path = s.base + "/reports/euer?year=2026&format=csv"
        var headers = HTTPHeaders()
        headers.bearerAuthorization = BearerAuthorization(token: s.token)
        try await app2.test(.GET, path, headers: headers) { response async throws in
            XCTAssertEqual(response.status, .ok)
            XCTAssertTrue(response.headers.first(name: .contentType)?.hasPrefix("text/csv") == true)
            XCTAssertTrue(response.headers.first(name: .contentDisposition)?.contains(".csv") == true)
            let csv = String(decoding: response.body.readableBytesView, as: UTF8.self)
            XCTAssertTrue(csv.contains("expenses.total"))
            XCTAssertTrue(csv.contains("23.80"))
            XCTAssertTrue(csv.contains("'=MUSTER"))
            XCTAssertTrue(csv.contains("Muster, \"\"Büro\"\""))
        }
        let unknown = try await report(s, "euer?year=2026&format=unknown")
        assertField(unknown, "format", "invalid")
        let viewer = try await addUser("customer_viewer", handle: "export-viewer", tenant: s.w.tenantA, by: s.w.alice)
        try await aEq((try await report(s, "euer?year=2026&format=csv", token: viewer.token)).status, .forbidden)
    }

    func testAKR7_22_ReportPDFOverHttp() async throws {
        let s = try await setup()
        _ = try await expense(s, "23.80")
        let requested = try await call(app1, .POST, s.base + "/reports/euer/pdf?year=2026", token: s.token)
        XCTAssertEqual(requested.status, .accepted)
        let id = try XCTUnwrap(requested.json["id"] as? String)
        let path = s.base + "/reports/pdf/" + id
        try await aEq((try await call(app2, .GET, path, token: s.token)).problemCode, "render_pending")

        let other = try await call(app1, .POST, "api/v1/tenants", json: ["name": "Zweiter Mandant"], token: s.token)
        let tenantID = try XCTUnwrap(other.json["id"] as? String)
        try await setModule(tenantID, true, by: s.w.alice)
        try await aEq((try await call(app2, .GET, base(tenantID) + "/reports/pdf/" + id, token: s.token)).status, .notFound)
        let viewer = try await addUser("customer_viewer", handle: "pdf-viewer", tenant: s.w.tenantA, by: s.w.alice)
        try await aEq((try await call(app1, .POST, s.base + "/reports/euer/pdf?year=2026", token: viewer.token)).status, .forbidden)
        try await aEq((try await call(app2, .GET, path, token: viewer.token)).status, .forbidden)

        let invoiceID = try await taxedInvoice(s, net: "100", rate: "19")
        let credit = try await creditNote(s, invoiceID)
        let creditID = try XCTUnwrap(credit.json["id"] as? String, "\(credit.json)")
        try await aEq((try await finalize(s, creditID)).status, .ok)
        _ = try await taxedInvoice(s, net: "250", rate: "19", date: "2026-04-02")
        let vat = try await call(app2, .POST, s.base + "/reports/vat/pdf?period=2026", token: s.token)
        XCTAssertEqual(vat.status, .accepted)
        let vatID = try XCTUnwrap(vat.json["id"] as? String)

        try await RenderFixtures.requireTools()
        let tools = RenderFixtures.tools
        let config = ["RENDER_TYPST": tools.typst, "RENDER_FONT_DIR": tools.fontDirectory, "RENDER_TMPDIR": tools.tempRoot]
        let kind = "invoice.report_pdf"
        let handlers = InvoiceModule().jobHandlers(environment: config)
        let handler = try XCTUnwrap(handlers[kind])
        let worker = JobWorker(db: try sql(app1.db(.psql)), kinds: [kind], handlers: [kind: handler], leaseSeconds: 60,
                               pollInterval: .milliseconds(50), retryBackoffSeconds: 0, logger: Logger(label: "test.report-pdf"))
        let run = Task { await worker.run() }
        defer { worker.requestShutdown() }
        var completed: Int64 = 0
        for _ in 0..<200 {
            completed = try await count("jobs", where: "kind = 'invoice.report_pdf' AND state = 'done'")
            let failed = try await count("jobs", where: "kind = 'invoice.report_pdf' AND state = 'failed_permanent'")
            if completed == 2 || failed > 0 { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        worker.requestShutdown()
        await run.value
        XCTAssertEqual(completed, 2)

        var headers = HTTPHeaders()
        headers.bearerAuthorization = BearerAuthorization(token: s.token)
        let reports = [(path, "Einnahmenüberschussrechnung", "23.80", "euer-report.pdf"),
                       (s.base + "/reports/pdf/" + vatID, "Umsatzsteuerbericht", "47.50", "ust-report.pdf")]
        for (download, title, amount, filename) in reports {
            try await app2.test(.GET, download, headers: headers) { response async throws in
                XCTAssertEqual(response.status, .ok)
                XCTAssertEqual(response.headers.first(name: .contentType), "application/pdf")
                XCTAssertTrue(response.headers.first(name: .contentDisposition)?.contains(".pdf") == true)
                XCTAssertEqual(String(decoding: response.body.readableBytesView.prefix(5), as: UTF8.self), "%PDF-")
                let dir = try RenderFixtures.scratch()
                defer { try? FileManager.default.removeItem(at: dir) }
                let pdf = Data(buffer: response.body)
                try pdf.write(to: dir.appendingPathComponent("euer.pdf"))
                if let output = RenderFixtures.environment["LH_RENDER_OUT"] {
                    try FileManager.default.createDirectory(atPath: output, withIntermediateDirectories: true)
                    try pdf.write(to: URL(fileURLWithPath: output).appendingPathComponent(filename))
                }
                let result = try await ToolProcess.run("pdftotext", ["euer.pdf", "-"], workDir: dir, timeout: 10)
                XCTAssertEqual(result.exitCode, 0)
                XCTAssertTrue(result.stdout.contains(title))
                XCTAssertTrue(result.stdout.contains(amount))
                let flat = result.stdout.split(whereSeparator: \.isWhitespace).joined(separator: " ")
                XCTAssertEqual(flat.contains(Self.creditNoteHint), title == "Umsatzsteuerbericht", title)
            }
        }
    }

    func testAKR7_21_ExpenseAndPaymentCursorsOverHttp() async throws {
        let s = try await setup()
        for day in ["2026-01-11", "2026-01-12", "2026-01-13"] {
            _ = try await expense(s, "12", date: day)
            _ = try await payment(s, "12", on: day)
        }
        for path in [expenses(s), s.payments] {
            let first = try await call(app1, .GET, path + "?limit=2", token: s.token)
            XCTAssertEqual(items(first).count, 2)
            let cursor = try XCTUnwrap(first.json["next_cursor"] as? String)
            let second = try await call(app2, .GET, path + "?limit=2&cursor=" + cursor, token: s.token)
            XCTAssertEqual(items(second).count, 1)
            XCTAssertNil(second.json["next_cursor"] as? String)
            let ids = (items(first) + items(second)).compactMap { $0["id"] as? String }
            XCTAssertEqual(Set(ids).count, 3)
        }
    }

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
        try await CreateInvoiceReportingSettings().revert(on: database)
        try await CreateInvoiceExpenseUsefulLife().revert(on: database)
        try await CreateInvoiceExpenseReverseCharge().revert(on: database)
        try await m.revert(on: database)
        try await aEq(try await count("information_schema.tables", where: "table_name = 'invoice_expenses'"), 0)
        try await m.prepare(on: database)
        try await CreateInvoiceExpenseReverseCharge().prepare(on: database)
        try await CreateInvoiceExpenseUsefulLife().prepare(on: database)
        try await CreateInvoiceReportingSettings().prepare(on: database)
        try await aEq(try await count("information_schema.tables", where: "table_name = 'invoice_expenses'"), 1)
    }

    // MARK: Nachforderung (Abnahme f-b2d17cd9)

    /// Nachforderung 1 und 3: Skonto über HTTP. Soll korrigiert Entgelt und USt im Zeitraum der Zahlung (§ 17 UStG), Ist und EÜR zählen nur den Zufluss.
    /// Ausgabeposten nennen Lieferant, Belegnummer und Revision. Mit `LABHUB_REPORT_EVIDENCE=<Datei>` wird die Q2-Antwort als Nachweis gespeichert.
    func testAKR7_13_SkontoAndExpenseSourcesOverHttp() async throws {
        let s = try await setup()
        let doc = try await invoice(s, "100", extra: ["issue_date": "2026-03-25", "skonto_percent": "2", "skonto_days": 14,
                                                       "lines": [["kind": "item", "description": "Beratung", "quantity": "1", "unit_price": "100", "tax_rate": "19"]]])
        let pid = try await payment(s, "116.62", on: "2026-04-05")
        let alloc = try await allocate(s, pid, doc, "116.62", extra: ["skonto_amount": "2.38"])
        XCTAssertEqual(alloc.status, .created, "\(alloc.json)")
        _ = try await expense(s, "59.50", date: "2026-04-10", paid: "2026-04-12", extra: ["reference": "R-2026-041"])

        let q1 = try await report(s, "vat?period=2026-Q1")
        XCTAssertEqual(num(q1.json["output_tax"]), dec("19"))
        let q2 = try await report(s, "vat?period=2026-Q2")
        XCTAssertEqual(q2.status, .ok, "\(q2.json)")
        XCTAssertEqual(num(q2.json["output_tax"]), dec("-0.38")); XCTAssertEqual(num(q2.json["input_tax"]), dec("9.50")); XCTAssertEqual(num(q2.json["payable"]), dec("-9.88"))
        let sources = q2.json["sources"] as? [[String: Any]] ?? []
        let skonto = sources.first { $0["kind"] as? String == "allocation" }
        XCTAssertTrue((skonto?["method"] as? String ?? "").contains("Skonto"), "\(skonto ?? [:])")
        XCTAssertEqual(num(skonto?["net"]), dec("-2.00")); XCTAssertEqual(num(skonto?["tax"]), dec("-0.38")); XCTAssertEqual(skonto?["number"] as? String, "RE-0001")
        let ex = sources.first { $0["kind"] as? String == "expense" }
        XCTAssertEqual(ex?["supplier"] as? String, "Bürobedarf Muster"); XCTAssertEqual(ex?["number"] as? String, "R-2026-041"); XCTAssertEqual(ex?["rev"] as? Int, 1)
        XCTAssertTrue((q2.json["notes"] as? [String] ?? []).contains { $0.contains("Skonto") })
        XCTAssertTrue((q2.json["notes"] as? [String] ?? []).contains { $0.hasPrefix("Nicht enthalten") })

        let year = try await report(s, "vat?period=2026"), cash = try await report(s, "vat?period=2026-Q2&basis=cash"), euer = try await report(s, "euer?year=2026")
        XCTAssertEqual(num(year.json["output_tax"]), dec("18.62")); XCTAssertEqual(num(cash.json["output_tax"]), dec("18.62"))
        XCTAssertEqual(num(sub(euer, "income")["total"]), dec("116.62"))

        if let path = ProcessInfo.processInfo.environment["LABHUB_REPORT_EVIDENCE"], !path.isEmpty {
            let data = try JSONSerialization.data(withJSONObject: q2.json, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
            try data.write(to: URL(fileURLWithPath: path))
        }
    }

    /// Nit: Ein Zeitraum ohne Daten liefert Nullsummen, leere Posten und trotzdem die Annahmen.
    func testAKR7_14_EmptyPeriodOverHttp() async throws {
        let s = try await setup()
        let e = try await report(s, "euer?year=2025")
        XCTAssertEqual(e.status, .ok, "\(e.json)")
        XCTAssertEqual(num(sub(e, "income")["total"]), 0); XCTAssertEqual(num(sub(e, "expenses")["total"]), 0); XCTAssertEqual(num(e.json["profit"]), 0)
        XCTAssertEqual((e.json["sources"] as? [Any])?.count, 0); XCTAssertEqual((e.json["expense_categories"] as? [Any])?.count, 0)
        let v = try await report(s, "vat?period=2025-Q1")
        XCTAssertEqual(v.status, .ok, "\(v.json)")
        XCTAssertEqual((v.json["outputs"] as? [Any])?.count, 0); XCTAssertEqual(num(v.json["payable"]), 0); XCTAssertEqual((v.json["sources"] as? [Any])?.count, 0)
        XCTAssertFalse((v.json["notes"] as? [String] ?? []).isEmpty)
    }

    /// Nachforderung 3: Das Audit hält Beträge, Satz, Daten, Kategorie und Revision je Änderung fest (vorher und nachher, kein Freitext).
    /// Damit lässt sich ein früher abgerufener Berichtswert auch nach PATCH oder DELETE nachvollziehen.
    func testAKR7_15_ExpenseAuditKeepsAmounts() async throws {
        let s = try await setup()
        let id = (try await expense(s, "59.50", extra: ["reference": "R-1"]))["id"] as? String ?? ""
        let one = expenses(s) + "/\(id)"
        try await aEq((try await call(app1, .PATCH, one, json: ["gross_amount": "119.00"], token: s.token)).status, .ok)
        try await aEq((try await call(app1, .DELETE, one, token: s.token)).status, .noContent)
        func meta(_ action: String) async throws -> [String: Any] {
            let text = try await scalar("SELECT meta::text AS v FROM audit_log WHERE action = '\(action)' AND upper(subject_id) = '\(id.uppercased())'", as: String.self)
            return (try JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] ?? [:]
        }
        let created = try await meta("invoice.expense.created")
        XCTAssertEqual(created["gross_amount"] as? String, "59.50"); XCTAssertEqual(created["tax_amount"] as? String, "9.50")
        XCTAssertEqual(created["tax_rate"] as? String, "19"); XCTAssertEqual(created["expense_date"] as? String, "2026-03-11")
        XCTAssertEqual(created["paid_on"] as? String, "2026-03-12"); XCTAssertEqual(created["category"] as? String, "office"); XCTAssertEqual(created["rev"] as? Int, 1)
        let updated = try await meta("invoice.expense.updated")
        XCTAssertEqual(updated["old_gross_amount"] as? String, "59.50"); XCTAssertEqual(updated["gross_amount"] as? String, "119.00")
        XCTAssertEqual(updated["old_tax_amount"] as? String, "9.50"); XCTAssertEqual(updated["tax_amount"] as? String, "19.00")
        XCTAssertEqual(updated["old_rev"] as? Int, 1); XCTAssertEqual(updated["rev"] as? Int, 2)
        let deleted = try await meta("invoice.expense.deleted")
        XCTAssertEqual(deleted["old_gross_amount"] as? String, "119.00"); XCTAssertEqual(deleted["old_expense_date"] as? String, "2026-03-11"); XCTAssertEqual(deleted["old_rev"] as? Int, 2)
        for m in [created, updated, deleted] { XCTAssertNil(m["supplier"]); XCTAssertNil(m["reference"]); XCTAssertNil(m["old_supplier"]) }
    }

    // MARK: WP-R7b (1) Rückzahlungen und Erstattungen

    /// Rechnung 140,40 (19 % und 7 %, 01.02.), bezahlt am 10.02., Gutschrift -70,20 vom 01.03. (Daten wie Vektor `euer-refund-and-tax-refund`).
    func refundCase(_ s: Setup) async throws -> (invoice: String, credit: String, allocation: String) {
        let doc = try await invoice(s, extra: ["issue_date": "2026-02-01", "lines": [
            ["kind": "item", "description": "Beratung", "quantity": "1", "unit_price": "100", "tax_rate": "19"],
            ["kind": "item", "description": "Buch", "quantity": "1", "unit_price": "20", "tax_rate": "7"]]])
        let pid = try await payment(s, "140.40", on: "2026-02-10")
        let paid = try await allocate(s, pid, doc, "140.40")
        XCTAssertEqual(paid.status, .created, "\(paid.json)")
        let cn = try await creditNote(s, doc)
        XCTAssertEqual(cn.status, .created, "\(cn.json)")
        let credit = cn.json["id"] as? String ?? ""
        let patch = try await call(app1, .PATCH, s.docs + "/\(credit)", json: ["issue_date": "2026-03-01", "lines": [
            ["kind": "item", "description": "Nachlass Beratung", "quantity": "-1", "unit_price": "50", "tax_rate": "19"],
            ["kind": "item", "description": "Nachlass Buch", "quantity": "-1", "unit_price": "10", "tax_rate": "7"]]], token: s.token)
        XCTAssertEqual(patch.status, .ok, "\(patch.json)")
        try await aEq((try await finalize(s, credit)).status, .ok)
        let allocation = ((paid.json["allocations"] as? [[String: Any]])?.first?["id"] as? String ?? "").uppercased()
        return (doc, credit, allocation)
    }

    func allocationID(_ r: Resp) -> String { (((r.json["allocations"] as? [[String: Any]])?.last?["id"] as? String) ?? "").uppercased() }

    /// AK-R7b-2: Rückzahlung an den Kunden (Zahlung mit `direction: out`, zugeordnet zur Gutschrift) und Erstattung des Finanzamts (`kind: tax_refund`) über HTTP:
    /// EÜR, USt Ist und Soll wie die Vektoren; Grenzen (nur auf finale Gutschriften, höchstens der Gutschriftbetrag, kein Skonto, Erstattungen nie zuordenbar);
    /// der Saldo der Rechnung ist nach der Rückzahlung ausgeglichen.
    func testAKR7b_2_RefundsAndTaxRefundsOverHttp() async throws {
        let s = try await setup()
        let (doc, credit, a1) = try await refundCase(s)
        // Rückzahlungen
        let out1 = try await payment(s, "35.10", on: "2026-03-05", extra: ["direction": "out"])
        let out2 = try await payment(s, "35.10", on: "2026-04-02", extra: ["direction": "out"])
        let read = try await call(app2, .GET, s.payments + "/\(out1)", token: s.token)
        XCTAssertEqual(read.json["direction"] as? String, "out"); XCTAssertEqual(read.json["kind"] as? String, "customer")
        assertField(try await allocate(s, out1, doc, "35.10"), "document_id", "not_a_credit_note")
        assertField(try await allocate(s, out1, credit, "35.10", extra: ["skonto_amount": "1.00"]), "skonto_amount", "skonto_not_allowed")
        let r1 = try await allocate(s, out1, credit, "35.10"), r2 = try await allocate(s, out2, credit, "35.10", via: app2)
        XCTAssertEqual(r1.status, .created, "\(r1.json)"); XCTAssertEqual(r2.status, .created, "\(r2.json)")
        let out3 = try await payment(s, "0.01", on: "2026-04-03", extra: ["direction": "out"])
        assertField(try await allocate(s, out3, credit, "0.01"), "amount", "exceeds_refundable")
        let inbound = try await payment(s, "10.00", on: "2026-04-03")
        assertField(try await allocate(s, inbound, credit, "10.00"), "document_id", "not_an_invoice")
        // Erstattung des Finanzamts
        let refund = try await payment(s, "120.00", on: "2026-03-20", extra: ["kind": "tax_refund"])
        let refundRead = try await call(app2, .GET, s.payments + "/\(refund)", token: s.token)
        XCTAssertEqual(refundRead.json["kind"] as? String, "tax_refund"); XCTAssertEqual(refundRead.json["direction"] as? String, "in")
        assertField(try await allocate(s, refund, doc, "1.00"), "kind", "not_allocatable")
        assertField(try await call(app1, .POST, s.payments, json: ["amount": "5.00", "paid_on": "2026-03-20", "kind": "tax_refund", "direction": "out"], token: s.token), "kind", "invalid")
        assertField(try await call(app1, .POST, s.payments, json: ["amount": "5.00", "paid_on": "2026-03-20", "direction": "sideways"], token: s.token), "direction", "invalid")
        let open = items(try await call(app1, .GET, s.payments + "?unassigned=true", token: s.token)).compactMap { ($0["id"] as? String)?.uppercased() }
        XCTAssertFalse(open.contains(refund.uppercased()), "Erstattung ist keine offene Kundenzahlung")
        // Saldo: bezahlt 140,40, gutgeschrieben 70,20, zurückgezahlt 70,20
        let b = try await balance(s, doc)
        XCTAssertEqual(num(b["refunded"]), dec("70.20")); XCTAssertEqual(num(b["total_balance"]), 0); XCTAssertEqual(b["payment_status"] as? String, "settled")
        // Berichte
        let euer = try await report(s, "euer?year=2026")
        XCTAssertEqual(euer.status, .ok, "\(euer.json)")
        XCTAssertEqual(num(sub(euer, "income")["net"]), dec("60")); XCTAssertEqual(num(sub(euer, "income")["vat"]), dec("10.20"))
        XCTAssertEqual(num(sub(euer, "income")["tax_refunds"]), dec("120")); XCTAssertEqual(num(sub(euer, "income")["total"]), dec("190.20"))
        XCTAssertEqual(num(euer.json["profit"]), dec("190.20"))
        XCTAssertEqual(sourceIDs(euer), [a1, allocationID(r1), allocationID(r2), refund.uppercased()])
        let taxRefundSource = (euer.json["sources"] as? [[String: Any]])?.first { $0["bucket"] as? String == "tax_refund" }
        XCTAssertEqual(taxRefundSource?["kind"] as? String, "payment"); XCTAssertEqual(num(taxRefundSource?["amount"]), dec("120"))
        let q1 = try await report(s, "vat?period=2026-Q1&basis=cash"), q2 = try await report(s, "vat?period=2026-Q2&basis=cash")
        let soll = try await report(s, "vat?period=2026-Q1")
        XCTAssertEqual(num(q1.json["output_tax"]), dec("15.30")); XCTAssertEqual(sourceIDs(q1), [a1, allocationID(r1)])
        XCTAssertEqual(num(q2.json["output_tax"]), dec("-5.10")); XCTAssertEqual(num(q2.json["payable"]), dec("-5.10"))
        XCTAssertEqual(num(soll.json["output_tax"]), dec("10.20")); XCTAssertEqual(sourceIDs(soll), [doc.uppercased(), credit.uppercased()])
        let gaps = (euer.json["notes"] as? [String] ?? []).first { $0.hasPrefix("Nicht enthalten") } ?? ""
        XCTAssertFalse(gaps.contains("Rückzahlung")); XCTAssertFalse(gaps.contains("Erstattung"))
    }

    /// AK-R7b-3: Die Datenbank erzwingt die Grenzen auch am Dienst vorbei; parallele Rückzahlungen über zwei Instanzen übersteigen nie die Gutschrift.
    func testAKR7b_3_RefundInvariantsAndTwoInstances() async throws {
        let s = try await setup()
        let (doc, credit, _) = try await refundCase(s)
        let outs = [try await payment(s, "35.10", on: "2026-03-05", extra: ["direction": "out"]), try await payment(s, "35.10", on: "2026-03-06", extra: ["direction": "out"]),
                    try await payment(s, "35.10", on: "2026-03-07", extra: ["direction": "out"])]
        let rs = try await parallel(3) { i in try await self.allocate(s, outs[i], credit, "35.10", via: i % 2 == 0 ? self.app1 : self.app2) }
        XCTAssertEqual(rs.filter { $0.status == .created }.count, 2, "\(rs.map(\.json))")
        let refund = try await payment(s, "50.00", on: "2026-03-20", extra: ["kind": "tax_refund"])
        let t = s.w.tenantA, u = s.w.alice.userID
        func insert(_ pid: String, _ target: String, _ amount: String) -> String {
            "INSERT INTO invoice_payment_allocations (tenant_id, payment_id, document_id, amount, confirmed_by) VALUES ('\(t)', '\(pid)', '\(target)', \(amount), '\(u)')"
        }
        let spare = try await payment(s, "10.00", on: "2026-03-08", extra: ["direction": "out"])
        await expectSQLFailure(insert(refund, doc, "1"))                 // Erstattung nie zuordenbar
        await expectSQLFailure(insert(spare, doc, "1"))                  // Rückzahlung nur auf Gutschriften
        await expectSQLFailure(insert(spare, credit, "0.01"))            // Gutschrift schon voll zurückgezahlt
        await expectSQLFailure("INSERT INTO invoice_payments (tenant_id, paid_on, amount, currency, created_by, direction, kind) VALUES ('\(t)', '2026-03-01', 1, 'EUR', '\(u)', 'out', 'tax_refund')")
        await expectSQLFailure("UPDATE invoice_payments SET direction = 'in' WHERE id = '\(spare)'")
    }

    /// AK-R7b-4: Migration `invoice_043_payment_direction` ist Expand-only, rückbaubar und wieder anwendbar.
    func testAKR7b_4_PaymentDirectionMigrationRevertAndReapply() async throws {
        _ = try await world(enable: false)
        let columns = "table_name = 'invoice_payments' AND column_name IN ('direction', 'kind')"
        try await aEq(try await count("information_schema.columns", where: columns), 2)
        let m = try XCTUnwrap(InvoiceModule().migrations.first { $0.name == "invoice_043_payment_direction" } as? any AsyncMigration), database = app1.db(.psql)
        try await m.revert(on: database)
        try await aEq(try await count("information_schema.columns", where: columns), 0)
        try await m.prepare(on: database)
        try await aEq(try await count("information_schema.columns", where: columns), 2)
    }

    // MARK: WP-R7b (2) § 13b UStG

    /// AK-R7b-6: Ausgabe mit `reverse_charge: true` über HTTP: Server rechnet die Steuer nach § 13b auf den Nettobetrag (netto = Brutto = gezahlter Betrag);
    /// USt-Bericht mit Steuer nach § 13b und gleicher Vorsteuer, unter § 19 ohne Vorsteuer; EÜR zählt nur den gezahlten Betrag. Prüfungen, Audit.
    func testAKR7b_6_ReverseChargeOverHttp() async throws {
        let s = try await setup()
        let rc = try await expense(s, "1000.00", date: "2026-02-10", paid: "2026-02-20", category: "services", extra: ["reverse_charge": true])
        XCTAssertEqual(rc["reverse_charge"] as? Bool, true)
        XCTAssertEqual(num(rc["tax_amount"]), dec("190")); XCTAssertEqual(num(rc["net_amount"]), dec("1000")); XCTAssertEqual(num(rc["gross_amount"]), dec("1000"))
        let plain = try await expense(s, "59.50", date: "2026-02-11", paid: "2026-02-12")
        XCTAssertEqual(plain["reverse_charge"] as? Bool, false)
        // Prüfungen: § 13b braucht einen Steuersatz und ist keine USt-Zahlung
        let base: [String: Any] = ["expense_date": "2026-02-10", "category": "services", "gross_amount": "100.00", "tax_rate": "19", "reverse_charge": true]
        func post(_ change: [String: Any]) async throws -> Resp {
            var b = base; for (k, v) in change { b[k] = v }
            return try await call(app1, .POST, expenses(s), json: b, token: s.token)
        }
        assertField(try await post(["tax_rate": "0"]), "tax_rate", "invalid")
        assertField(try await post(["category": "vat_payment"]), "reverse_charge", "invalid")
        assertField(try await post(["reverse_charge": "yes"]), "reverse_charge", "invalid")
        // Umschalten per PATCH rechnet die Steuer neu
        let id = try XCTUnwrap(plain["id"] as? String)
        let patched = try await call(app2, .PATCH, expenses(s) + "/\(id)", json: ["reverse_charge": true, "gross_amount": "50.00"], token: s.token)
        XCTAssertEqual(patched.status, .ok, "\(patched.json)")
        XCTAssertEqual(num(patched.json["tax_amount"]), dec("9.50")); XCTAssertEqual(num(patched.json["net_amount"]), dec("50"))
        let back = try await call(app1, .PATCH, expenses(s) + "/\(id)", json: ["reverse_charge": false, "gross_amount": "59.50"], token: s.token)
        XCTAssertEqual(num(back.json["tax_amount"]), dec("9.50")); XCTAssertEqual(num(back.json["net_amount"]), dec("50"))
        // USt Q1: Steuer nach § 13b 190, Vorsteuer 190 + 9,50
        let q1 = try await report(s, "vat?period=2026-Q1")
        XCTAssertEqual(q1.status, .ok, "\(q1.json)")
        XCTAssertEqual(num(sub(q1, "reverse_charge")["net"]), dec("1000")); XCTAssertEqual(num(sub(q1, "reverse_charge")["tax"]), dec("190"))
        XCTAssertEqual(num(q1.json["input_tax"]), dec("199.50")); XCTAssertEqual(num(q1.json["payable"]), dec("-9.50"))
        let buckets = (q1.json["sources"] as? [[String: Any]] ?? []).filter { ($0["id"] as? String)?.uppercased() == (rc["id"] as? String)?.uppercased() }.compactMap { $0["bucket"] as? String }
        XCTAssertEqual(Set(buckets), ["reverse_charge", "input"])
        // EÜR: gezahlter Betrag ohne Vorsteuer
        let euer = try await report(s, "euer?year=2026")
        XCTAssertEqual(num(sub(euer, "expenses")["net"]), dec("1050")); XCTAssertEqual(num(sub(euer, "expenses")["input_vat"]), dec("9.50"))
        XCTAssertEqual(num(sub(euer, "expenses")["total"]), dec("1059.50"))
        // § 19 UStG: Steuer nach § 13b ohne Vorsteuer
        let period = try await call(app1, .POST, s.base + "/tax-periods", json: ["regime": "small_business", "valid_from": "2026-07-01", "valid_to": "2026-12-31"], token: s.token)
        XCTAssertEqual(period.status, .created, "\(period.json)")
        _ = try await expense(s, "500.00", date: "2026-08-05", paid: nil, category: "services", extra: ["reverse_charge": true])
        let q3 = try await report(s, "vat?period=2026-Q3&basis=cash")
        XCTAssertEqual(num(sub(q3, "reverse_charge")["tax"]), dec("95")); XCTAssertEqual(num(q3.json["input_tax"]), 0); XCTAssertEqual(num(q3.json["payable"]), dec("95"))
        let gaps = (q3.json["notes"] as? [String] ?? []).first { $0.hasPrefix("Nicht enthalten") } ?? ""
        XCTAssertFalse(gaps.contains("13b"))
        // Audit hält das Merkmal fest
        let meta = try await scalar("SELECT (meta->>'reverse_charge') || '/' || (meta->>'old_reverse_charge') AS v FROM audit_log WHERE action = 'invoice.expense.updated' AND upper(subject_id) = '\(id.uppercased())' ORDER BY id LIMIT 1", as: String.self)
        XCTAssertEqual(meta, "true/false")
    }

    /// AK-R7b-7: Migration `invoice_044_expense_reverse_charge` ist Expand-only, rückbaubar und wieder anwendbar; die Datenbank verbietet § 13b ohne Satz.
    func testAKR7b_7_ReverseChargeMigrationAndInvariant() async throws {
        let s = try await setup()
        let t = s.w.tenantA
        await expectSQLFailure("INSERT INTO invoice_expenses (tenant_id, expense_date, category, gross_amount, tax_rate, tax_amount, reverse_charge) VALUES ('\(t)', '2026-01-01', 'services', 100, 0, 0, true)")
        await expectSQLFailure("INSERT INTO invoice_expenses (tenant_id, expense_date, category, gross_amount, tax_rate, tax_amount, reverse_charge) VALUES ('\(t)', '2026-01-01', 'vat_payment', 100, 19, 19, true)")
        let column = "table_name = 'invoice_expenses' AND column_name = 'reverse_charge'"
        try await aEq(try await count("information_schema.columns", where: column), 1)
        let m = try XCTUnwrap(InvoiceModule().migrations.first { $0.name == "invoice_044_expense_reverse_charge" } as? any AsyncMigration), database = app1.db(.psql)
        try await m.revert(on: database)
        try await aEq(try await count("information_schema.columns", where: column), 0)
        try await m.prepare(on: database)
        try await aEq(try await count("information_schema.columns", where: column), 1)
    }

    // MARK: WP-R7b (3) AfA/GWG

    /// AK-R7b-9: Ausgabe als Anlagegut (`useful_life_years`) über HTTP: EÜR mit AfA-Zeile `expenses.depreciation` im Anschaffungsjahr und in Folgejahren
    /// (auch ohne Datum im Zeitraum), GWG voll im Anschaffungsjahr, Vorsteuer im Zahljahr. Prüfungen, PATCH, Audit.
    func testAKR7b_9_DepreciationOverHttp() async throws {
        let s = try await setup()
        let asset = try await expense(s, "1785.00", date: "2026-04-15", paid: "2026-04-20", extra: ["useful_life_years": 3])
        XCTAssertEqual(asset["useful_life_years"] as? Int, 3)
        XCTAssertEqual(num(asset["net_amount"]), dec("1500"))
        let gwg = try await expense(s, "952.00", date: "2026-05-10", paid: "2026-05-10", extra: ["useful_life_years": 5])
        let plain = try await expense(s, "59.50", date: "2026-05-11", paid: "2026-05-12")
        XCTAssertTrue(plain["useful_life_years"] is NSNull, "\(plain)")
        // Prüfungen: Nutzungsdauer 1 bis 50 Jahre, nicht für USt-Zahlungen
        let base: [String: Any] = ["expense_date": "2026-04-15", "category": "office", "gross_amount": "1785.00", "tax_rate": "19", "useful_life_years": 3]
        func post(_ change: [String: Any]) async throws -> Resp {
            var b = base; for (k, v) in change { b[k] = v }
            return try await call(app1, .POST, expenses(s), json: b, token: s.token)
        }
        assertField(try await post(["useful_life_years": 0]), "useful_life_years", "invalid")
        assertField(try await post(["useful_life_years": 51]), "useful_life_years", "invalid")
        assertField(try await post(["useful_life_years": "3"]), "useful_life_years", "invalid")
        assertField(try await post(["category": "vat_payment"]), "useful_life_years", "invalid")
        // EÜR 2026: GWG 800 + gewöhnliche Ausgabe 50 netto, Vorsteuer 285 + 152 + 9,50, AfA 1500 × 9 / 36 = 375
        let y26 = try await report(s, "euer?year=2026")
        XCTAssertEqual(y26.status, .ok, "\(y26.json)")
        XCTAssertEqual(num(sub(y26, "expenses")["net"]), dec("850")); XCTAssertEqual(num(sub(y26, "expenses")["input_vat"]), dec("446.50"))
        XCTAssertEqual(num(sub(y26, "expenses")["depreciation"]), dec("375")); XCTAssertEqual(num(sub(y26, "expenses")["total"]), dec("1671.50"))
        let afa = (y26.json["sources"] as? [[String: Any]] ?? []).first { ($0["id"] as? String)?.uppercased() == (asset["id"] as? String)?.uppercased() && $0["bucket"] as? String == "depreciation" }
        XCTAssertTrue((afa?["method"] as? String ?? "").contains("AfA linear"), "\(String(describing: afa))")
        let gwgSource = (y26.json["sources"] as? [[String: Any]] ?? []).first { ($0["id"] as? String)?.uppercased() == (gwg["id"] as? String)?.uppercased() }
        XCTAssertTrue((gwgSource?["method"] as? String ?? "").contains("GWG"), "\(String(describing: gwgSource))")
        // Folgejahr ohne Datum im Zeitraum: 1500 × 21 / 36 − 375 = 500
        let y27 = try await report(s, "euer?year=2027")
        XCTAssertEqual(num(sub(y27, "expenses")["depreciation"]), dec("500")); XCTAssertEqual(num(sub(y27, "expenses")["total"]), dec("500"))
        // PATCH: kein Anlagegut mehr, dann zählt die Ausgabe wieder voll im Zahljahr
        let id = try XCTUnwrap(asset["id"] as? String)
        let patched = try await call(app2, .PATCH, expenses(s) + "/\(id)", json: ["useful_life_years": NSNull()], token: s.token)
        XCTAssertEqual(patched.status, .ok, "\(patched.json)")
        // Merkmale mit Standardwert lassen sich nicht auf null setzen (422 statt Datenbankfehler)
        assertField(try await call(app1, .PATCH, expenses(s) + "/\(id)", json: ["reverse_charge": NSNull()], token: s.token), "reverse_charge", "required")
        let again = try await report(s, "euer?year=2026")
        XCTAssertEqual(num(sub(again, "expenses")["depreciation"]), 0); XCTAssertEqual(num(sub(again, "expenses")["net"]), dec("2350"))
        let meta = try await scalar("SELECT (meta->>'useful_life_years') || '/' || (meta->>'old_useful_life_years') AS v FROM audit_log WHERE action = 'invoice.expense.updated' AND upper(subject_id) = '\(id.uppercased())' ORDER BY id LIMIT 1", as: String.self)
        XCTAssertEqual(meta, "none/3")
        let gaps = (again.json["notes"] as? [String] ?? []).first { $0.hasPrefix("Nicht enthalten") } ?? ""
        XCTAssertFalse(gaps.contains("GWG-Regeln"), gaps)
    }

    /// AK-R7b-10: Migration `invoice_045_expense_useful_life` ist Expand-only, rückbaubar und wieder anwendbar; die Datenbank begrenzt die Nutzungsdauer.
    func testAKR7b_10_UsefulLifeMigrationAndInvariant() async throws {
        let s = try await setup()
        let t = s.w.tenantA
        await expectSQLFailure("INSERT INTO invoice_expenses (tenant_id, expense_date, category, gross_amount, tax_rate, tax_amount, useful_life_years) VALUES ('\(t)', '2026-01-01', 'office', 100, 19, 15.97, 0)")
        await expectSQLFailure("INSERT INTO invoice_expenses (tenant_id, expense_date, category, gross_amount, tax_rate, tax_amount, useful_life_years) VALUES ('\(t)', '2026-01-01', 'vat_payment', 100, 0, 0, 3)")
        let column = "table_name = 'invoice_expenses' AND column_name = 'useful_life_years'"
        try await aEq(try await count("information_schema.columns", where: column), 1)
        let m = try XCTUnwrap(InvoiceModule().migrations.first { $0.name == "invoice_045_expense_useful_life" } as? any AsyncMigration), database = app1.db(.psql)
        try await m.revert(on: database)
        try await aEq(try await count("information_schema.columns", where: column), 0)
        try await m.prepare(on: database)
        try await aEq(try await count("information_schema.columns", where: column), 1)
    }

    // MARK: WP-R7b Rechtsprüfung (docs/RECHTSPRUEFUNG-R7B.md)

    /// AK-R7b-11: Soll-Versteuerung versteuert eine vor der Leistung vereinnahmte Anzahlung im Zeitraum der Zahlung (§ 13 Abs. 1 Nr. 1 Buchst. a Satz 4 UStG)
    /// und mit der Leistung nur noch den Rest. GWG-Grenze nach dem Anschaffungsjahr: vor 2018 410 EUR netto (§ 6 Abs. 2 EStG a. F.), danach 800 EUR.
    func testAKR7b_11_PrepaymentAndGwgLimitByYearOverHttp() async throws {
        let s = try await setup()
        let doc = try await taxedInvoice(s, net: "1000", rate: "19", date: "2026-03-10", delivery: "2026-04-15")
        let pid = try await payment(s, "595", on: "2026-03-20")
        try await aEq((try await allocate(s, pid, doc, "595")).status, .created)
        let q1 = try await report(s, "vat?period=2026-Q1&basis=accrual")
        XCTAssertEqual(q1.status, .ok, "\(q1.json)")
        XCTAssertEqual(num(q1.json["output_tax"]), dec("95"), "Anzahlung im Zeitraum der Zahlung")
        let prepay = (q1.json["sources"] as? [[String: Any]] ?? []).first { $0["kind"] as? String == "allocation" }
        XCTAssertTrue((prepay?["method"] as? String ?? "").contains("Anzahlung"), "\(String(describing: prepay))")
        let q2 = try await report(s, "vat?period=2026-Q2&basis=accrual")
        XCTAssertEqual(num(q2.json["output_tax"]), dec("95"), "Rest mit der Leistung")
        let year = try await report(s, "vat?period=2026&basis=accrual")
        XCTAssertEqual(num(year.json["output_tax"]), dec("190"), "im Jahr genau einmal versteuert")

        _ = try await expense(s, "595.00", date: "2017-06-10", paid: "2017-06-10", extra: ["useful_life_years": 5])
        _ = try await expense(s, "487.90", date: "2017-06-12", paid: "2017-06-12", extra: ["useful_life_years": 5])
        let y17 = try await report(s, "euer?year=2017")
        XCTAssertEqual(y17.status, .ok, "\(y17.json)")
        XCTAssertEqual(num(sub(y17, "expenses")["net"]), dec("410")); XCTAssertEqual(num(sub(y17, "expenses")["depreciation"]), dec("58.33"))
        let y21 = try await report(s, "euer?year=2021")
        XCTAssertEqual(num(sub(y21, "expenses")["depreciation"]), dec("100"), "500 EUR aus 2017 laufen über fünf Jahre weiter")
    }
}
