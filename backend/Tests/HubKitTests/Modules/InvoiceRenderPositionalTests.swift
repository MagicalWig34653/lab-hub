import XCTVapor
@testable import HubCore
@testable import HubModuleInvoice

// Positional layouts imported from a `.taxlayout` file: reading and writing the file, fonts, mapping of the document, and the real PDF measured against
// the target table of the reference letterhead (docs/MODUL-RECHNUNG.md section 21). Invented data only; the layout file is the published example.

enum PositionalFixture {
    static func file() throws -> Data { try Data(contentsOf: RenderFixtures.repo.appendingPathComponent("backend/Tests/Fixtures/invoice-layout/letterhead.taxlayout")) }

    static func file(_ change: (inout [String: Any]) -> Void) throws -> Data {
        var o = try XCTUnwrap(try JSONSerialization.jsonObject(with: file()) as? [String: Any])
        change(&o)
        return try JSONSerialization.data(withJSONObject: o)
    }

    static func layout(_ imported: InvoicePositionalLayout.Imported, _ layout: InvoicePositionalLayout? = nil, more: [String: InvoiceRenderLayout.Asset] = [:]) -> InvoiceRenderLayout {
        var out = InvoiceRenderLayout(key: "test", version: 1, params: nil)
        out.positional = layout ?? imported.layout
        for p in imported.pictures { out.assets[RenderFixtures.sha256(p.data)] = .init(contentType: p.contentType, data: p.data) }
        out.assets.merge(more) { _, new in new }
        return out
    }

    static let sender: [String: String] = [
        "sender_name": "JONA WOLKE", "sender_addition": "PLAKATE UND DRUCK", "street": "Sternenweg 21", "postal_code": "12345", "city": "Musterstadt", "country": "DE", "tax_number": "123/456/78901",
        "phone": "0123 - 45 678 90", "mobile": "0170 - 12 34 567", "fax": "0123 - 456 78 90", "email": "hallo@wolke.example", "website": "www.wolke.example", "bank_name": "BEISPIELBANK",
        "iban": "DE02120300000000202051"]

    static func item(_ text: String, _ quantity: String, _ unit: String, _ price: String, rate: String = "16.0000") -> [String: Any] {
        ["kind": "item", "description": text, "quantity": quantity, "unit": unit, "unit_price": price, "tax_rate": rate]
    }

    /// Two groups with three positions: two pages in the reference letterhead.
    static func document(_ change: (inout [String: Any]) -> Void = { _ in }) throws -> Data {
        var o: [String: Any] = [
            "kind": "invoice", "status": "final", "number": "2031-007", "issue_date": "2031-05-13", "due_date": "2031-05-21", "finalized_at": "2031-05-13T09:00:00Z", "currency": "EUR",
            "price_mode": "net", "net_total": "860.00", "gross_total": "997.60", "discount_total": "0.00", "rounding_mode": "halfAwayFromZero", "tax_regime": "standard", "charges": [Any](),
            "tax_totals": [["rate": "16.0000", "net": "860.00", "tax": "137.60"]],
            "header_text": "Sehr geehrte Frau Dr. Sonnenberg,\nwir berechnen Ihnen wie folgt:",
            "footer_text": "Bitte prüfen Sie alle Angaben und melden Abweichungen innerhalb einer Woche.\nDie Entwürfe bleiben bis zum Ausgleich dieser Rechnung im Eigentum des Ateliers.\n\nSchöne Grüße aus der Sternwarte.",
            "sender": sender,
            "recipient": ["company_name": "Atelierhaus Sonnenberg", "address": ["street": "Beispielstr. 7", "postal_code": "12345", "city": "Musterstadt", "country": "DE"]],
            "lines": [
                ["kind": "heading", "description": "PROJEKT NORD"],
                item("PLAKATSERIE STERNENPAPIER: DREI ENTWÜRFE + Reinzeichnung + Druckdatenpaket\nEntwurfsrunde am 02.05.2031 im Atelier,\nUmfang: drei Motive, zwei Formate,\nFarbabstimmung am Bildschirm und auf\nProbedruck, eine Korrekturschleife,\nÜbergabe als druckfertige Dateien mit\nBeschnitt und eingebetteten Schriften,\nNutzung für die Sternwartenwoche und\nderen Ankündigungen.", "1", "Stk.", "460.0000"),
                item("PFLEGE der Programmseite\nPflege der öffentlichen Programmseite:\nwolkenmodul.example\nUmfang: neue Termine anlegen und alte\nEinträge ins Archiv verschieben,\nBilder zuschneiden und verkleinern,\nBerechnet wird je angefangene Einheit.\nJe 40 € Pauschale.", "4", "AE", "40.0000"),
                ["kind": "heading", "description": "PROJEKT SÜD Tagung"],
                item("PFLEGE der Programmseite\nPflege der öffentlichen Programmseite:\ntagung.wolkenmodul.example\nUmfang: Ablaufplan der Tagung einpflegen,\nmit ausgewählten Fotos vom Vorjahr,\nAnmeldeformular für Gäste einrichten,\nTexte aus der gelieferten Datei setzen.\nBerechnet wird je angefangene Einheit.\nJe 40 € Pauschale.", "6", "AE", "40.0000")]]
        change(&o)
        return try JSONSerialization.data(withJSONObject: o)
    }

