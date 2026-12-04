import Foundation
import XCTest
@testable import BridgeCore

/// Ablauf eines Auftrags gegen einen Hub im Speicher: Seiten, Befehle, PDF, Upload mit `scan-<job>`, Abbruch, Neustart (AK-BR2-5).
final class BridgeFlowTests: XCTestCase {
    var spool: URL!
    var work: URL!

    override func setUpWithError() throws {
        spool = try temporaryDirectory()
        work = try temporaryDirectory()
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: spool)
        try? FileManager.default.removeItem(at: work)
    }

    private func job(_ params: ScanParams, device: ScannerDevice = testDevice()) -> ClaimedJob {
        ClaimedJob(id: UUID(), deviceKey: DeviceList.key(for: device.name), params: params, leaseSeconds: 60)
    }

    private func bridge(_ hub: FakeHub, _ scanner: FakeScanner, configure: (inout BridgeConfig) -> Void = { _ in }) -> Bridge {
        var config = testConfig(spool: spool, work: work)
        configure(&config)
        return Bridge(config: config, hub: hub, scanner: scanner)
    }

    func testRegistersDevicesWithHashedKeyAndCapabilities() async throws {
        let hub = FakeHub()
        let b = bridge(hub, FakeScanner(device: testDevice(name: "airscan:e0:Büro")))
        try await b.refreshDevices()
        let regs = await hub.registrations
        XCTAssertEqual(regs.count, 1)
        XCTAssertEqual(regs[0][0].key, SHA256.hex("airscan:e0:Büro"))
        XCTAssertFalse(regs[0][0].key.contains("airscan"), "keine Gerätekennung im Klartext an den Hub")
        XCTAssertEqual(regs[0][0].capabilities.sources, ["flatbed", "adf"])
    }

    func testMultiPageScanBecomesOneDocument() async throws {
        let hub = FakeHub()
        let scanner = FakeScanner(device: testDevice(), pagesPerRound: 2)
        let b = bridge(hub, scanner)
        try await b.refreshDevices()
        let j = job(ScanParams(source: "adf", resolution: 150, color: "gray", format: "a4", title: "Synthetischer Scan", archive: true))
        await hub.enqueue(j)
        // Nutzer: nach der ersten Runde „nächste Seite“, nach der zweiten erst ein leeres Lebenszeichen, dann „fertig“
        await hub.script(j.id, [["next_page"], [], ["finish"]])
        let ran = try await b.pollOnce()
        XCTAssertTrue(ran)

        let states = await hub.states(j.id)
        XCTAssertEqual(states, ["scanning", "waiting_for_page", "scanning", "waiting_for_page", "uploading", "done"])
        XCTAssertEqual(scanner.rounds.count, 2)
        XCTAssertTrue(scanner.rounds[1].contains("--batch-start=3"), "zweite Runde zählt die Seiten weiter")
        let uploads = await hub.uploads
        XCTAssertEqual(uploads.count, 1)
        XCTAssertEqual(uploads[0].key, "scan-\(j.id.uuidString.lowercased())")
        XCTAssertEqual(uploads[0].title, "Synthetischer Scan")
        XCTAssertTrue(uploads[0].archive)
        XCTAssertTrue(uploads[0].filename.hasSuffix(".pdf"))
        XCTAssertEqual(pdfPageCount(uploads[0].bytes), 4)
        let done = await hub.lastReport(j.id, state: "done")
        XCTAssertEqual(done?.pages, 4)
        let v1 = await hub.documents[uploads[0].key]
        XCTAssertEqual(done?.documentID, v1)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: spool.path), [], "Zwischenablage nach Erfolg leer")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: work.path), [], "Arbeitsverzeichnis aufgeräumt")
    }

    func testNoJobReturnsFalse() async throws {
        let b = bridge(FakeHub(), FakeScanner(device: testDevice()))
        try await b.refreshDevices()
        let ran = try await b.pollOnce()
        XCTAssertFalse(ran)
    }

    func testCancelWhileWaitingUploadsNothing() async throws {
        let hub = FakeHub()
        let b = bridge(hub, FakeScanner(device: testDevice()))
        try await b.refreshDevices()
        let j = job(ScanParams(source: "flatbed", resolution: 150, color: "gray", format: "a4", archive: false))
        await hub.enqueue(j)
        await hub.script(j.id, [["cancel"]])
        _ = try await b.pollOnce()
        let v2 = await hub.states(j.id)
        XCTAssertEqual(v2, ["scanning", "waiting_for_page", "cancelled"])
        let v3 = await hub.uploads.count
        XCTAssertEqual(v3, 0)
    }

    func testCancelDuringScanStopsTheScanner() async throws {
        let hub = FakeHub()
        let scanner = FakeScanner(device: testDevice())
        scanner.hangUntilCancelled = true
        let b = bridge(hub, scanner) { $0.heartbeatSeconds = 0.01 }
        try await b.refreshDevices()
        let j = job(ScanParams(source: "adf", resolution: 150, color: "gray", format: "a4", archive: false))
        await hub.enqueue(j)
        await hub.script(j.id, [[], ["cancel"]])   // Lebenszeichen während des Scans melden den Abbruch
        _ = try await b.pollOnce()
        let v4 = await hub.states(j.id)
        XCTAssertEqual(v4, ["scanning", "cancelled"])
        let v5 = await hub.uploads.count
        XCTAssertEqual(v5, 0)
    }

    func testPageWaitTimeoutFinishesWithScannedPages() async throws {
        let hub = FakeHub()
        let b = bridge(hub, FakeScanner(device: testDevice())) { $0.pageWaitSeconds = 0.05 }
        try await b.refreshDevices()
        let j = job(ScanParams(source: "flatbed", resolution: 150, color: "gray", format: "a4", archive: false))
        await hub.enqueue(j)
        _ = try await b.pollOnce()
        let v6 = await hub.states(j.id)
        XCTAssertEqual(v6, ["scanning", "waiting_for_page", "uploading", "done"], "gescannte Seiten gehen nicht verloren")
    }

    func testUnknownDeviceAndInvalidParamsFail() async throws {
        let hub = FakeHub()
        let b = bridge(hub, FakeScanner(device: testDevice()))
        try await b.refreshDevices()
        let unknown = ClaimedJob(id: UUID(), deviceKey: SHA256.hex("weg"), params: ScanParams(source: "flatbed", resolution: 150, color: "gray", format: "a4", archive: false), leaseSeconds: 60)
        let invalid = job(ScanParams(source: "adf_duplex", resolution: 150, color: "gray", format: "a4", archive: false))
        await hub.enqueue(unknown)
        await hub.enqueue(invalid)
        _ = try await b.pollOnce()
        _ = try await b.pollOnce()
        let v7 = await hub.lastReport(unknown.id, state: "failed")?.errorCode
        XCTAssertEqual(v7, "device_unknown")
        let v8 = await hub.lastReport(invalid.id, state: "failed")?.errorCode
        XCTAssertEqual(v8, "params_invalid")
    }

    func testTooManyPagesFails() async throws {
        let hub = FakeHub()
        let b = bridge(hub, FakeScanner(device: testDevice(), pagesPerRound: 3)) { $0.maxPages = 2 }
        try await b.refreshDevices()
        let j = job(ScanParams(source: "adf", resolution: 150, color: "gray", format: "a4", archive: false))
        await hub.enqueue(j)
        _ = try await b.pollOnce()
        let v9 = await hub.lastReport(j.id, state: "failed")?.errorCode
        XCTAssertEqual(v9, "too_many_pages")
        let v10 = await hub.uploads.count
        XCTAssertEqual(v10, 0)
    }

    func testTooLargeFails() async throws {
        let hub = FakeHub()
        let b = bridge(hub, FakeScanner(device: testDevice())) { $0.maxUploadBytes = 100 }
        try await b.refreshDevices()
        let j = job(ScanParams(source: "flatbed", resolution: 150, color: "gray", format: "a4", archive: false))
        await hub.enqueue(j)
        await hub.script(j.id, [["finish"]])
        _ = try await b.pollOnce()
        let v11 = await hub.lastReport(j.id, state: "failed")?.errorCode
        XCTAssertEqual(v11, "too_large")
    }

    /// AK-BR2-5: Upload bricht ab, Prozess endet; ein neuer Prozess mit derselben Zwischenablage lädt genau einmal unter demselben Schlüssel hoch.
    func testUploadAbortAndRestartWithoutLossOrDuplicate() async throws {
        let hub = FakeHub()
        await hub.setFailUploads(1)
        let first = bridge(hub, FakeScanner(device: testDevice(), pagesPerRound: 2))
        try await first.refreshDevices()
        let j = job(ScanParams(source: "adf", resolution: 150, color: "gray", format: "a4", archive: false))
        await hub.enqueue(j)
        await hub.script(j.id, [["finish"]])
        _ = try await first.pollOnce()
        let v12 = await hub.states(j.id)
        XCTAssertEqual(v12, ["scanning", "waiting_for_page", "uploading"], "nach dem Abbruch kein done und kein failed")
        let v13 = await hub.uploads.count
        XCTAssertEqual(v13, 0)
        XCTAssertEqual(Set(try FileManager.default.contentsOfDirectory(atPath: spool.path)), ["\(j.id.uuidString.lowercased()).pdf", "\(j.id.uuidString.lowercased()).json"])

        // „Neustart“: neue Instanz, gleiche Zwischenablage; Arbeitsverzeichnis (tmpfs) ist leer
        try FileManager.default.removeItem(at: work)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        let second = bridge(hub, FakeScanner(device: testDevice()))
        await second.deliverSpool()
        await second.deliverSpool()   // nichts mehr offen: kein zweiter Upload
        let uploads = await hub.uploads
        XCTAssertEqual(uploads.count, 1)
        XCTAssertEqual(uploads[0].key, "scan-\(j.id.uuidString.lowercased())")
        XCTAssertEqual(pdfPageCount(uploads[0].bytes), 2)
        let v14 = await hub.lastReport(j.id, state: "done")?.pages
        XCTAssertEqual(v14, 2)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: spool.path), [])
    }

    /// Antwort auf `done` geht verloren: nächster Versuch lädt erneut hoch, der Hub liefert dasselbe Dokument (kein Doppel).
    func testLostDoneReportRetriesIdempotently() async throws {
        let hub = FakeHub()
        let b = bridge(hub, FakeScanner(device: testDevice()))
        try await b.refreshDevices()
        let j = job(ScanParams(source: "flatbed", resolution: 150, color: "gray", format: "a4", archive: false))
        await hub.enqueue(j)
        await hub.script(j.id, [["finish"]])
        await hub.setFailDone(1)   // die Meldung `done` scheitert einmal (Antwort verloren)
        _ = try await b.pollOnce()
        let v15 = await hub.lastReport(j.id, state: "done")
        XCTAssertNil(v15)
        await b.deliverSpool()
        let uploads = await hub.uploads
        XCTAssertEqual(uploads.count, 2, "erneuter Upload unter demselben Schlüssel")
        XCTAssertEqual(Set(uploads.map(\.key)).count, 1)
        let v16 = await hub.documents.count
        XCTAssertEqual(v16, 1, "genau ein Dokument")
        let v17 = await hub.lastReport(j.id, state: "done")
        XCTAssertNotNil(v17)
    }

    func testRejectedUploadFailsJobAndClearsSpool() async throws {
        let hub = FakeHub()
        await hub.setRejectUpload(413)
        let b = bridge(hub, FakeScanner(device: testDevice()))
        try await b.refreshDevices()
        let j = job(ScanParams(source: "flatbed", resolution: 150, color: "gray", format: "a4", archive: false))
        await hub.enqueue(j)
        await hub.script(j.id, [["finish"]])
        _ = try await b.pollOnce()
        let v18 = await hub.lastReport(j.id, state: "failed")?.errorCode
        XCTAssertEqual(v18, "upload_rejected")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: spool.path), [])
    }

    func testExpiredSpoolEntryFails() async throws {
        let hub = FakeHub()
        await hub.setFailUploads(100)
        let b = bridge(hub, FakeScanner(device: testDevice())) { $0.spoolMaxAgeSeconds = 0 }
        try await b.refreshDevices()
        let j = job(ScanParams(source: "flatbed", resolution: 150, color: "gray", format: "a4", archive: false))
        await hub.enqueue(j)
        await hub.script(j.id, [["finish"]])
        _ = try await b.pollOnce()
        await b.deliverSpool()
        let v19 = await hub.lastReport(j.id, state: "failed")?.errorCode
        XCTAssertEqual(v19, "upload_expired")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: spool.path), [])
    }
}
