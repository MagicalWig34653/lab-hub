import Foundation
#if canImport(Glibc)
import Glibc
#endif
import XCTest
@testable import BridgeCore

/// Echte SANE-Werkzeuge im Container (bridge/Dockerfile, Stufe `test`): `scanimage` mit dem Backend `test` (AK-BR2-1) und sane-airscan gegen die
/// eSCL-Attrappe über einen festen Eintrag in airscan.conf (AK-BR2-3). Ohne `scanimage` (macOS) überspringen sich die Tests sichtbar.
final class SANEIntegrationTests: XCTestCase {
    private var configDir: URL!
    private var work: URL!
    private var fake: Process?

    override func setUpWithError() throws {
        guard FileManager.default.isExecutableFile(atPath: SANEScanner.defaultScanimage) else {
            throw XCTSkip("scanimage fehlt (nur im Bridge-Test-Image)")
        }
        configDir = try temporaryDirectory()
        work = try temporaryDirectory()
    }

    override func tearDownWithError() throws {
        // kein waitUntilExit: unter Linux blieb ein synchrones Warten im Test hängen; begrenzt auf das Ende der Attrappe warten
        // SIGKILL: SIGTERM kam beim aus dem Test gestarteten Prozess unter Linux nicht an (gesperrte Signale geerbt), die Attrappe überlebte
        if let fake, fake.isRunning {
            kill(fake.processIdentifier, SIGKILL)
            for _ in 0..<50 where fake.isRunning { Thread.sleep(forTimeInterval: 0.1) }
        }
        if let configDir { try? FileManager.default.removeItem(at: configDir) }
        if let work { try? FileManager.default.removeItem(at: work) }
    }

    private func scanner(backends: String, airscan: String? = nil) throws -> SANEScanner {
        try backends.write(to: configDir.appendingPathComponent("dll.conf"), atomically: true, encoding: .utf8)
        if let airscan { try airscan.write(to: configDir.appendingPathComponent("airscan.conf"), atomically: true, encoding: .utf8) }
        return SANEScanner(environment: ["SANE_CONFIG_DIR": configDir.path], timeoutSeconds: 120)
    }

    func testSANETestBackendMultiPageScanToPDF() async throws {
        let sane = try scanner(backends: "test\n")
        let devices = try await sane.devices()
        let device = try XCTUnwrap(devices.first { $0.name == "test:0" }, "\(devices.map(\.name))")
        XCTAssertEqual(device.options.capabilities.sources, ["flatbed", "adf"])

        let adf = try await sane.scan(device: device, params: ScanParams(source: "adf", resolution: 75, color: "gray", format: "a4", archive: false), into: work, firstPage: 1)
        XCTAssertEqual(adf.count, 10, "das test-Backend leert den Einzug nach 10 Seiten")
        let flatbed = try await sane.scan(device: device, params: ScanParams(source: "flatbed", resolution: 75, color: "color", format: "a4", archive: false), into: work, firstPage: 11)
        XCTAssertEqual(flatbed.map(\.lastPathComponent), ["page-11.png"])

        let out = work.appendingPathComponent("scan.pdf")
        try PDFWriter.write(pages: adf + flatbed, fallbackDPI: 75, to: out)
        XCTAssertEqual(pdfPageCount(try Data(contentsOf: out)), 11)
        try await assertQPDFAccepts(out, pages: 11)
    }

    func testESCLFakeThroughFixedAirscanEntry() async throws {
        let python = "/usr/bin/python3"
        let script = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("test-support/escl_fake.py")
        guard FileManager.default.isExecutableFile(atPath: python), FileManager.default.fileExists(atPath: script.path) else {
            throw XCTSkip("python3 oder escl_fake.py fehlt")
        }
        let port = 18_000 + Int.random(in: 0..<2_000)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: python)
        let state = work.appendingPathComponent("escl-state.json")
        process.arguments = ["-I", script.path, "--port", String(port), "--state-file", state.path]
        process.standardOutput = FileHandle.nullDevice   // hält sonst die Ausgabe-Pipe von `swift test` offen
        process.standardError = FileHandle.nullDevice
        try process.run()
        fake = process
        try await waitForFile(state)

        let sane = try scanner(backends: "airscan\n", airscan: "[devices]\n\"E2E eSCL\" = http://127.0.0.1:\(port)/eSCL, eSCL\n\n[options]\ndiscovery = disable\n")
        let devices = try await sane.devices()
        let device = try XCTUnwrap(devices.first { $0.name == "airscan:e0:E2E eSCL" }, "\(devices.map(\.name))")
        XCTAssertEqual(device.options.capabilities.sources, ["flatbed", "adf"])
        XCTAssertEqual(device.options.capabilities.resolutions, [75, 150, 300])
        XCTAssertFalse(DeviceList.key(for: device.name).contains("127.0.0.1"))

        let pages = try await sane.scan(device: device, params: ScanParams(source: "adf", resolution: 75, color: "gray", format: "a4", archive: false), into: work, firstPage: 1)
        XCTAssertEqual(pages.count, 3, "die Attrappe liefert drei Seiten aus dem Einzug")
        let out = work.appendingPathComponent("escl.pdf")
        try PDFWriter.write(pages: pages, fallbackDPI: 75, to: out)
        try await assertQPDFAccepts(out, pages: 3)

        // die Parameter kamen als eSCL-Einstellungen an
        let jobs = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: state)) as? [[String: Any]])
        let first = try XCTUnwrap(jobs.first)
        XCTAssertEqual(first["source"] as? String, "Feeder")
        XCTAssertEqual(first["color"] as? String, "Grayscale8")
        XCTAssertEqual(first["resolution"] as? Int, 75)
    }

    /// qpdf über denselben ToolRunner wie scanimage (asynchron, mit Zeitlimit; ein synchrones waitUntilExit blieb unter Linux hängen).
    private func assertQPDFAccepts(_ pdf: URL, pages: Int) async throws {
        let qpdf = "/usr/bin/qpdf"
        guard FileManager.default.isExecutableFile(atPath: qpdf) else { return }
        let result = try await ToolRunner.run(qpdf, ["--check", pdf.path], environment: [:], timeoutSeconds: 60, scratch: work)
        let text = result.stdout + result.stderr
        XCTAssertFalse(result.timedOut, "qpdf Zeitlimit")
        XCTAssertEqual(result.status, 0, text)
        XCTAssertFalse(text.contains("WARNING"), text)
        XCTAssertTrue(text.contains("No syntax or stream encoding errors found"), text)
        XCTAssertEqual(pdfPageCount(try Data(contentsOf: pdf)), pages)
    }

    /// Die Attrappe legt die Zustandsdatei an, sobald ihr Port offen ist (kein HTTP-Client im Test, siehe escl_fake.py).
    private func waitForFile(_ file: URL) async throws {
        for _ in 0..<100 {
            if FileManager.default.fileExists(atPath: file.path) { return }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        XCTFail("eSCL-Attrappe nicht gestartet")
    }
}