    struct Word: Equatable { let page: Int; let text: String; let x0, y0, x1, y1: Double }

    static func words(_ pdf: Data) async throws -> [Word] {
        let dir = try RenderFixtures.scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        try pdf.write(to: dir.appendingPathComponent("in.pdf"))
        let r = try await ToolProcess.run("pdftotext", ["-bbox", "-enc", "UTF-8", "in.pdf", "out.html"], workDir: dir, timeout: 60)
        XCTAssertEqual(r.exitCode, 0, r.stderr)
        let html = String(decoding: try Data(contentsOf: dir.appendingPathComponent("out.html")), as: UTF8.self)
        let re = try NSRegularExpression(pattern: "xMin=\"([\\d.]+)\" yMin=\"([\\d.]+)\" xMax=\"([\\d.]+)\" yMax=\"([\\d.]+)\">(.*?)</word")
        var page = 0, out: [Word] = []
        for line in html.components(separatedBy: "\n") {
            if line.contains("<page ") { page += 1 }
            guard let m = re.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)) else { continue }
            let g = (1...5).map { String(line[Range(m.range(at: $0), in: line)!]) }
            out.append(Word(page: page, text: g[4].replacingOccurrences(of: "&amp;", with: "&"), x0: Double(g[0])!, y0: Double(g[1])!, x1: Double(g[2])!, y1: Double(g[3])!))
        }
        return out
    }
}

final class InvoicePositionalLayoutTests: XCTestCase {
    private func code(_ body: () throws -> Void) -> String? {
        do { try body(); return nil } catch let e as HubError { return e.errors.first.map { "\($0.field):\($0.code)" } ?? e.code } catch { return "\(error)" }
    }

    func testLayoutTextValidationCompletesWithinBudget() throws {
        let text = "{{" + String(repeating: " ", count: InvoiceLayoutParams.maxText - 2)
        let input: [String: Any] = ["schema": InvoiceLayoutParams.schema, "base": "standard", "font": "Inter",
                                    "colors": ["accent": "#000000", "text": "#000000"], "texts": ["header": text]]

        let startedAt = ProcessInfo.processInfo.systemUptime
        _ = try InvoiceLayoutParams.parse(input)
        XCTAssertLessThan(ProcessInfo.processInfo.systemUptime - startedAt, 5)
        XCTAssertEqual(InvoiceLayoutParams.unknownPlaceholders("{{number}} {{other}}"), ["other"])
        XCTAssertEqual(InvoiceLayoutParams.unknownPlaceholders("{{bad}{{other}}"), ["other"])
    }

    /// What goes in comes out: the exported file holds the same layout, options and pictures.
    func testExportReturnsTheImportedFile() throws {
        let imported = try InvoicePositionalLayout.read(file: PositionalFixture.file())
        XCTAssertEqual(imported.name, "Briefbogen · Rechnung")
        XCTAssertEqual(imported.pictures.count, 1)
        XCTAssertFalse(imported.layout.canonicalJSON.contains("\"data\""), "picture bytes stay out of the database row")
        let stored = try InvoicePositionalLayout.fromStored(imported.layout.canonicalJSON)
        XCTAssertEqual(stored, imported.layout)
        let file = try stored.file(name: imported.name, pictures: [RenderFixtures.sha256(imported.pictures[0].data): imported.pictures[0].data])
        XCTAssertEqual(try JSONDecoder().decode(JSONValue.self, from: file), try JSONDecoder().decode(JSONValue.self, from: PositionalFixture.file()))
        XCTAssertEqual(stored.warnings, [], "the hub can print everything in the letterhead")
    }

