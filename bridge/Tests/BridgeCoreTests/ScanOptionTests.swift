import Foundation
import XCTest
@testable import BridgeCore

/// AK-BR2-4: Parameter nur aus der Positivliste und den gemeldeten Fähigkeiten, Werte als eigene Argumente (kein Shell-Aufruf).
final class ScanOptionTests: XCTestCase {
    func testSHA256KnownVectors() {
        XCTAssertEqual(SHA256.hex(""), "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
        XCTAssertEqual(SHA256.hex("abc"), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        XCTAssertEqual(SHA256.hex(String(repeating: "a", count: 1000)), "41edece42d63e8d9bf515a9ba6932e1c20cbc9f5a5d134645adb5db1b9737ea3")
    }

    func testParsesSANETestBackendOptions() throws {
        let options = DeviceOptions.parse(try fixture("scanimage-A-test.txt"))
        XCTAssertEqual(options.capabilities.sources, ["flatbed", "adf"])
        XCTAssertEqual(options.capabilities.colorModes, ["gray", "color"])
        XCTAssertEqual(options.capabilities.resolutions, [75, 100, 150, 200, 300, 600, 1200], "Bereich 1..1200 wird auf übliche Stufen abgebildet")
        XCTAssertEqual(options.capabilities.formats, ["a4"], "Fläche 200 x 200 mm: kein Format passt ganz, A4 wird auf die Fläche begrenzt")
        XCTAssertEqual(options.sourceValues["adf"], "Automatic Document Feeder")
        XCTAssertEqual(options.maxWidth, 200)
    }

    func testParsesAirscanOptions() throws {
        let options = DeviceOptions.parse(try fixture("scanimage-A-airscan.txt"))
        XCTAssertEqual(options.capabilities.sources, ["flatbed", "adf"])
        XCTAssertEqual(options.capabilities.colorModes, ["color", "gray"])
        XCTAssertEqual(options.capabilities.resolutions, [75, 150, 300])
        XCTAssertEqual(options.capabilities.formats, ["a4", "letter"])
        XCTAssertEqual(options.sourceValues["adf"], "ADF")
    }

    func testMapsDuplexAndLineart() {
        let options = DeviceOptions.parse("""
              --source Flatbed|ADF|ADF Duplex [Flatbed]
              --mode Color|Gray|Lineart [Color]
              --resolution 30|75|150|600|2400dpi [150]
            """)
        XCTAssertEqual(options.capabilities.sources, ["flatbed", "adf", "adf_duplex"])
        XCTAssertEqual(options.capabilities.colorModes, ["color", "gray", "bw"])
        XCTAssertEqual(options.capabilities.resolutions, [75, 150, 600], "nur 50..1200 dpi")
        XCTAssertEqual(options.capabilities.formats, ["a4"], "ohne Geometrie-Optionen: A4 als Vorgabe")
    }

    func testDeviceWithoutSourceOptionIsFlatbed() {
        let options = DeviceOptions.parse("    --resolution 300dpi [300]\n    --mode Color [Color]\n")
        XCTAssertEqual(options.capabilities.sources, ["flatbed"])
        XCTAssertNil(options.sourceValues["flatbed"], "ohne --source wird keine Quelle übergeben")
    }

    func testParsesDeviceList() {
        let list = DeviceList.parse("test:0\tNoname frontend-tester\nairscan:e0:E2E eSCL\teSCL E2E eSCL\n\nkaputt\n")
        XCTAssertEqual(list.map(\.name), ["test:0", "airscan:e0:E2E eSCL"])
        XCTAssertEqual(list.map(\.label), ["Noname frontend-tester", "eSCL E2E eSCL"])
        XCTAssertEqual(DeviceList.key(for: "test:0"), SHA256.hex("test:0"))
    }

    func testDeviceLabelIsCleanedForTheHub() {
        let list = DeviceList.parse("-evil\tx\nok:1\t\u{7}Bell\u{200B}Name" + String(repeating: "x", count: 200) + "\n")
        XCTAssertEqual(list.map(\.name), ["ok:1"], "Gerätenamen mit führendem Minus werden nie als Argument benutzt")
        XCTAssertEqual(list[0].label.count, 100)
        XCTAssertTrue(list[0].label.hasPrefix("BellName"))
    }

    func testBuildsArgumentListForADF() throws {
        let device = testDevice()
        let params = ScanParams(source: "adf", resolution: 150, color: "gray", format: "a4", archive: false)
        let args = try ScanArguments.build(device: device, params: params, pattern: "/tmp/job/page-%d.png", firstPage: 3)
        XCTAssertEqual(args, ["--device-name=test:0", "--format=png", "--source=Automatic Document Feeder", "--mode=Gray", "--resolution=150",
                              "-x", "210", "-y", "297", "--batch=/tmp/job/page-%d.png", "--batch-start=3"])
    }

    func testFlatbedScansOnePageAndLetterIsClamped() throws {
        let params = ScanParams(source: "flatbed", resolution: 300, color: "color", format: "letter", archive: false)
        let args = try ScanArguments.build(device: testDevice(), params: params, pattern: "/w/p-%d.png", firstPage: 1)
        XCTAssertEqual(Array(args.suffix(7)), ["-x", "215.9", "-y", "279.4", "--batch=/w/p-%d.png", "--batch-start=1", "--batch-count=1"])
        XCTAssertTrue(args.contains("--source=Flatbed"))
        XCTAssertTrue(args.contains("--mode=Color"))
    }

    func testRejectsValuesOutsideAllowlistOrCapabilities() {
        let device = testDevice()
        let bad: [ScanParams] = [
            ScanParams(source: "adf_duplex", resolution: 150, color: "gray", format: "a4", archive: false),      // Gerät kann es nicht
            ScanParams(source: "flatbed", resolution: 151, color: "gray", format: "a4", archive: false),         // Auflösung nicht gemeldet
            ScanParams(source: "flatbed", resolution: 150, color: "bw", format: "a4", archive: false),           // Farbe nicht gemeldet
            ScanParams(source: "flatbed", resolution: 150, color: "gray", format: "a3", archive: false),         // nicht in der Positivliste
            ScanParams(source: "flatbed; rm -rf /", resolution: 150, color: "gray", format: "a4", archive: false),
            ScanParams(source: "--device-name=x", resolution: 150, color: "gray", format: "a4", archive: false)
        ]
        for params in bad {
            XCTAssertThrowsError(try ScanArguments.build(device: device, params: params, pattern: "/w/p-%d.png", firstPage: 1), params.source) { error in
                XCTAssertEqual((error as? ScanError)?.code, "params_invalid")
            }
        }
    }

    func testNoShellInvocationInSources() throws {
        // AK-BR2-4: Werkzeuge nur über ToolRunner (executableURL + Argumentliste); keine Shell im Quelltext der Bridge
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Sources")
        let files = try XCTUnwrap(FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" })
        XCTAssertGreaterThan(files.count, 3)
        for file in files {
            let text = try String(contentsOf: file, encoding: .utf8)
            for forbidden in ["/bin/sh", "/bin/bash", "\"sh\"", "\"bash\"", "\"-c\"", "system(", "popen("] {
                XCTAssertFalse(text.contains(forbidden), "\(file.lastPathComponent) enthält \(forbidden)")
            }
        }
    }
}
