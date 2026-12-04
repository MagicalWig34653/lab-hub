import Foundation

/// Fehler eines Auftrags; `code` geht als `error_code` (^[a-z0-9_]{1,64}$) an den Hub, nie Gerätenamen, Pfade oder Ausgaben von Werkzeugen.
public struct ScanError: Error, Equatable {
    public let code: String
    public init(_ code: String) { self.code = code }
}

/// Positivlisten des Hubs (WP-BR1) und ihre SANE-Entsprechungen.
enum Allowlist {
    static let sources = ["flatbed", "adf", "adf_duplex"]
    static let colors = ["color", "gray", "bw"]
    /// Papierformate in Millimetern (Breite, Höhe)
    static let formats: [(name: String, width: Double, height: Double)] = [("a4", 210, 297), ("letter", 215.9, 279.4)]
    /// übliche Auflösungen, wenn ein Gerät einen Bereich meldet
    static let resolutionSteps = [75, 100, 150, 200, 300, 600, 1200]
    static let resolutionRange = 50...1200
    static let maxEntries = 8
}

/// Optionen eines Geräts aus `scanimage --device-name=<d> --all-options`, abgebildet auf die Positivlisten des Hubs.
public struct DeviceOptions: Sendable, Equatable {
    /// Hub-Quelle -> Wert der SANE-Option `--source` (nil: Gerät ohne Quellenwahl)
    public var sourceValues: [String: String] = [:]
    /// Hub-Farbmodus -> Wert der SANE-Option `--mode`
    public var modeValues: [String: String] = [:]
    public var capabilities = Capabilities(sources: [], resolutions: [], colorModes: [], formats: [])
    public var maxWidth: Double?
    public var maxHeight: Double?

    public static func parse(_ text: String) -> DeviceOptions {
        var result = DeviceOptions()
        var sources: [String] = []
        var modes: [String] = []
        var resolutions: [Int] = []
        for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
            guard let (name, values) = optionLine(String(line)) else { continue }
            switch name {
            case "--source":
                for value in values.split(separator: "|").map(String.init) {
                    guard let kind = sourceKind(value), result.sourceValues[kind] == nil else { continue }
                    result.sourceValues[kind] = value
                    sources.append(kind)
                }
            case "--mode":
                for value in values.split(separator: "|").map(String.init) {
                    guard let kind = colorKind(value), result.modeValues[kind] == nil else { continue }
                    result.modeValues[kind] = value
                    modes.append(kind)
                }
            case "--resolution":
                resolutions = parseResolutions(values)
            case "-x":
                result.maxWidth = rangeMaxMillimetres(values)
            case "-y":
                result.maxHeight = rangeMaxMillimetres(values)
            default:
                continue
            }
        }
        if sources.isEmpty { sources = ["flatbed"] }   // Gerät ohne Quellenwahl: Flachbett, keine `--source`-Angabe
        if modes.isEmpty { modes = ["color"] }
        var formats: [String] = []
        if let w = result.maxWidth, let h = result.maxHeight {
            formats = Allowlist.formats.filter { w >= $0.width - 1 && h >= $0.height - 1 }.map(\.name)
        }
        if formats.isEmpty { formats = ["a4"] }         // kleinere Fläche oder ohne Geometrie: A4 wird auf die Fläche begrenzt
        result.capabilities = Capabilities(sources: Array(sources.prefix(Allowlist.maxEntries)),
                                           resolutions: Array(resolutions.prefix(Allowlist.maxEntries)),
                                           colorModes: Array(modes.prefix(Allowlist.maxEntries)), formats: formats)
        return result
    }

    /// `    --source Flatbed|ADF [Flatbed]` -> ("--source", "Flatbed|ADF"); inaktive Optionen fallen weg.
    static func optionLine(_ line: String) -> (String, String)? {
        let trimmed = line.drop { $0 == " " }
        guard trimmed.count < line.count, trimmed.hasPrefix("-"), line.hasSuffix("]"), let open = trimmed.range(of: " [", options: .backwards) else { return nil }
        let head = trimmed[..<open.lowerBound]
        let current = trimmed[open.upperBound...].dropLast()
        guard current != "inactive", let space = head.firstIndex(of: " ") else { return nil }
        return (String(head[..<space]), String(head[head.index(after: space)...]))
    }

    static func sourceKind(_ value: String) -> String? {
        let v = value.lowercased()
        if v.contains("duplex") { return "adf_duplex" }
        if v.contains("adf") || v.contains("feeder") { return "adf" }
        if v.contains("flatbed") || v.contains("platen") { return "flatbed" }
        return nil
    }

    static func colorKind(_ value: String) -> String? {
        let v = value.lowercased()
        if v.contains("color") || v.contains("colour") { return "color" }
        if v.contains("gray") || v.contains("grey") { return "gray" }
        if v.contains("lineart") || v.contains("binary") || v.contains("black") { return "bw" }
        return nil
    }

    /// `75|150|300dpi` oder `1..1200dpi (in steps of 1)`
    static func parseResolutions(_ values: String) -> [Int] {
        let text = values.components(separatedBy: " (").first ?? values
        guard text.hasSuffix("dpi") else { return [] }
        let body = String(text.dropLast(3))
        if let range = body.range(of: "..") {
            guard let low = Double(body[..<range.lowerBound]), let high = Double(body[range.upperBound...]) else { return [] }
            return Allowlist.resolutionSteps.filter { Double($0) >= low && Double($0) <= high }
        }
        var seen = Set<Int>()
        return body.split(separator: "|").compactMap { Double($0).map { Int($0) } }
            .filter { Allowlist.resolutionRange.contains($0) && seen.insert($0).inserted }
    }

    /// `0..215.9mm` -> 215.9 (nur Millimeter)
    static func rangeMaxMillimetres(_ values: String) -> Double? {
        let text = values.components(separatedBy: " (").first ?? values
        guard text.hasSuffix("mm"), let range = text.range(of: "..") else { return nil }
        return Double(text[range.upperBound...].dropLast(2))
    }
}

