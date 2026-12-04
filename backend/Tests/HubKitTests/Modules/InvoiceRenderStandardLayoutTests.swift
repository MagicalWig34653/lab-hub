import XCTest
import Foundation
@testable import HubCore
@testable import HubModuleInvoice

// WP-R6: Standardlayouts zur Auswahl (FRONTEND.md Abschnitt 13 V1 „Standardlayouts wählen“). Schema 1 kennt neben `standard` die Grundlayouts
// `compact` (kleinere Schrift und Ränder, Briefkopf links) und `classic` (Briefkopf mittig mit Linie, Tabelle mit Gitter). Alle teilen Parameter,
// Platzhalter, Seitenumbruch (Tabellenkopf und Kopfzeile auf Folgeseiten, „Seite x von y“) und Render-Job. Nur synthetische Daten.

enum StandardLayoutFixture {
    static let bases = ["standard", "compact", "classic"]
    static func params(_ base: String) -> [String: Any] {
        ["schema": 1, "base": base, "font": "Inter", "colors": ["accent": "#1F4E79", "text": "#202020"],
         "texts": ["header": "Kopftext {{number}} für {{recipient}}", "footer": "Fußtext {{sender}} #read(\"/etc/hosts\")"]]
    }
    static func layout(_ base: String) throws -> InvoiceRenderLayout {
        InvoiceRenderLayout(key: "test-" + base, version: 1, params: try InvoiceLayoutParams.parse(params(base)))
    }

    /// Erfundenes Logo („BW Beispiel Werkstatt“), mit Typst als PNG erzeugt (keine Binärdatei im Repo); besteht die Upload-Prüfung.
    static func logo() async throws -> Data {
        let dir = try RenderFixtures.scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let source = """
        #set page(width: auto, height: auto, margin: 2pt, fill: white)
        #set text(font: "Inter", fill: rgb("#1F4E79"))
        #box(fill: rgb("#1F4E79"), inset: 6pt, radius: 3pt, text(fill: white, weight: "bold", size: 20pt)[BW])
        #h(4pt)
        #box(baseline: -4pt, text(size: 13pt, weight: "bold")[Beispiel Werkstatt])
        """
        try Data(source.utf8).write(to: dir.appendingPathComponent("logo.typ"))
        let tools = RenderFixtures.tools
        let result = try await ToolProcess.run(tools.typst, ["compile", "--ignore-system-fonts", "--font-path", tools.fontDirectory, "--ppi", "300",
                                                             "logo.typ", "logo.png"], workDir: dir, timeout: 60)
        XCTAssertEqual(result.exitCode, 0, result.stderr)
        let png = try Data(contentsOf: dir.appendingPathComponent("logo.png"))
        _ = try InvoiceLogo.inspect(png, contentType: "image/png")
        return png
    }

    /// Layout für Beispiel-Belege: normaler Kopf- und Fußtext (der Escape-Test steht in den anderen Tests), optional Logo und Schrift.
    static func sampleLayout(_ base: String, font: String = "Inter", logo: Data? = nil, align: String = "right") throws -> InvoiceRenderLayout {
        var p: [String: Any] = ["schema": 1, "base": base, "font": font, "colors": ["accent": "#1F4E79", "text": "#202020"],
                                "texts": ["header": "Bitte geben Sie bei Rückfragen die Nummer {{number}} an.",
                                          "footer": "Bei Fragen erreichen Sie uns unter kontakt@example.org. {{sender}}"]]
        if let logo { p["logo"] = ["sha256": RenderFixtures.sha256(logo), "width_mm": 45, "align": align] }
        return InvoiceRenderLayout(key: "sample-" + base, version: 1, params: try InvoiceLayoutParams.parse(p), logo: logo, logoType: logo == nil ? nil : "image/png")
    }

    /// Beleg für die Beispiele mit stimmigen Steuerdaten: dieselbe Firma ist überall regelbesteuert und schreibt an einen Inlandskunden.
    /// Die Referenz-Fixtures behalten ihre Sonderfälle (Auslandskunde, Kleinunternehmer) für die Referenztests.
    static func sampleDocument(_ name: String) throws -> Data {
        let domestic = try XCTUnwrap(try JSONSerialization.jsonObject(with: RenderFixtures.data("invoice.json")) as? [String: Any])["recipient"]
        return try RenderFixtures.document(name) { doc in
            doc["recipient"] = domestic
            guard name == "credit_note" else { return }
            // Gutschrift über 1.234,50 € netto mit 19 %: 234,555 → 234,56 € (kaufmännisch gerundet)
            doc["tax_regime"] = "standard"
            doc["lines"] = (doc["lines"] as? [[String: Any]] ?? []).map { var l = $0; l["tax_rate"] = "19.0000"; return l }
            doc["tax_total"] = "-234.56"; doc["gross_total"] = "-1469.06"
            doc["tax_totals"] = [["rate": "19.0000", "net": "-1234.50", "tax": "-234.56", "gross": "-1469.06"]]
        }
    }