    func testUnreadableFilesAreRefusedWithAReason() throws {
        let read = { (d: Data) in _ = try InvoicePositionalLayout.read(file: d) }
        XCTAssertEqual(code { try read(Data("{}".utf8)) }, "file:not_a_layout")
        XCTAssertEqual(code { try read(Data([0x25, 0x50, 0x44, 0x46])) }, "file:not_a_layout")
        XCTAssertEqual(code { try read(PositionalFixture.file { $0["formatVersion"] = 2 }) }, "file:newer_version")
        XCTAssertEqual(code { try read(PositionalFixture.file { $0["layout"] = ["modelVersion": 1] }) }, "file:damaged")
        XCTAssertEqual(code { try read(PositionalFixture.file { o in
            var l = o["layout"] as! [String: Any]; l["media"] = [["id": "logo", "kind": "png", "data": Data("no picture".utf8).base64EncodedString()]]; o["layout"] = l
        }) }, "file:picture_damaged")
        XCTAssertEqual(code { try read(PositionalFixture.file { o in
            var l = o["layout"] as! [String: Any]; var pages = l["pages"] as! [[String: Any]]
            pages[0]["elements"] = (pages[0]["elements"] as! [[String: Any]]).filter { $0["kind"] as? String != "table" }; l["pages"] = pages; o["layout"] = l
        }) }, "file:no_table")
        XCTAssertEqual(code { try read(Data(count: InvoicePositionalLayout.maxFileBytes + 1)) }, "payload_too_large")
    }

    func testWarningsNameWhatCannotBePrinted() throws {
        let data = try PositionalFixture.file { o in
            var options = o["options"] as! [String: Any], text = options["text"] as! [String: Any]
            text["number"] = ["tokens": [["placeholder": ["_0": "object.client.nr"]]], "fontName": "Helvetica-Bold", "fontSize": 24]
            text["next-number"] = text["number"]; options["text"] = text; o["options"] = options
            var l = o["layout"] as! [String: Any]; l["media"] = [["id": "logo", "kind": "pdf", "data": "JVBERg=="]]; o["layout"] = l
        }
        let w = try InvoicePositionalLayout.read(file: data).layout.warnings
        XCTAssertEqual(w, [.init(code: "unknown_placeholder", detail: "object.client.nr"), .init(code: "picture_not_supported"), .init(code: "missing_number")])
    }

    func testLogoFillsAndEmptiesEveryPlace() throws {
        let start = try InvoicePositionalLayout.read(file: PositionalFixture.file()).layout
        XCTAssertNotNil(start.logo)
        let empty = try start.settingLogo(nil)
        XCTAssertNil(empty.logo); XCTAssertTrue(empty.pictureHashes.isEmpty); XCTAssertTrue(empty.hasLogoPlace)
        let sha = String(repeating: "a", count: 64)
        let filled = try empty.settingLogo((sha, "image/jpeg", 10))
        XCTAssertEqual(filled.logo, sha)
        XCTAssertEqual(filled.layout.pages.map { $0.elements.first(where: \.isLogoPlace)?.mediaIDs }, [["logo"], ["logo"]], "first and following pages")
    }

    func testFontsAreGroupedByLetterheadAndText() throws {
        let layout = try InvoicePositionalLayout.read(file: PositionalFixture.file()).layout
        XCTAssertEqual(layout.fontUses.map { "\($0.area.rawValue) \($0.name)" },
                       ["letterhead HelveticaNeue-Bold", "letterhead HelveticaNeue-Light", "letterhead HelveticaNeue-Medium", "letterhead HelveticaNeue-Thin",
                        "document Helvetica-Bold", "document HelveticaNeue-Light", "document HelveticaNeue-Medium"])
        let use = InvoicePositionalLayout.FontUse(area: .letterhead, name: "HelveticaNeue-Bold"), sha = String(repeating: "b", count: 64)
        let changed = try layout.settingFont(use, to: (sha, "Own Bold"))
        XCTAssertEqual(changed.font(use)?.label, "Own Bold")
        XCTAssertNil(changed.font(.init(area: .document, name: "Helvetica-Bold")))
        XCTAssertEqual(try changed.settingFont(use, to: nil).fonts, [])
        XCTAssertEqual(code { _ = try layout.settingFont(.init(area: .letterhead, name: "Comic"), to: nil) }, "fonts:not_used")
    }

    /// The licence bits of the file decide; web fonts and collections get their own reason.
    func testFontsThatMayNotBeEmbeddedAreRefused() throws {
        XCTAssertEqual(try InvoiceLayoutFont(checking: TestFont.make()).label, "Muster Sans Bold")
        for allowed in [0, 4, 8] { XCTAssertNil(code { _ = try InvoiceLayoutFont(checking: TestFont.make(rights: allowed)) }, "\(allowed)") }
        for forbidden in [2, 0x0100, 0x0200, 0x0104] { XCTAssertEqual(code { _ = try InvoiceLayoutFont(checking: TestFont.make(rights: forbidden)) }, "font:embedding_forbidden", "\(forbidden)") }
        XCTAssertEqual(code { _ = try InvoiceLayoutFont(checking: Data("wOF2xxxxxxxxxxxxxxxx".utf8)) }, "font:web_font")
        XCTAssertEqual(code { _ = try InvoiceLayoutFont(checking: Data("ttcfxxxxxxxxxxxxxxxx".utf8)) }, "font:font_collection")
        XCTAssertEqual(code { _ = try InvoiceLayoutFont(checking: Data("no font at all".utf8)) }, "font:invalid")
        XCTAssertEqual(code { _ = try InvoiceLayoutFont(checking: TestFont.make().prefix(90)) }, "font:invalid")
    }

