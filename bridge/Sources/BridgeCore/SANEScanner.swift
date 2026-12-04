import Foundation
#if canImport(Glibc)
import Glibc
#endif

public protocol ScannerBackend: Sendable {
    func devices() async throws -> [ScannerDevice]
    /// Eine Scan-Runde (Flachbett: eine Seite, Einzug: bis er leer ist). Liefert die Seiten als PNG-Dateien in `dir`, in Reihenfolge.
    /// Abbruch über Task-Abbruch: der Werkzeugprozess wird beendet.
    func scan(device: ScannerDevice, params: ScanParams, into dir: URL, firstPage: Int) async throws -> [URL]
}

/// Ergebnis eines Werkzeugprozesses
struct ToolResult {
    let status: Int32
    let stdout: String
    let stderr: String
    let timedOut: Bool
}

/// Startet ein Werkzeug als eigenen Prozess: ausführbare Datei plus Argumentliste, nie über eine Shell (AK-BR2-4).
enum ToolRunner {
    private final class Box: @unchecked Sendable {
        let process = Process()
        let lock = NSLock()
        var timedOut = false
    }

    static func run(_ executable: String, _ arguments: [String], environment: [String: String], timeoutSeconds: Double, scratch: URL) async throws -> ToolResult {
        let box = Box()
        let out = scratch.appendingPathComponent("tool-\(UUID().uuidString).out")
        let err = scratch.appendingPathComponent("tool-\(UUID().uuidString).err")
        FileManager.default.createFile(atPath: out.path, contents: nil)
        FileManager.default.createFile(atPath: err.path, contents: nil)
        defer {
            try? FileManager.default.removeItem(at: out)
            try? FileManager.default.removeItem(at: err)
        }
        let outHandle = try FileHandle(forWritingTo: out)
        let errHandle = try FileHandle(forWritingTo: err)
        defer {
            try? outHandle.close()
            try? errHandle.close()
        }
        box.process.executableURL = URL(fileURLWithPath: executable)
        box.process.arguments = arguments
        box.process.environment = ProcessInfo.processInfo.environment.merging(environment) { _, new in new }
        box.process.standardInput = FileHandle.nullDevice
        box.process.standardOutput = outHandle
        box.process.standardError = errHandle

        let status: Int32 = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Int32, Error>) in
                box.process.terminationHandler = { continuation.resume(returning: $0.terminationStatus) }
                do {
                    try box.process.run()
                } catch {
                    box.process.terminationHandler = nil
                    continuation.resume(throwing: error)
                    return
                }
                DispatchQueue.global().asyncAfter(deadline: .now() + timeoutSeconds) {
                    guard box.process.isRunning else { return }
                    box.lock.withLock { box.timedOut = true }
                    stop(box.process)
                }
            }
        } onCancel: {
            if box.process.isRunning { stop(box.process) }
        }
        if Task.isCancelled { throw CancellationError() }
        return ToolResult(status: status,
                          stdout: (try? String(contentsOf: out, encoding: .utf8)) ?? "",
                          stderr: (try? String(contentsOf: err, encoding: .utf8)) ?? "",
                          timedOut: box.lock.withLock { box.timedOut })
    }
}

/// SIGTERM, nach 2 s SIGKILL. Unter Linux erbt ein aus einem Dispatch-Thread gestarteter Prozess dessen gesperrte Signale; SIGTERM kam dann
/// nie an (belegt in der CI), SIGKILL lässt sich nicht sperren.
func stop(_ process: Process) {
    process.terminate()
    let pid = process.processIdentifier
    DispatchQueue.global().asyncAfter(deadline: .now() + 2) {
        if process.isRunning { kill(pid, SIGKILL) }
    }
}

/// SANE über `scanimage` (sane-backends) mit sane-airscan; die Bibliotheken lädt nur `scanimage`, nie die Bridge.
public struct SANEScanner: ScannerBackend {
    public static let defaultScanimage = "/usr/bin/scanimage"
    let scanimage: String
    let environment: [String: String]
    let timeoutSeconds: Double