    /// Langer Beleg mit gleichmäßigen, einzeiligen Positionstexten (60 Positionen) für die Beispiele.
    static func longDocument() throws -> Data {
        try RenderFixtures.document("order_confirmation") { doc in
            doc["lines"] = (doc["lines"] as? [[String: Any]] ?? []).enumerated().map { index, line in
                var l = line; l["description"] = String(format: "Position %02d: Montage Innenausbau", index + 1); return l
            }
        }
    }

    /// Mitte (x in pt) der ersten Wortfolge `first … last` auf Seite 1, aus `pdftotext -bbox`.
    static func center(of first: String, to last: String, in pdf: Data) async throws -> Double? {
        try await box(of: first, to: last, in: pdf)?.center
    }

    /// Mitte (x) und Oberkante (y, von oben) der ersten Wortfolge `first … last` auf Seite 1.
    static func box(of first: String, to last: String, in pdf: Data) async throws -> (center: Double, top: Double)? {
        let dir = try RenderFixtures.scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        try pdf.write(to: dir.appendingPathComponent("in.pdf"))
        let result = try await ToolProcess.run("pdftotext", ["-bbox", "-f", "1", "-l", "1", "in.pdf", "out.html"], workDir: dir, timeout: 60)
        XCTAssertEqual(result.exitCode, 0, result.stderr)
        let html = String(decoding: try Data(contentsOf: dir.appendingPathComponent("out.html")), as: UTF8.self)
        func attr(_ line: Substring, _ name: String) -> Double? {
            guard let r = line.range(of: name + "=\""), let end = line[r.upperBound...].firstIndex(of: "\"") else { return nil }
            return Double(line[r.upperBound..<end])
        }
        var left: Double?, top: Double?
        for line in html.split(separator: "\n") where line.contains("<word ") {
            guard let open = line.range(of: "\">"), let close = line.range(of: "</word>") else { continue }
            let word = line[open.upperBound..<close.lowerBound]
            if left == nil, word == first { left = attr(line, "xMin"); top = attr(line, "yMin") }
            if let left, let top, word == last, let right = attr(line, "xMax") { return ((left + right) / 2, top) }
        }
        return nil
    }
}

// MARK: Ohne Werkzeuge

final class InvoiceRenderStandardLayoutTests: XCTestCase {
    /// AK-R6-1: jedes Standardlayout ist ein gültiges `base`, bleibt beim Speichern (kanonische Form) und Laden erhalten; Unbekanntes wird abgelehnt.
    func testAKR6_1_modelAcceptsEveryStandardLayout() throws {
        XCTAssertEqual(InvoiceLayoutParams.bases, StandardLayoutFixture.bases)
        for base in StandardLayoutFixture.bases {
            let p = try InvoiceLayoutParams.parse(StandardLayoutFixture.params(base))
            XCTAssertEqual(p.base, base)
            XCTAssertEqual(p.document["base"] as? String, base)
            XCTAssertEqual(try InvoiceLayoutParams.fromStored(p.canonicalJSON), p, base)
        }
        var custom = StandardLayoutFixture.params("standard"); custom["base"] = "custom"
        XCTAssertThrowsError(try InvoiceLayoutParams.parse(custom)) { error in
            XCTAssertTrue((error as? HubError)?.errors.contains { $0.field == "params.base" && $0.code == "unsupported" } ?? false, "\(error)")
        }
    }

    /// AK-R6-1: die Aufbereitung gibt das gewählte Standardlayout an die Vorlage weiter, Platzhalter sind schon ersetzt.
    func testAKR6_1_prepareCarriesBaseAndFilledPlaceholders() throws {
        for base in StandardLayoutFixture.bases {
            let prepared = try InvoiceRenderData.prepare(RenderFixtures.document("invoice"), attach: false, layout: StandardLayoutFixture.layout(base))
            let layout = try XCTUnwrap(prepared.data.layout)
            XCTAssertEqual(layout.base, base)
            XCTAssertEqual(layout.headerText, "Kopftext \(prepared.data.number) für \(prepared.data.recipientLines.first ?? "")")
        }
    }
}

// MARK: Echter Renderer (Typst)

final class InvoiceRenderStandardLayoutToolTests: XCTestCase {
    private var renderer: InvoiceRenderer { InvoiceRenderer(tools: RenderFixtures.tools) }

