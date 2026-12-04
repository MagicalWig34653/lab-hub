import Foundation
import XCTest
@testable import BridgeCore
#if canImport(PDFKit)
import PDFKit
#endif

final class PDFWriterTests: XCTestCase {
    func testBuildsOnePDFFromPNGPages() throws {
        let dir = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let pages = [
            (makePNG(width: 620, height: 877, colorType: 0, dpi: 75), "gray.png"),
            (makePNG(width: 31, height: 44, colorType: 2, dpi: nil), "rgb.png"),
            (makePNG(width: 33, height: 7, colorType: 0, bitDepth: 1, dpi: 300, value: 0xAA), "bw.png")
        ]
        var urls: [URL] = []
        for (data, name) in pages {
            let url = dir.appendingPathComponent(name)
            try data.write(to: url)
            urls.append(url)
        }
        let out = dir.appendingPathComponent("scan.pdf")
        try PDFWriter.write(pages: urls, fallbackDPI: 150, to: out)
        let pdf = try Data(contentsOf: out)
        XCTAssertTrue(pdf.starts(with: Data("%PDF-1.5".utf8)))
        XCTAssertTrue(String(decoding: pdf.suffix(8), as: UTF8.self).contains("%%EOF"))
        XCTAssertEqual(pdfPageCount(pdf), 3)
        let text = String(decoding: pdf, as: UTF8.self)
        XCTAssertTrue(text.contains("/MediaBox [0 0 595.2 841.92]"), "620 x 877 px bei 75 dpi aus pHYs = A4 in Punkten")
        XCTAssertTrue(text.contains("/MediaBox [0 0 14.88 21.12]"), "ohne pHYs gilt die Auflösung des Auftrags (150 dpi)")
        XCTAssertTrue(text.contains("/ColorSpace /DeviceRGB"))
        XCTAssertTrue(text.contains("/BitsPerComponent 1"))
        // Querverweistabelle zeigt auf die richtigen Objekte
        let start = try XCTUnwrap(text.range(of: "startxref\n")).upperBound
        let offset = try XCTUnwrap(Int(text[start...].prefix { $0.isNumber }))
        XCTAssertTrue(pdf[offset...].starts(with: Data("xref".utf8)))
        #if canImport(PDFKit)
        let document = try XCTUnwrap(PDFDocument(data: pdf), "PDFKit liest das PDF")
        XCTAssertEqual(document.pageCount, 3)
        #endif
    }

    func testRejectsInterlacedOrUnsupportedPNG() throws {
        let dir = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        var bad = makePNG(width: 4, height: 4, colorType: 6)   // RGBA wird nicht unterstützt
        let url = dir.appendingPathComponent("rgba.png")
        try bad.write(to: url)
        XCTAssertThrowsError(try PDFWriter.write(pages: [url], fallbackDPI: 150, to: dir.appendingPathComponent("x.pdf")))
        bad = Data("kein png".utf8)
        try bad.write(to: url)
        XCTAssertThrowsError(try PDFWriter.write(pages: [url], fallbackDPI: 150, to: dir.appendingPathComponent("x.pdf")))
    }
}

final class ConfigTests: XCTestCase {
    func testReadsEnvironmentAndTokenFile() throws {
        let dir = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let tokenFile = dir.appendingPathComponent("token")
        try "synthetic-token\n".write(to: tokenFile, atomically: true, encoding: .utf8)
        let tenant = UUID()
        let config = try BridgeConfig.fromEnvironment([
            "HUB_URL": "https://hub.example.org/", "HUB_TENANT_ID": tenant.uuidString, "HUB_TOKEN_FILE": tokenFile.path,
            "BRIDGE_NAME": "Büro", "BRIDGE_MAX_PAGES": "7", "BRIDGE_SPOOL_DIR": dir.path
        ])
        XCTAssertEqual(config.token, "synthetic-token")
        XCTAssertEqual(config.tenantID, tenant)
        XCTAssertEqual(config.name, "Büro")
        XCTAssertEqual(config.maxPages, 7)
        XCTAssertEqual(config.maxUploadBytes, 100 * 1024 * 1024)
        XCTAssertEqual(config.apiBase.absoluteString, "https://hub.example.org/api/v1/tenants/\(tenant.uuidString.lowercased())/dms")
    }

    func testRequiresHTTPSUnlessExplicitlyAllowed() throws {
        let dir = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let tokenFile = dir.appendingPathComponent("token")
        try "t".write(to: tokenFile, atomically: true, encoding: .utf8)
        var env = ["HUB_URL": "http://hub.example.org", "HUB_TENANT_ID": UUID().uuidString, "HUB_TOKEN_FILE": tokenFile.path]
        XCTAssertThrowsError(try BridgeConfig.fromEnvironment(env))
        env["BRIDGE_ALLOW_HTTP"] = "true"
        XCTAssertNoThrow(try BridgeConfig.fromEnvironment(env))
        XCTAssertThrowsError(try BridgeConfig.fromEnvironment(["HUB_URL": "https://hub.example.org", "HUB_TENANT_ID": "x", "HUB_TOKEN_FILE": tokenFile.path]))
        XCTAssertThrowsError(try BridgeConfig.fromEnvironment(["HUB_URL": "https://hub.example.org", "HUB_TENANT_ID": UUID().uuidString, "HUB_TOKEN_FILE": dir.appendingPathComponent("fehlt").path]))
        XCTAssertThrowsError(try BridgeConfig.fromEnvironment(["HUB_URL": "https://hub.example.org", "HUB_TENANT_ID": UUID().uuidString, "HUB_TOKEN_FILE": tokenFile.path, "BRIDGE_MAX_PAGES": "0"]))
    }

    func testUploadQueryEncodesReservedCharacters() throws {
        let url = HTTPHub.uploadURL(base: URL(string: "https://hub.example.org/api/v1/tenants/t/dms")!, filename: "Scan 2026-12-04.pdf",
                                    params: ScanParams(source: "flatbed", resolution: 300, color: "color", format: "a4", title: "A+B & C/D", documentTypeID: nil, archive: true))
        XCTAssertEqual(url.absoluteString, "https://hub.example.org/api/v1/tenants/t/dms/share?filename=Scan%202026-12-04.pdf&title=A%2BB%20%26%20C%2FD&archive=true")
    }

    func testToolRunnerStopsChildThatIgnoresSIGTERM() async throws {
        // Zeitlimit muss auch greifen, wenn SIGTERM nicht ankommt (unter Linux geerbte Signalsperre): Rückfall auf SIGKILL
        let python = "/usr/bin/python3"
        guard FileManager.default.isExecutableFile(atPath: python) else { throw XCTSkip("python3 fehlt") }
        let scratch = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: scratch) }
        let start = Date()
        let result = try await ToolRunner.run(python, ["-I", "-c", "import signal, time\nsignal.signal(signal.SIGTERM, signal.SIG_IGN)\nprint('ready', flush=True)\ntime.sleep(60)"],
                                              environment: [:], timeoutSeconds: 1, scratch: scratch)
        XCTAssertTrue(result.timedOut)
        XCTAssertLessThan(Date().timeIntervalSince(start), 15, "SIGKILL nach SIGTERM")
    }
}