    public init(scanimage: String = SANEScanner.defaultScanimage, environment: [String: String] = [:], timeoutSeconds: Double = 300) {
        self.scanimage = scanimage
        self.environment = environment
        self.timeoutSeconds = timeoutSeconds
    }

    public func devices() async throws -> [ScannerDevice] {
        let scratch = FileManager.default.temporaryDirectory
        let list = try await ToolRunner.run(scanimage, ["--formatted-device-list=\(DeviceList.format)"], environment: environment, timeoutSeconds: 60, scratch: scratch)
        guard list.status == 0 else { throw ScanError("device_list_failed") }
        var devices: [ScannerDevice] = []
        for entry in DeviceList.parse(list.stdout).prefix(16) {
            let options = try await ToolRunner.run(scanimage, ["--device-name=\(entry.name)", "--all-options"], environment: environment, timeoutSeconds: 60, scratch: scratch)
            guard options.status == 0 else { continue }   // Gerät gerade nicht erreichbar: beim nächsten Abgleich wieder
            let parsed = DeviceOptions.parse(options.stdout)
            guard !parsed.capabilities.resolutions.isEmpty else { continue }
            devices.append(ScannerDevice(name: entry.name, label: entry.label, options: parsed))
        }
        return devices
    }

    public func scan(device: ScannerDevice, params: ScanParams, into dir: URL, firstPage: Int) async throws -> [URL] {
        let round = dir.appendingPathComponent("round-\(firstPage)")
        try FileManager.default.createDirectory(at: round, withIntermediateDirectories: true)
        let args = try ScanArguments.build(device: device, params: params, pattern: round.appendingPathComponent("page-%d.png").path, firstPage: firstPage)
        let result = try await ToolRunner.run(scanimage, args, environment: environment, timeoutSeconds: timeoutSeconds, scratch: dir)
        let pages = try FileManager.default.contentsOfDirectory(at: round, includingPropertiesForKeys: [.fileSizeKey])
            .filter { $0.pathExtension == "png" && ((try? $0.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) > 0 }
            .sorted { pageNumber($0) < pageNumber($1) }
        if result.timedOut { throw ScanError("scan_timeout") }
        // Einzug leer nach mindestens einer Seite: scanimage endet mit 0; ohne Seite: Fehler (z. B. Status 7, kein Papier)
        if pages.isEmpty { throw ScanError(result.stderr.contains("out of documents") ? "no_documents" : "scan_failed") }
        if result.status != 0 { throw ScanError("scan_failed") }
        return pages
    }

    private func pageNumber(_ url: URL) -> Int {
        Int(url.deletingPathExtension().lastPathComponent.split(separator: "-").last ?? "") ?? 0
    }
}

/// Baut aus PNG-Seiten (nicht verschachtelt, Grau oder RGB, 1/8/16 Bit) ein PDF: die IDAT-Daten gehen unverändert als FlateDecode mit
/// PNG-Prädiktor ins PDF (verlustfrei, ohne Bildbibliothek). Die PDF-Ausgabe von scanimage 1.2.1 ist dafür nicht brauchbar (beschädigte
/// Querverweise, docs/handoff/WP-BR2.md).
public enum PDFWriter {
    struct PNGImage {
        let width: Int
        let height: Int
        let bitDepth: Int
        let colors: Int
        let dpi: Int?
        let data: Data
    }