    // MARK: Document to layout

    private func prepared(_ change: (inout [String: Any]) -> Void = { _ in }) throws -> InvoicePositionalData {
        let imported = try InvoicePositionalLayout.read(file: PositionalFixture.file()), layout = PositionalFixture.layout(imported)
        return try InvoicePositionalData.prepare(PositionalFixture.document(change), attach: false, layout: imported.layout, assets: layout.assets).data
    }
    private func texts(_ d: InvoicePositionalData) -> [String: [String]] {
        // In steps: as one expression it is too much for the type checker on Linux
        var elements: [InvoicePositionalData.Element] = d.pages.flatMap(\.elements)
        if let header = d.header { elements += header.elements }
        for row in d.rows { elements += row.elements }
        var out: [String: [String]] = [:]
        for element in elements where element.kind == "text" { out[element.id, default: []].append(element.text ?? "") }
        return out
    }

    func testDocumentFillsTheLetterhead() throws {
        let t = texts(try prepared())
        XCTAssertEqual(t["iban"], ["DE02 1203 0000 0000 2020 51"])
        XCTAssertEqual(t["date"], ["Musterstadt, den 13.05.31"]); XCTAssertEqual(t["next-date"], ["VOM 13.05.31"])
        XCTAssertEqual(t["recipient"], ["Atelierhaus Sonnenberg\nBeispielstr. 7\n12345 Musterstadt"])
        XCTAssertEqual(t["group"], ["PROJEKT NORD", "PROJEKT SÜD Tagung"])
        XCTAssertEqual(t["item-title"]?.last, "PFLEGE der Programmseite")
        XCTAssertEqual(t["qty"], ["1 Stk.", "4 AE", "6 AE"])
        XCTAssertEqual(t["total"], ["460,00\u{A0}€", "160,00\u{A0}€", "240,00\u{A0}€"])
        XCTAssertEqual(t["tax-label"], ["ZUZÜGLICH MwSt. 16%"]); XCTAssertEqual(t["balance-value"], ["997,60\u{A0}€"])
        XCTAssertEqual(t["term"], ["8 TAGE OHNE ABZUG"])
        XCTAssertNil(t["closing-row"], "nothing left over")
    }

    /// Target table: footer colour RGB 231, 63, 12 (±6), title 255, 62, 0 as printed by the template.
    func testColoursMatchTheTemplate() throws {
        func rgb(_ hex: String?) -> [Int] { (0..<3).map { Int(hex!.dropFirst(1 + 2 * $0).prefix(2), radix: 16)! } }
        for (values, target) in [([0.875, 0.155, 0.063], [231, 63, 12]), ([1, 0.145, 0], [255, 62, 0]), ([0.251, 0.251, 0.251], [81, 81, 81])] {
            for (a, b) in zip(rgb(InvoicePositionalData.color(values)), target) { XCTAssertEqual(Double(a), Double(b), accuracy: 6, "\(values)") }
        }
        XCTAssertEqual(try prepared().pages[0].elements.first { $0.id == "iban" }?.color, InvoicePositionalData.color([0.875, 0.155, 0.063]))
    }

    func testEmptySenderFieldsLeaveNoLabels() throws {
        let t = texts(try prepared { o in o["sender"] = ["sender_name": "JONA WOLKE", "city": "Musterstadt"] })
        for id in ["sender-phone", "sender-mobile", "sender-fax", "tax", "bar", "iban-label"] { XCTAssertNil(t[id], id) }
        XCTAssertEqual(t["sender-mail"], [""])
    }

