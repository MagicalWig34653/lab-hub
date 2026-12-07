import XCTVapor

/// WP-R7: Rechenweg je Kennzahl. Allein aus der HTTP-Antwort (`calculation` und `sources`) lässt sich jede Zahl des Berichts nachrechnen.
extension InvoiceReportTests {

    /// Rechnet jeden Schritt aus der Antwort nach und prüft, dass keine Kennzahl ohne Schritt bleibt. Liefert die Werte je Kennzahl.
    @discardableResult
    func recompute(_ r: Resp, file: StaticString = #filePath, line: UInt = #line) -> [String: Decimal] {
        let steps = r.json["calculation"] as? [[String: Any]] ?? []
        XCTAssertFalse(steps.isEmpty, "Rechenweg je Kennzahl fehlt", file: file, line: line)
        let sources = r.json["sources"] as? [[String: Any]] ?? []
        func key(_ figure: String, _ part: Any?) -> String { (part as? String).map { "\(figure)[\($0)]" } ?? figure }
        var values: [String: Decimal] = [:]
        for step in steps {
            let name = key(step["figure"] as? String ?? "?", step["rate"] ?? step["category"])
            XCTAssertNil(values[name], "\(name) doppelt", file: file, line: line)
            var computed = Decimal(0)
            if let field = step["sum"] as? String {
                let buckets = Set(step["buckets"] as? [String] ?? [])
                for s in sources where buckets.contains(s["bucket"] as? String ?? "") {
                    if let rate = step["rate"] as? String, s["rate"] as? String != rate { continue }
                    if let category = step["category"] as? String, s["category"] as? String != category { continue }
                    computed += num(s[field]) ?? 0
                }
            } else {
                let add = step["add"] as? [String] ?? [], subtract = step["subtract"] as? [String] ?? []
                XCTAssertFalse(add.isEmpty, "\(name): weder Summe noch Verrechnung", file: file, line: line)
                for f in add + subtract { XCTAssertNotNil(values[f], "\(name): \(f) steht nicht davor", file: file, line: line) }
                computed = add.reduce(0) { $0 + (values[$1] ?? 0) } - subtract.reduce(0) { $0 + (values[$1] ?? 0) }
            }
            XCTAssertEqual(computed, num(step["value"]), "\(name) aus Posten", file: file, line: line)
            values[name] = computed
        }
        // Jede Kennzahl der Antwort hat einen Schritt mit demselben Wert.
        var shown: [String: Decimal] = [:]
        for (k, v) in r.json where !["sources", "calculation", "period", "notes", "report", "currency", "basis"].contains(k) {
            if let object = v as? [String: Any] {
                for (k2, v2) in object { shown["\(k).\(k2)"] = num(v2) }
            } else if let rows = v as? [[String: Any]] {
                for row in rows {
                    for (k2, v2) in row where k2 != "rate" && k2 != "category" { shown[key("\(k).\(k2)", row["rate"] ?? row["category"])] = num(v2) }
                }
            } else {
                shown[k] = num(v)
            }
        }
        for (name, value) in shown { XCTAssertEqual(values[name], value, "\(name) ohne passenden Rechenweg", file: file, line: line) }
        return values
    }

    /// Erfundener Referenzfall 2026, von Hand gerechnet: Zahlung, Finanzamt-Erstattung, Ausgabe, gezahlte USt, § 13b, Anlagegut mit AfA.
    func testAKR7_16_EveryFigureHasACalculationPathOverHttp() async throws {
        let s = try await setup()
        let doc = try await taxedInvoice(s, net: "100", rate: "19")
        let pid = try await payment(s, "119", on: "2026-03-10")
        let alloc = try await allocate(s, pid, doc, "119")
        XCTAssertEqual(alloc.status, .created, "\(alloc.json)")
        _ = try await payment(s, "120.00", on: "2026-03-20", extra: ["kind": "tax_refund"])
        _ = try await expense(s, "59.50")
        _ = try await expense(s, "9.50", rate: "0", date: "2026-04-10", paid: "2026-04-10", category: "vat_payment")
        _ = try await expense(s, "100.00", date: "2026-03-15", paid: "2026-03-16", category: "services", extra: ["reverse_charge": true])
        _ = try await expense(s, "2380.00", date: "2026-07-01", paid: "2026-07-02", category: "goods", extra: ["useful_life_years": 5])

        let euer = try await report(s, "euer?year=2026")
        XCTAssertEqual(euer.status, .ok, "\(euer.json)")
        let e = recompute(euer)
        let expectedEuer: [String: String] = [
            "income.net": "100", "income.vat": "19", "income.tax_refunds": "120", "income.total": "239",
            "expenses.net": "150", "expenses.input_vat": "389.50", "expenses.vat_payments": "9.50", "expenses.depreciation": "200", "expenses.total": "749",
            "profit": "-510",
            "expense_categories.total[office]": "59.50", "expense_categories.net[goods]": "200", "expense_categories.tax[goods]": "380",
            "expense_categories.total[services]": "100", "expense_categories.total[vat_payment]": "9.50",
        ]
        for (name, value) in expectedEuer { XCTAssertEqual(e[name], dec(value), name) }

        let vat = try await report(s, "vat?period=2026")
        XCTAssertEqual(vat.status, .ok, "\(vat.json)")
        let v = recompute(vat)
        let expectedVat: [String: String] = [
            "outputs.net[19]": "100", "outputs.tax[19]": "19", "output_tax": "19", "reverse_charge.net": "100", "reverse_charge.tax": "19",
            "input_tax": "408.50", "payable": "-370.50", "small_business_revenue": "0", "zero_rate_undecided": "0",
        ]
        for (name, value) in expectedVat { XCTAssertEqual(v[name], dec(value), name) }
        recompute(try await report(s, "vat?period=2026-Q1&basis=cash"))
        // Leerer Zeitraum: Rechenweg bleibt vollständig, alles 0.
        for path in ["euer?year=2019", "vat?period=2019-01"] {
            let empty = recompute(try await report(s, path))
            XCTAssertTrue(empty.values.allSatisfy { $0 == 0 }, path)
        }
    }
}
