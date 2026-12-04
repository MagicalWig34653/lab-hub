import Foundation
import XCTest
@testable import BridgeCore

/// Erzeugt ein gültiges, nicht verschachteltes PNG ohne zlib (Deflate mit gespeicherten Blöcken), nur für Tests.
func makePNG(width: Int, height: Int, colorType: UInt8, bitDepth: UInt8 = 8, dpi: Int? = nil, value: UInt8 = 200) -> Data {
    let channels = colorType == 2 ? 3 : 1
    let rowBytes = (width * channels * Int(bitDepth) + 7) / 8
    var raw = [UInt8]()
    for _ in 0..<height {
        raw.append(0)                                         // Filter „None“
        raw.append(contentsOf: [UInt8](repeating: value, count: rowBytes))
    }
    var z: [UInt8] = [0x78, 0x01]
    var offset = 0
    repeat {
        let n = min(65_535, raw.count - offset)
        let last: UInt8 = offset + n >= raw.count ? 1 : 0
        z.append(last)
        z.append(contentsOf: [UInt8(n & 0xff), UInt8(n >> 8), UInt8(~n & 0xff), UInt8((~n >> 8) & 0xff)])
        z.append(contentsOf: raw[offset..<offset + n])
        offset += n
    } while offset < raw.count
    var a: UInt32 = 1, b: UInt32 = 0
    for byte in raw { a = (a + UInt32(byte)) % 65_521; b = (b + a) % 65_521 }
    z.append(contentsOf: be32((b << 16) | a))

    var png: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
    func chunk(_ type: String, _ data: [UInt8]) {
        let t = Array(type.utf8)
        png.append(contentsOf: be32(UInt32(data.count)))
        png.append(contentsOf: t)
        png.append(contentsOf: data)
        png.append(contentsOf: be32(crc32(t + data)))
    }
    chunk("IHDR", be32(UInt32(width)) + be32(UInt32(height)) + [bitDepth, colorType, 0, 0, 0])
    if let dpi {
        let ppm = UInt32((Double(dpi) / 0.0254).rounded())
        chunk("pHYs", be32(ppm) + be32(ppm) + [1])
    }
    // zwei IDAT-Blöcke: der Leser muss sie aneinanderhängen
    let mid = z.count / 2
    chunk("IDAT", Array(z[..<mid]))
    chunk("IDAT", Array(z[mid...]))
    chunk("IEND", [])
    return Data(png)
}

private func be32(_ v: UInt32) -> [UInt8] { [UInt8(v >> 24), UInt8((v >> 16) & 0xff), UInt8((v >> 8) & 0xff), UInt8(v & 0xff)] }

private func crc32(_ bytes: [UInt8]) -> UInt32 {
    var crc: UInt32 = 0xFFFF_FFFF
    for byte in bytes {
        crc ^= UInt32(byte)
        for _ in 0..<8 { crc = (crc >> 1) ^ (crc & 1 == 1 ? 0xEDB8_8320 : 0) }
    }
    return ~crc
}

func fixture(_ name: String) throws -> String {
    let url = try XCTUnwrap(Bundle.module.url(forResource: "Fixtures/\(name)", withExtension: nil))
    return try String(contentsOf: url, encoding: .utf8)
}

