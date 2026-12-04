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

    /// Mitte (x in pt) der ersten Wortfolge `first … last` auf Seite 1, aus `pdftotext -bbox`.
    static func center(of first: String, to last: String, in pdf: Data) async throws -> Double? {
        let dir = try RenderFixtures.scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        try pdf.write(to: dir.appendingPathComponent("in.pdf"))
        let result = try await ToolProcess.run("pdftotext", ["-bbox", "-f", "1", "-l", "1", "in.pdf", "out.html"], workDir: dir, timeout: 60)
        XCTAssertEqual(result.exitCode, 0, result.stderr)
        let html = String(decoding: try Data(contentsOf: dir.appendingPathComponent("out.html")), as: UTF8.self)
        func attr(_ line: Substring, _ name: String) -> Double? {
            guard let r = line.range(of: name + "=\""), let end = line[r.upperBound...].firstIndex(of: "\"") else { return nil }
            return Double(line[r.upperBound..<end])
        }
        var left: Double?
        for line in html.split(separator: "\n") where line.contains("<word ") {
            guard let open = line.range(of: "\">"), let close = line.range(of: "</word>") else { continue }
            let word = line[open.upperBound..<close.lowerBound]
            if left == nil, word == first { left = attr(line, "xMin") }
            if let left, word == last, let right = attr(line, "xMax") { return (left + right) / 2 }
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
}