    /// Discount, charges, two rates, cash discount and small business: everything the law or the sum needs is printed, whatever the layout offers.
    func testNothingRequiredGetsLost() throws {
        let rich = texts(try prepared { o in
            o["discount_percent"] = "10.0000"; o["discount_total"] = "20.00"; o["net_total"] = "190.00"; o["gross_total"] = "215.70"; o["skonto_percent"] = "2.0000"; o["skonto_days"] = 7
            o["delivery_date"] = "2031-05-02"; o["buyer_reference"] = "04011000-1"
            o["charges"] = [["description": "Versand", "tax_rate": "19.0000", "amount": "10.0000"]]
            o["tax_totals"] = [["rate": "7.0000", "net": "90.00", "tax": "6.30"], ["rate": "19.0000", "net": "100.00", "tax": "19.00"]]
            o["lines"] = [PositionalFixture.item("Buch", "1", "Stk.", "100.0000", rate: "7.0000"), PositionalFixture.item("Satz\nmit Text", "2.5", "Std.", "40.0000", rate: "19.0000"),
                          ["kind": "text", "description": "Ein längerer Hinweis zum Schluss."]]
        })
        XCTAssertEqual(rich["subtotal-value"], ["200,00\u{A0}€"]); XCTAssertEqual(rich["discount-value"], ["-20,00\u{A0}€"]); XCTAssertEqual(rich["cost"], ["Versand (USt 19 %)"])
        XCTAssertEqual(rich["tax-value"], ["6,30\u{A0}€", "19,00\u{A0}€"]); XCTAssertEqual(rich["item-desc"], ["USt 7 %", "mit Text\nUSt 19 %"]); XCTAssertEqual(rich["qty"], ["1 Stk.", "2,5 Std."])
        XCTAssertEqual(rich["note"], ["Ein längerer Hinweis zum Schluss."])
        XCTAssertEqual(rich["service"], ["Liefer-/Leistungsdatum: 02.05.31\nIhre Referenz: 04011000-1"])
        XCTAssertEqual(rich["term"], ["8 TAGE"], "with a cash discount „ohne Abzug“ would be wrong")
        let notice = rich["tax-notice"]?.first ?? ""
        XCTAssertTrue(notice.contains("7 % auf 90,00\u{A0}€, 19 % auf 100,00\u{A0}€"), notice); XCTAssertTrue(notice.contains("2 % Skonto"), notice)

        let small = texts(try prepared { o in
            o["tax_regime"] = "small_business"; o["net_total"] = "100.00"; o["gross_total"] = "100.00"; o["tax_totals"] = [["rate": "0.0000", "net": "100.00", "tax": "0.00"]]
            o["lines"] = [PositionalFixture.item("Buch", "1", "Stk.", "100.0000", rate: "0.0000")]
        })
        XCTAssertNil(small["tax-label"]); XCTAssertNil(small["net-value"]); XCTAssertEqual(small["tax-notice"], [InvoiceRenderData.smallBusinessNote])
    }

    func testMissingRowsMoveToAClosingRow() throws {
        let data = try PositionalFixture.file { o in
            var l = o["layout"] as! [String: Any]
            l["rowTemplates"] = (l["rowTemplates"] as! [[String: Any]]).filter { !["_$(EntryTax)", "_$(EntryEndNote)"].contains($0["identifier"] as? String ?? "") }; o["layout"] = l
        }
        let imported = try InvoicePositionalLayout.read(file: data)
        let out = try InvoicePositionalData.prepare(PositionalFixture.document(), attach: false, layout: imported.layout, assets: [:]).data
        let rest = try XCTUnwrap(out.rows.last?.elements.first?.text)
        XCTAssertTrue(rest.contains("MwSt.: 137,60\u{A0}€"), rest); XCTAssertTrue(rest.contains("Fällig am 21.05.31"), rest); XCTAssertTrue(rest.contains("Schöne Grüße"), rest)
    }

    func testOnlyInvoicesUseTheLetterhead() throws {
        let imported = try InvoicePositionalLayout.read(file: PositionalFixture.file())
        XCTAssertThrowsError(try InvoicePositionalData.prepare(PositionalFixture.document { $0["kind"] = "quote" }, attach: false, layout: imported.layout, assets: [:])) {
            XCTAssertEqual($0 as? InvoiceRenderError, .invalidDocument("kind"))
        }
    }

    func testSampleForPreviewsAddsUp() throws {
        let o = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(InvoiceLayoutSample.document(sender: nil).utf8)) as? [String: Any])
        let t = texts(try InvoicePositionalData.prepare(JSONSerialization.data(withJSONObject: o), attach: false, layout: InvoicePositionalLayout.read(file: PositionalFixture.file()).layout, assets: [:]).data)
        XCTAssertNil(t["cost"], "no rounding difference in the invented sums")
        XCTAssertEqual(t["balance-value"], ["1.322,09\u{A0}€"])
    }
}

/// Smallest font file the check accepts (tables without real glyphs; never rendered).
enum TestFont {
    static func make(rights: Int = 0) -> Data {
        func be16(_ v: Int) -> [UInt8] { [UInt8(v >> 8 & 0xFF), UInt8(v & 0xFF)] }
        func be32(_ v: Int) -> [UInt8] { be16(v >> 16) + be16(v) }
        let label = Array("Muster Sans Bold".utf16).flatMap { be16(Int($0)) }
        let tables: [(String, [UInt8])] = [
            ("OS/2", be16(4) + be16(500) + be16(700) + be16(5) + be16(rights) + [0, 0]), ("cmap", [0, 0, 0, 0]), ("glyf", [0, 0, 0, 0]), ("head", [0, 0, 0, 0]), ("hhea", [0, 0, 0, 0]),
            ("hmtx", [0, 0, 0, 0]), ("maxp", [0, 0, 0, 0]), ("name", be16(0) + be16(1) + be16(18) + [3, 1, 0x409, 4, label.count, 0].flatMap(be16) + label)]
        var directory = be32(0x00010000) + be16(tables.count) + [0, 0, 0, 0, 0, 0], body: [UInt8] = []
        for (tag, bytes) in tables { directory += Array(tag.utf8) + be32(0) + be32(12 + 16 * tables.count + body.count) + be32(bytes.count); body += bytes }
        return Data(directory + body)
    }
}