public struct ScannerDevice: Sendable, Equatable {
    /// SANE-Gerätename, bleibt in der Bridge
    public let name: String
    /// Anzeigename für den Hub (Hersteller und Modell)
    public let label: String
    public let options: DeviceOptions

    public init(name: String, label: String, options: DeviceOptions) {
        self.name = name
        self.label = label
        self.options = options
    }
}

/// Liste aus `scanimage --formatted-device-list=%d<TAB>%v %m%n`.
enum DeviceList {
    struct Entry: Equatable {
        let name: String
        let label: String
    }

    static let format = "%d\t%v %m%n"

    static func parse(_ text: String) -> [Entry] {
        text.split(separator: "\n").compactMap { line in
            let parts = line.split(separator: "\t", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2 else { return nil }
            let name = String(parts[0])
            guard !name.isEmpty, !name.hasPrefix("-"), name.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }) else { return nil }
            var label = cleanLabel(String(parts[1]))
            if label.isEmpty { label = "Scanner" }
            return Entry(name: name, label: label)
        }
    }

    /// Hub-Regel für Namen: Codepunkte, keine Steuer-, Format- oder Trennzeichen, höchstens 100.
    static func cleanLabel(_ text: String) -> String {
        var scalars = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            switch scalar.properties.generalCategory {
            case .control, .format, .lineSeparator, .paragraphSeparator, .surrogate, .privateUse, .unassigned: continue
            default: scalars.append(scalar)
            }
        }
        let cleaned = String(scalars).trimmingCharacters(in: .whitespaces)
        return String(String.UnicodeScalarView(cleaned.unicodeScalars.prefix(100))).trimmingCharacters(in: .whitespaces)
    }

    static func key(for deviceName: String) -> String { SHA256.hex(deviceName) }
}

/// Argumentliste für `scanimage`; jeder Wert stammt aus den gemeldeten Fähigkeiten des Geräts, nie aus dem Auftrag selbst.
enum ScanArguments {
    static func build(device: ScannerDevice, params: ScanParams, pattern: String, firstPage: Int) throws -> [String] {
        let caps = device.options.capabilities
        guard Allowlist.sources.contains(params.source), caps.sources.contains(params.source),
              Allowlist.colors.contains(params.color), caps.colorModes.contains(params.color),
              Allowlist.resolutionRange.contains(params.resolution), caps.resolutions.contains(params.resolution),
              let format = Allowlist.formats.first(where: { $0.name == params.format }), caps.formats.contains(params.format),
              !device.name.hasPrefix("-"), firstPage >= 1 else {
            throw ScanError("params_invalid")
        }
        var args = ["--device-name=\(device.name)", "--format=png"]
        if let source = device.options.sourceValues[params.source] { args.append("--source=\(source)") }
        if let mode = device.options.modeValues[params.color] { args.append("--mode=\(mode)") }
        args.append("--resolution=\(params.resolution)")
        if let maxW = device.options.maxWidth, let maxH = device.options.maxHeight {
            args += ["-x", millimetres(min(format.width, maxW)), "-y", millimetres(min(format.height, maxH))]
        }
        args += ["--batch=\(pattern)", "--batch-start=\(firstPage)"]
        if params.source == "flatbed" { args.append("--batch-count=1") }
        return args
    }

    static func millimetres(_ value: Double) -> String {
        value == value.rounded() ? String(Int(value)) : String(format: "%.1f", value)
    }
}