    public static func write(pages: [URL], fallbackDPI: Int, to output: URL) throws {
        FileManager.default.createFile(atPath: output.path, contents: nil)
        let handle = try FileHandle(forWritingTo: output)
        defer { try? handle.close() }
        var offset = 0
        var offsets: [Int: Int] = [:]
        func emit(_ data: Data) throws {
            try handle.write(contentsOf: data)
            offset += data.count
        }
        func emit(_ text: String) throws { try emit(Data(text.utf8)) }
        func object(_ number: Int, _ body: () throws -> Void) throws {
            offsets[number] = offset
            try emit("\(number) 0 obj\n")
            try body()
            try emit("\nendobj\n")
        }

        try emit("%PDF-1.5\n%\u{E2}\u{E3}\u{CF}\u{D3}\n".data(using: .isoLatin1)!)
        let kids = pages.indices.map { "\(3 + $0 * 3) 0 R" }.joined(separator: " ")
        try object(1) { try emit("<< /Type /Catalog /Pages 2 0 R >>") }
        try object(2) { try emit("<< /Type /Pages /Kids [\(kids)] /Count \(pages.count) >>") }
        for (index, url) in pages.enumerated() {
            let image = try readPNG(url)
            let dpi = Double(image.dpi ?? fallbackDPI)
            let width = points(Double(image.width) * 72 / dpi)
            let height = points(Double(image.height) * 72 / dpi)
            let page = 3 + index * 3
            try object(page) {
                try emit("<< /Type /Page /Parent 2 0 R /MediaBox [0 0 \(width) \(height)] /Resources << /XObject << /Im0 \(page + 2) 0 R >> >> /Contents \(page + 1) 0 R >>")
            }
            let content = "q \(width) 0 0 \(height) 0 0 cm /Im0 Do Q"
            try object(page + 1) { try emit("<< /Length \(content.utf8.count) >>\nstream\n\(content)\nendstream") }
            try object(page + 2) {
                let space = image.colors == 3 ? "/DeviceRGB" : "/DeviceGray"
                try emit("<< /Type /XObject /Subtype /Image /Width \(image.width) /Height \(image.height) /ColorSpace \(space) /BitsPerComponent \(image.bitDepth)"
                         + " /Filter /FlateDecode /DecodeParms << /Predictor 15 /Colors \(image.colors) /BitsPerComponent \(image.bitDepth) /Columns \(image.width) >>"
                         + " /Length \(image.data.count) >>\nstream\n")
                try emit(image.data)
                try emit("\nendstream")
            }
        }
        let count = 3 + pages.count * 3
        let xref = offset
        var table = "xref\n0 \(count)\n0000000000 65535 f \n"
        for number in 1..<count { table += String(format: "%010d 00000 n \n", offsets[number] ?? 0) }
        try emit(table + "trailer\n<< /Size \(count) /Root 1 0 R >>\nstartxref\n\(xref)\n%%EOF\n")
    }

    static func points(_ value: Double) -> String {
        let rounded = (value * 100).rounded() / 100
        return rounded == rounded.rounded() ? String(Int(rounded)) : String(format: "%g", rounded)
    }

    static func readPNG(_ url: URL) throws -> PNGImage {
        let bytes = [UInt8](try Data(contentsOf: url))
        guard bytes.count > 33, bytes.starts(with: [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) else { throw ScanError("page_invalid") }
        func u32(_ i: Int) -> Int { Int(bytes[i]) << 24 | Int(bytes[i + 1]) << 16 | Int(bytes[i + 2]) << 8 | Int(bytes[i + 3]) }
        var i = 8
        var header: (width: Int, height: Int, depth: Int, colors: Int)?
        var dpi: Int?
        var data = Data()
        while i + 8 <= bytes.count {
            let length = u32(i)
            let type = String(decoding: bytes[(i + 4)..<(i + 8)], as: UTF8.self)
            let start = i + 8
            guard length >= 0, start + length + 4 <= bytes.count else { throw ScanError("page_invalid") }
            switch type {
            case "IHDR":
                let depth = Int(bytes[start + 8]), colorType = bytes[start + 9], interlace = bytes[start + 12]
                guard interlace == 0, [1, 8, 16].contains(depth), colorType == 0 || (colorType == 2 && depth != 1) else { throw ScanError("page_invalid") }
                header = (u32(start), u32(start + 4), depth, colorType == 2 ? 3 : 1)
            case "pHYs":
                if length == 9, bytes[start + 8] == 1, u32(start) > 0 { dpi = Int((Double(u32(start)) * 0.0254).rounded()) }
            case "IDAT":
                data.append(contentsOf: bytes[start..<(start + length)])
            case "IEND":
                guard let header, !data.isEmpty else { throw ScanError("page_invalid") }
                return PNGImage(width: header.width, height: header.height, bitDepth: header.depth, colors: header.colors, dpi: dpi, data: data)
            default:
                break
            }
            i = start + length + 4
        }
        throw ScanError("page_invalid")
    }
}