// MARK: Real PDF

final class InvoiceRenderPositionalTests: XCTestCase {
    private func render(_ document: Data, layout: InvoicePositionalLayout? = nil, more: [String: InvoiceRenderLayout.Asset] = [:], attach: Bool = false) async throws -> Data {
        let imported = try InvoicePositionalLayout.read(file: PositionalFixture.file())
        return try await InvoiceRenderer(tools: RenderFixtures.tools).render(document, attachment: attach ? RenderFixtures.attachment : nil, layout: PositionalFixture.layout(imported, layout, more: more))
    }

    /// Positions against the target table (points; baselines from the glyph boxes, whose top is ascent × size above the baseline).
    func testLetterheadMatchesTheTargetTable() async throws {
        try await RenderFixtures.requireTools(qpdf: true)
        let pdf = try await render(PositionalFixture.document(), attach: true)
        try RenderFixtures.keep(pdf, as: "positional-two-pages")
        let words = try await PositionalFixture.words(pdf)
        XCTAssertEqual(Set(words.map(\.page)), [1, 2])
        func word(_ page: Int, _ text: String, near y: Double) throws -> PositionalFixture.Word {
            try XCTUnwrap(words.filter { $0.page == page && $0.text == text }.min { abs($0.y0 - y) < abs($1.y0 - y) }, "\(page) \(text)")
        }
        // `/Ascent` of the three free typefaces in the PDF's font descriptors (em); poppler puts the top of a glyph box there
        let nunito = 1.011, roboto = 1.0479, liberation = 0.728
        func check(_ page: Int, _ text: String, left: Double? = nil, right: Double? = nil, baseline: Double, _ ascent: Double, size: Double, line: UInt = #line) throws {
            let w = try word(page, text, near: baseline - size)
            if let left { XCTAssertEqual(w.x0, left, accuracy: 0.8, "\(text) left", line: line) }
            if let right { XCTAssertEqual(w.x1, right, accuracy: 0.8, "\(text) right", line: line) }
            XCTAssertEqual(w.y0 + ascent * size, baseline, accuracy: 0.8, "\(text) baseline", line: line)
        }
        // page 1: return line, sender, recipient, title
        try check(1, "JONA", left: 73.2, baseline: 110.2, nunito, size: 5)
        try check(1, "WOLKE", right: 552.8, baseline: 117.2, nunito, size: 10); try check(1, "DRUCK", right: 552.8, baseline: 131.2, nunito, size: 10)
        for (i, last) in ["Musterstadt", "90", "567", "90", "hallo@wolke.example", "www.wolke.example"].enumerated() { try check(1, last, right: 552.8, baseline: 145.2 + 14 * Double(i), nunito, size: 10) }
        try check(1, "Atelierhaus", left: 73.2, baseline: 129.0, roboto, size: 11); try check(1, "Beispielstr.", left: 73.2, baseline: 142.35, roboto, size: 11)
        try check(1, "RECHNUNG", left: 108.2, baseline: 248.0, liberation, size: 24); try check(1, "13.05.31", right: 553.8, baseline: 245.1, roboto, size: 11)
        // following page
        try check(2, "RECHNUNG", left: 108.2, right: 251.5, baseline: 104.5, liberation, size: 24); try check(2, "2031-007", left: 259.4, baseline: 104.5, liberation, size: 24)
        try check(2, "VOM", left: 108.2, baseline: 119.7, roboto, size: 11)
        // footer on both pages
        for page in [1, 2] {
            try check(page, "ST-NR.", left: 178.6, baseline: 821.8, nunito, size: 10)
            try check(page, "|", left: 290.0, baseline: 821.8, nunito, size: 10); try check(page, "BEISPIELBANK", left: 297.8, baseline: 821.8, nunito, size: 10)
            try check(page, "IBAN", left: 379.8, baseline: 821.8, nunito, size: 10); try check(page, "DE02", left: 405.4, baseline: 821.8, nunito, size: 10)
            try check(page, "51", right: 552.8, baseline: 821.8, nunito, size: 10)
        }
        // amounts share one right edge; the heading stays with its position
        let amounts = words.filter { $0.text == "€" && $0.x1 > 500 }
        XCTAssertEqual(amounts.count, 6); for a in amounts { XCTAssertEqual(a.x1, 547.5, accuracy: 0.8) }
        XCTAssertEqual(words.first { $0.text == "PROJEKT" && $0.page == 2 }.map { h in words.contains { $0.page == 2 && $0.text == "PFLEGE" && $0.y0 > h.y0 } }, true)
        XCTAssertEqual(words.filter { $0.text == "MENGE" }.map(\.page), [1, 2], "column header on every page")
        let again = try await render(PositionalFixture.document(), attach: true)
        XCTAssertEqual(again, pdf, "same input, same bytes")
    }