    /// AK-R6-2: jedes Standardlayout rendert den langen Referenzfall (60 Positionen) mehrseitig: Tabellenkopf, Kopfzeile mit Belegnummer und Fußzeile
    /// auf jeder Folgeseite, „Seite x von y“, keine Position fehlt; Platzhalter gefüllt, Typst-Syntax wörtlich; gleiche Eingabe, gleiche Bytes.
    func testAKR6_2_everyStandardLayoutBreaksPagesCleanly() async throws {
        try await RenderFixtures.requireTools(qpdf: true)
        var pageCounts: [String: Int] = [:]
        var pdfs: [String: Data] = [:]
        for base in StandardLayoutFixture.bases {
            let layout = try StandardLayoutFixture.layout(base)
            let pdf = try await renderer.render(RenderFixtures.document("order_confirmation"), layout: layout)
            try RenderFixtures.keep(pdf, as: "standard-layout-\(base)")
            let text = try await RenderFixtures.extract(pdf)
            let pages = text.components(separatedBy: "=== Seitenende ===").filter { $0.contains("Position ") }
            XCTAssertGreaterThan(pages.count, 1, "\(base): mehrseitig")
            for (index, page) in pages.enumerated() {
                XCTAssertTrue(page.contains("Beschreibung"), "\(base): Tabellenkopf auf Seite \(index + 1)")
                XCTAssertTrue(page.contains("Musterbank"), "\(base): Fußzeile auf Seite \(index + 1)")
                XCTAssertTrue(page.contains("Seite \(index + 1) von \(pages.count)"), "\(base): Seitenzahl \(index + 1)")
                if index > 0 { XCTAssertTrue(page.contains("Auftragsbestätigung AB-2026-0042"), "\(base): Kopfzeile auf Folgeseite \(index + 1)") }
            }
            for n in 1...60 { XCTAssertTrue(text.contains(String(format: "Position %02d:", n)), "\(base): Position \(n)") }
            XCTAssertTrue(text.contains("Kopftext AB-2026-0042 für Kunde Beispiel AG"), "\(base): Platzhalter")
            XCTAssertTrue(text.contains("#read(\"/etc/hosts\")"), "\(base): Typst-Syntax wörtlich")
            let again = try await renderer.render(RenderFixtures.document("order_confirmation"), layout: layout)
            XCTAssertEqual(again, pdf, "\(base): gleiche Eingabe, gleiche Bytes")
            pageCounts[base] = pages.count
            pdfs[base] = pdf
        }
        XCTAssertLessThan(pageCounts["compact"] ?? 99, pageCounts["standard"] ?? 0, "kompakt braucht weniger Seiten")
        XCTAssertNotEqual(pdfs["classic"], pdfs["standard"])
    }

    /// AK-R6-2: die Layouts unterscheiden sich sichtbar im Briefkopf: Absender rechts (standard), links (compact), mittig (classic).
    func testAKR6_2_letterheadPositionDiffersPerStandardLayout() async throws {
        try await RenderFixtures.requireTools(qpdf: true)
        var centers: [String: Double] = [:]
        for base in StandardLayoutFixture.bases {
            let pdf = try await renderer.render(RenderFixtures.document("invoice"), layout: StandardLayoutFixture.layout(base))
            centers[base] = try await StandardLayoutFixture.center(of: "Beispiel", to: "GmbH", in: pdf)
        }
        let page = 595.3
        XCTAssertGreaterThan(try XCTUnwrap(centers["standard"]), page * 0.6, "standard: rechts")
        XCTAssertLessThan(try XCTUnwrap(centers["compact"]), page * 0.3, "compact: links")
        XCTAssertEqual(try XCTUnwrap(centers["classic"]), page / 2, accuracy: 20, "classic: mittig")
    }

    /// AK-R6-2: alle fünf Belegarten rendern in jedem Standardlayout; der Lieferschein bleibt ohne Preise.
    func testAKR6_2_everyDocumentKindInEveryStandardLayout() async throws {
        try await RenderFixtures.requireTools(qpdf: true)
        for base in StandardLayoutFixture.bases {
            for name in RenderFixtures.cases {
                let text = try await RenderFixtures.extract(renderer.render(RenderFixtures.document(name), layout: StandardLayoutFixture.layout(base)))
                XCTAssertTrue(text.contains("Beschreibung"), "\(base)/\(name)")
                if name == "delivery_note" { XCTAssertFalse(text.contains("€"), "\(base): Lieferschein ohne Preise") }
            }
        }
    }