func temporaryDirectory() throws -> URL {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("bridge-test-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

/// Seiten in einem PDF zählen (Objekte `/Type /Page`), reicht für die eigenen PDFs der Bridge.
func pdfPageCount(_ data: Data) -> Int {
    let text = String(decoding: data, as: UTF8.self)
    return text.components(separatedBy: "/Type /Page ").count - 1
}

/// Ein Hub im Speicher mit dem Verhalten der echten Routen, soweit die Bridge es braucht (Zustände, Befehle, idempotenter Upload).
actor FakeHub: HubAPI {
    struct Upload { let key: String; let filename: String; let bytes: Data; let title: String?; let archive: Bool }
    var registrations: [[DeviceRegistration]] = []
    var queue: [ClaimedJob] = []
    var reports: [(UUID, JobReport)] = []
    var uploads: [Upload] = []
    var documents: [String: UUID] = [:]               // Idempotency-Key -> Dokument
    var commands: [UUID: [String]] = [:]               // Befehle, die beim nächsten Bericht gemeldet werden
    var scriptedCommands: [UUID: [[String]]] = [:]     // je Bericht ohne Zustand die nächste Befehlsliste
    var failUploads = 0                                // so viele Uploads scheitern vorübergehend (Netz)
    var rejectUploadStatus: Int?                       // Upload wird mit diesem Status abgewiesen
    var failDone = 0                                   // so viele `done`-Meldungen scheitern vorübergehend

    func enqueue(_ job: ClaimedJob) { queue.append(job) }
    func script(_ job: UUID, _ steps: [[String]]) { scriptedCommands[job] = steps }
    func setFailUploads(_ n: Int) { failUploads = n }
    func setRejectUpload(_ status: Int?) { rejectUploadStatus = status }
    func setFailDone(_ n: Int) { failDone = n }

    func register(name: String, version: String, devices: [DeviceRegistration]) async throws { registrations.append(devices) }

    func claim() async throws -> ClaimedJob? { queue.isEmpty ? nil : queue.removeFirst() }

    func report(job: UUID, _ report: JobReport) async throws -> ReportResult {
        if report.state == "done", failDone > 0 { failDone -= 1; throw HubFailure.transient("report") }
        reports.append((job, report))
        var cmds: [String] = []
        if report.state == nil, var steps = scriptedCommands[job], !steps.isEmpty {
            cmds = steps.removeFirst()
            scriptedCommands[job] = steps
        }
        return ReportResult(state: report.state ?? "scanning", pages: report.pages ?? 0, commands: cmds)
    }

    func upload(job: UUID, file: URL, filename: String, params: ScanParams) async throws -> UUID {
        if failUploads > 0 { failUploads -= 1; throw HubFailure.transient("upload") }
        if let status = rejectUploadStatus { throw HubFailure.rejected(status: status, code: "payload_too_large") }
        let key = "scan-\(job.uuidString.lowercased())"
        let data = try Data(contentsOf: file)
        uploads.append(Upload(key: key, filename: filename, bytes: data, title: params.title, archive: params.archive))
        if let doc = documents[key] { return doc }
        let doc = UUID()
        documents[key] = doc
        return doc
    }

    func states(_ job: UUID) -> [String] { reports.filter { $0.0 == job }.compactMap { $0.1.state } }
    func lastReport(_ job: UUID, state: String) -> JobReport? { reports.last { $0.0 == job && $0.1.state == state }?.1 }
}

/// Scanner ohne Hardware: jede Runde liefert `pagesPerRound` PNG-Seiten; zählt die Aufrufe.
final class FakeScanner: ScannerBackend, @unchecked Sendable {
    let device: ScannerDevice
    var pagesPerRound: Int
    var rounds: [[String]] = []
    var hangUntilCancelled = false
    private let lock = NSLock()

    init(device: ScannerDevice, pagesPerRound: Int = 1) {
        self.device = device
        self.pagesPerRound = pagesPerRound
    }

    func devices() async throws -> [ScannerDevice] { [device] }

    func scan(device: ScannerDevice, params: ScanParams, into dir: URL, firstPage: Int) async throws -> [URL] {
        let args = try ScanArguments.build(device: device, params: params, pattern: dir.appendingPathComponent("page-%d.png").path, firstPage: firstPage)
        lock.withLock { rounds.append(args) }
        if hangUntilCancelled {
            while !Task.isCancelled { try? await Task.sleep(nanoseconds: 5_000_000) }
            throw CancellationError()
        }
        var urls: [URL] = []
        for i in 0..<pagesPerRound {
            let url = dir.appendingPathComponent("page-\(firstPage + i).png")
            try makePNG(width: 40, height: 56, colorType: params.color == "color" ? 2 : 0, dpi: params.resolution).write(to: url)
            urls.append(url)
        }
        return urls
    }
}

func testDevice(name: String = "test:0") -> ScannerDevice {
    let options = DeviceOptions.parse("""
        All options specific to device `\(name)':
            --mode Gray|Color [Gray]
            --resolution 75|150|300dpi [150]
            --source Flatbed|Automatic Document Feeder [Flatbed]
            -x 0..215.9mm [215.9]
            -y 0..297.011mm [297.011]
        """)
    return ScannerDevice(name: name, label: "Noname frontend-tester", options: options)
}

func testConfig(spool: URL, work: URL) -> BridgeConfig {
    var c = BridgeConfig(hubURL: URL(string: "https://hub.example.org")!, tenantID: UUID(), token: "synthetic-token", spoolDir: spool, workDir: work)
    c.pollSeconds = 0.01
    c.idlePollSeconds = 0.01
    c.heartbeatSeconds = 60   // Lebenszeichen während des Scans nur im Abbruch-Test (sonst verbrauchen sie die geplanten Befehle)
    return c
}