    func testOnePageInvoice() async throws {
        try await RenderFixtures.requireTools()
        let pdf = try await render(PositionalFixture.document { o in
            o["lines"] = [PositionalFixture.item("PLAKAT\nEin Entwurf", "1", "Stk.", "860.0000")]
        })
        try RenderFixtures.keep(pdf, as: "positional-one-page")
        let words = try await PositionalFixture.words(pdf)
        XCTAssertEqual(Set(words.map(\.page)), [1])
        for text in ["997,60", "ZAHLUNGSZIEL", "Sternwarte."] { XCTAssertTrue(words.contains { $0.text == text }, text) }
    }

    /// The date of supply is required by law (§ 14 UStG): it is printed exactly once and readable, wherever the layout file has a field for it, or none at all.
    func testDateOfSupplyIsPrintedWhateverTheLayoutOffers() async throws {
        try await RenderFixtures.requireTools()
        for (name, place) in [("none", nil), ("hidden", "hidden"), ("following-pages", "next"), ("end-note", "row")] as [(String, String?)] {
            let file = try PositionalFixture.file { o in
                guard place != "row" else { return }
                var l = o["layout"] as! [String: Any], rows = l["rowTemplates"] as! [[String: Any]], pages = l["pages"] as! [[String: Any]]
                let r = rows.firstIndex { $0["identifier"] as? String == "_$(EntryEndNote)" }!
                var elements = rows[r]["elements"] as! [[String: Any]]
                let i = elements.firstIndex { $0["id"] as? String == "service" }!
                var service = elements.remove(at: i)
                if place == "hidden" { service["visibility"] = ["hidden": true]; elements.append(service) }
                if place == "next" { service["frame"] = ["x": 100.0, "y": 60.0, "width": 300.0, "height": 40.0]; pages[1]["elements"] = (pages[1]["elements"] as! [[String: Any]]) + [service] }
                rows[r]["elements"] = elements; l["rowTemplates"] = rows; l["pages"] = pages; o["layout"] = l
            }
            let imported = try InvoicePositionalLayout.read(file: file)
            let pdf = try await render(PositionalFixture.document { o in
                o["delivery_date"] = "2031-05-02"; o["lines"] = [PositionalFixture.item("PLAKAT\nEin Entwurf", "1", "Stk.", "860.0000")]
            }, layout: imported.layout)
            try RenderFixtures.keep(pdf, as: "positional-supply-\(name)")
            let words = try await PositionalFixture.words(pdf)
            XCTAssertEqual(Set(words.map(\.page)), [1], name)
            XCTAssertEqual(words.filter { $0.text == "Liefer-/Leistungsdatum:" }.count, 1, name)
            let date = try XCTUnwrap(words.first { $0.text == "02.05.31" }, name)
            let covering = words.filter { (word: PositionalFixture.Word) -> Bool in
                let beside = word.x1 <= date.x0 || word.x0 >= date.x1
                let aboveOrBelow = word.y1 <= date.y0 + 3 || word.y0 >= date.y1 - 3
                return word != date && !beside && !aboveOrBelow
            }
            XCTAssertEqual(covering, [], "\(name): another text lies on the date")
            XCTAssertLessThan(date.y1, 780, name)
        }
    }

    /// Card 694E14F5: the same document in the own layout: month of supply, headings above their positions, units, descriptions, over several pages.
    func testHeadingsAndServiceMonthOverAPageBreak() async throws {
        try await RenderFixtures.requireTools()
        for groups in 2...5 {
            let pdf = try await render(DocumentTextFixture.document(groups: groups))
            try RenderFixtures.keep(pdf, as: "positional-texts-\(groups)")
            let words = try await PositionalFixture.words(pdf)
            let text = words.map(\.text).joined(separator: " ")
            for part in ["Leistungsdatum: November 2026", "wir berechnen Ihnen wie folgt:", "Vielen Dank und freundliche Grüße"] { XCTAssertTrue(text.contains(part), "\(groups): \(part)") }
            for g in 1...groups {
                let heading = try XCTUnwrap(zip(words, words.dropFirst()).first { $0.0.text == "Bereich" && $0.1.text == "\(g)" }?.0, "Bereich \(g)")
                let first = try XCTUnwrap(zip(words, words.dropFirst()).first { $0.0.text == "Leistung" && $0.1.text == "\(g).1" }?.0)
                XCTAssertEqual(heading.page, first.page, "\(groups): heading \(g) stands apart from its position")
                XCTAssertLessThan(heading.y0, first.y0)
                for p in 1...DocumentTextFixture.positions { XCTAssertTrue(text.contains("Zeile B \(g).\(p)")) }
            }
        }
    }