    /// AK-R6-2: „Klassisch“ mit Logo: das Logo steht links oder rechts neben dem mittigen Briefkopf, schiebt ihn nicht nach unten und nicht aus der Mitte.
    func testAKR6_2_classicLogoSitsBesideCenteredLetterhead() async throws {
        try await RenderFixtures.requireTools(qpdf: true)
        let logo = try await StandardLayoutFixture.logo()
        let plain = try await renderer.render(RenderFixtures.document("invoice"), layout: StandardLayoutFixture.sampleLayout("classic"))
        let plainBox = try await StandardLayoutFixture.box(of: "Beispiel", to: "GmbH", in: plain)
        let without = try XCTUnwrap(plainBox)
        for align in ["left", "right"] {
            let pdf = try await renderer.render(RenderFixtures.document("invoice"), layout: StandardLayoutFixture.sampleLayout("classic", logo: logo, align: align))
            XCTAssertTrue(String(decoding: pdf, as: UTF8.self).contains("/Image"), "\(align): Logo eingebettet")
            let found = try await StandardLayoutFixture.box(of: "Beispiel", to: "GmbH", in: pdf)
            let with = try XCTUnwrap(found, align)
            XCTAssertEqual(with.center, 595.3 / 2, accuracy: 20, "\(align): Briefkopf bleibt mittig")
            XCTAssertEqual(with.top, without.top, accuracy: 3, "\(align): Logo in derselben Zeile wie der Briefkopf")
        }
    }

    /// Beispiel-Belege für die Abnahme (gehen mit `LH_RENDER_OUT` auch an veraPDF): jede Belegart in jedem Standardlayout mit Logo, der lange Beleg
    /// mehrseitig, die beiden anderen Schriften und die Vorschau mit Entwurfshinweis. Nur erfundene Daten, normaler Fußtext.
    func testAKR6_4_sampleDocumentsForEveryLayoutKindFontAndPreview() async throws {
        try await RenderFixtures.requireTools(qpdf: true)
        let logo = try await StandardLayoutFixture.logo()
        let align = ["standard": "right", "compact": "left", "classic": "left"]
        for base in StandardLayoutFixture.bases {
            let layout = try StandardLayoutFixture.sampleLayout(base, logo: logo, align: align[base] ?? "right")
            for name in RenderFixtures.cases {
                let pdf = try await renderer.render(StandardLayoutFixture.sampleDocument(name), layout: layout)
                try RenderFixtures.keep(pdf, as: "sample-\(base)-\(name)")
                let text = try await RenderFixtures.extract(pdf)
                XCTAssertTrue(text.contains("Seite 1 von"), "\(base)/\(name)")
                XCTAssertFalse(text.contains("#read"), "\(base)/\(name): kein Testtext")
                // stimmige Steuerdaten: dieselbe Firma ist überall regelbesteuert, Kunde im Inland
                XCTAssertFalse(text.contains("ATU"), "\(base)/\(name): kein Auslandskunde mit deutscher USt")
                XCTAssertFalse(text.contains("§ 19 UStG"), "\(base)/\(name): kein Kleinunternehmerhinweis")
                if name == "credit_note" { XCTAssertTrue(text.contains("19 %"), "\(base): Gutschrift mit 19 % USt") }
                XCTAssertTrue(String(decoding: pdf, as: UTF8.self).contains("/Image"), "\(base)/\(name): Logo")
            }
            let long = try await renderer.render(StandardLayoutFixture.longDocument(), layout: layout)
            try RenderFixtures.keep(long, as: "sample-\(base)-long")
            let text = try await RenderFixtures.extract(long)
            XCTAssertFalse(text.hasPrefix("Seiten: 1\n"), "\(base): mehrseitig")
            XCTAssertTrue(text.contains("Seite 2 von"), base)

            let preview = try await renderer.render(RenderFixtures.document("invoice") { $0["status"] = "preview"; $0["number"] = "ENTWURF" }, layout: layout)
            try RenderFixtures.keep(preview, as: "sample-\(base)-preview")
            let previewText = try await RenderFixtures.extract(preview)
            XCTAssertTrue(previewText.contains("ENTWURF – Vorschau, kein gültiger Beleg"), base)
        }
        for (base, font, embedded) in [("classic", "Libertinus Serif", "LibertinusSerif"), ("compact", "New Computer Modern", "NewCM")] {
            let pdf = try await renderer.render(RenderFixtures.document("invoice"), layout: StandardLayoutFixture.sampleLayout(base, font: font, logo: logo, align: "right"))
            try RenderFixtures.keep(pdf, as: "sample-\(base)-font-\(embedded)")
            XCTAssertTrue(String(decoding: pdf, as: UTF8.self).contains(embedded), "\(base): \(font) eingebettet")
        }
    }
}