    /// Long texts and numbers: every word is there, nothing leaves the page or runs into the next column.
    func testLongContentContinuesOnFurtherPages() async throws {
        try await RenderFixtures.requireTools()
        let long = (0..<140).map { "Zeile \($0) mit etwas Text und einem\($0 % 9 == 0 ? "-" + String(repeating: "x", count: 70) : "")" }.joined(separator: "\n")
        let pdf = try await render(PositionalFixture.document { o in
            o["number"] = "RECHNUNG-2031-00000007"
            o["sender"] = PositionalFixture.sender.merging(["street": "Straße des Siebzehnten Septembers 12345 im Hinterhof"]) { _, new in new }
            o["header_text"] = (0..<60).map { "Einleitung \($0)" }.joined(separator: "\n")
            o["lines"] = [PositionalFixture.item("LANG " + String(repeating: "W", count: 80) + "\n" + long, "1", "Stk.", "860.0000")]
        })
        try RenderFixtures.keep(pdf, as: "positional-long")
        let words = try await PositionalFixture.words(pdf)
        let text = words.map(\.text).joined(separator: " ")
        for i in 0..<140 { XCTAssertTrue(text.contains("Zeile \(i) mit"), "Zeile \(i)") }
        for i in 0..<60 { XCTAssertTrue(text.contains("Einleitung \(i) ") , "Einleitung \(i)") }
        for w in words { XCTAssertLessThanOrEqual(w.x1, 556, w.text); XCTAssertLessThanOrEqual(w.y1, 830, w.text) }
        XCTAssertTrue(words.contains { $0.page == 1 && $0.text == "RECHNUNG-2031-00000007" && $0.x1 <= 414.5 }, "a long number shrinks instead of breaking")
        let address = try XCTUnwrap(words.first { $0.page == 1 && $0.text == "Hinterhof," }), city = try XCTUnwrap(words.first { $0.page == 1 && $0.text == "Musterstadt" && $0.x0 > 400 })
        XCTAssertEqual(address.y0, city.y0, accuracy: 0.1, "a long address stays on its line")
    }

    /// An uploaded font replaces the substitute only where it was assigned, and is embedded.
    func testUploadedFontIsUsedWhereAssigned() async throws {
        try await RenderFixtures.requireTools()
        // stands in for a company's own file: a free font the letterhead does not use by itself
        let font = try Data(contentsOf: URL(fileURLWithPath: RenderFixtures.tools.fontDirectory + "/Inter-Bold.ttf")), sha = RenderFixtures.sha256(font)
        XCTAssertEqual(try InvoiceLayoutFont(checking: font).label, "Inter Bold")
        let layout = try InvoicePositionalLayout.read(file: PositionalFixture.file()).layout.settingFont(.init(area: .letterhead, name: "HelveticaNeue-Bold"), to: (sha, "Inter Bold"))
        let own = try await fonts(render(PositionalFixture.document(), layout: layout, more: [sha: .init(contentType: "font/ttf", data: font)]), keep: "positional-own-font")
        XCTAssertTrue(own.contains("Inter-Bold"), "\(own)"); XCTAssertFalse(own.contains("NunitoSans-Bold"), "\(own)"); XCTAssertTrue(own.contains("NunitoSans-ExtraLight"), "\(own)")
        // the file is gone: the free substitute steps in
        let gone = try await fonts(render(PositionalFixture.document(), layout: layout))
        XCTAssertTrue(gone.contains("NunitoSans-Bold"), "\(gone)"); XCTAssertFalse(gone.contains("Inter-Bold"), "\(gone)")
    }

    private func fonts(_ pdf: Data, keep: String? = nil) async throws -> Set<String> {
        if let keep { try RenderFixtures.keep(pdf, as: keep) }
        let dir = try RenderFixtures.scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        try pdf.write(to: dir.appendingPathComponent("in.pdf"))
        let r = try await ToolProcess.run("pdffonts", ["in.pdf"], workDir: dir, timeout: 60)
        return Set(r.stdout.split(separator: "\n").dropFirst(2).compactMap { $0.split(separator: " ").first?.split(separator: "+").last.map(String.init) })
    }

    func testPreviewIsMarkedOnEveryPage() async throws {
        try await RenderFixtures.requireTools()
        let pdf = try await render(Data(InvoiceLayoutSample.document(sender: nil).utf8))
        try RenderFixtures.keep(pdf, as: "positional-preview")
        let text = try await RenderFixtures.extract(pdf)
        XCTAssertEqual(text.components(separatedBy: "ENTWURF – Vorschau, kein gültiger Beleg").count - 1, 2, text)
    }
}
