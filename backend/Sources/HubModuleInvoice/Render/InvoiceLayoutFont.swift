import Foundation
import HubCore

// Fonts for positional layouts. The hub ships free substitutes; a company with a licence uploads its own file. That file belongs to the tenant:
// it stays in the object store, never in the repository or an image, and is only embedded if the font itself allows it (OS/2 `fsType`).

/// Font a layout asks for when the tenant has not uploaded one, and the line metrics the layout was designed with.
struct InvoiceFontSubstitute: Equatable, Sendable {
    let family: String
    let weight: Int

    /// Files in the worker image besides Inter (`Dockerfile.worker`).
    static let files = ["NunitoSans-ExtraLight.ttf", "NunitoSans-Light.ttf", "NunitoSans-Regular.ttf", "NunitoSans-Medium.ttf", "NunitoSans-Bold.ttf", "Roboto-Thin.ttf", "Roboto-Light.ttf", "Roboto-Regular.ttf", "Roboto-Medium.ttf", "Roboto-Bold.ttf", "LiberationSans-Regular.ttf", "LiberationSans-Bold.ttf"]

    /// Closest free font by width: Roboto for the light weights of Helvetica Neue, Liberation Sans (metrics of Helvetica) for bold and plain Helvetica.
    /// In the letterhead Helvetica Neue stands in for the company's own typeface; Nunito Sans was chosen for it from three free ones.
    init(for fontName: String, area: InvoicePositionalLayout.FontArea = .document) {
        let n = fontName.lowercased()
        weight = n.contains("thin") || n.contains("ultralight") ? 100 : n.contains("light") ? 300 : n.contains("medium") || n.contains("semibold") ? 500
            : n.contains("bold") || n.contains("black") || n.contains("heavy") ? 700 : 400
        let plainHelvetica = n == "helvetica" || n.hasPrefix("helvetica-") || n.hasPrefix("arial")
        family = area == .letterhead && !plainHelvetica ? "Nunito Sans" : weight == 700 || (plainHelvetica && weight == 400) ? "Liberation Sans" : "Roboto"
    }

    /// Letter spacing in points where the substitute needs one of its own: the thin cuts of Nunito Sans run one percent narrower than the reference letterhead.
    func kern(size: Double) -> Double? { family == "Nunito Sans" ? (weight < 500 ? 0.006 * size : 0) : nil }

    /// Distance from the top of the frame to the first baseline, and between baselines, in points. The app sets text with CoreText, which rounds to whole points.
    static func lines(_ fontName: String, size: Double, lineHeight: Double?) -> (ascent: Double, pitch: Double) {
        let n = fontName.lowercased()
        let bold = n.contains("medium") || n.contains("bold")
        let (up, down, gap): (Double, Double, Double) = n == "helvetica" || n.hasPrefix("helvetica-")
            ? ((0.77 * size).rounded() + (0.2 * size).rounded(), (0.23 * size).rounded(), 0)
            : (((bold ? 0.975 : 0.967) * size).rounded(), ((bold ? 0.217 : 0.213) * size).rounded(), (0.029 * size).rounded())
        guard let lineHeight else { return (up, up + down + gap) }
        return (up + max(0, ((lineHeight - up - down) / 2 - 0.5).rounded(.up)), lineHeight)
    }
}

/// Checks an uploaded font and prepares it for one render.
struct InvoiceLayoutFont {
    static let maxBytes = 5 * 1024 * 1024
    static let maxPerTenant = 50

    /// Name a person knows the font by, e.g. „Muster Sans 500“.
    let label: String
    let contentType: String

    private struct Table { let tag: String; let offset: Int; let length: Int }

    private static func u16(_ d: [UInt8], _ i: Int) -> Int { Int(d[i]) << 8 | Int(d[i + 1]) }
    private static func u32(_ d: [UInt8], _ i: Int) -> Int { u16(d, i) << 16 | u16(d, i + 2) }
    private static func be16(_ v: Int) -> [UInt8] { [UInt8(v >> 8 & 0xFF), UInt8(v & 0xFF)] }
    private static func be32(_ v: Int) -> [UInt8] { be16(v >> 16) + be16(v) }

    private static func tables(_ d: [UInt8]) -> [Table]? {
        guard d.count >= 12, [0x00010000, 0x4F54544F, 0x74727565].contains(u32(d, 0)) else { return nil }
        let count = u16(d, 4)
        guard (1...64).contains(count), d.count >= 12 + 16 * count else { return nil }
        var out: [Table] = []
        for i in 0..<count {
            let at = 12 + 16 * i, offset = u32(d, at + 8), length = u32(d, at + 12)
            guard offset <= d.count, length <= d.count - offset else { return nil }
            out.append(Table(tag: String(decoding: d[at..<(at + 4)], as: UTF8.self), offset: offset, length: length))
        }
        return Set(out.map(\.tag)).count == out.count ? out : nil
    }

    /// Errors for the field `font`: `invalid`, `web_font`, `font_collection`, `embedding_forbidden`.
    init(checking data: Data) throws {
        let d = [UInt8](data)
        let head = String(decoding: d.prefix(4), as: UTF8.self)
        if head == "wOFF" || head == "wOF2" { throw InvoiceError.invalid("font", "web_font") }
        if head == "ttcf" { throw InvoiceError.invalid("font", "font_collection") }
        guard let tables = Self.tables(d) else { throw InvoiceError.invalid("font", "invalid") }
        let byTag = Dictionary(uniqueKeysWithValues: tables.map { ($0.tag, $0) })
        guard ["cmap", "head", "hhea", "hmtx", "maxp", "name", "OS/2"].allSatisfy({ byTag[$0] != nil }), byTag["glyf"] != nil || byTag["CFF "] != nil,
              let os2 = byTag["OS/2"], os2.length >= 10, let names = byTag["name"] else { throw InvoiceError.invalid("font", "invalid") }
        // fsType: 2 = restricted licence, 0x0100 = no subsetting, 0x0200 = bitmaps only. A PDF embeds the used glyphs of the outline font.
        let rights = Self.u16(d, os2.offset + 8)
        guard rights & 0x000F != 2, rights & 0x0300 == 0 else { throw InvoiceError.invalid("font", "embedding_forbidden") }
        let found = Self.names(d, names)
        let family = found[16] ?? found[1] ?? "", style = found[17] ?? found[2] ?? ""
        let full = found[4] ?? [family, style].filter { !$0.isEmpty }.joined(separator: " ")
        let clean = String(String.UnicodeScalarView(full.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) })).trimmingCharacters(in: .whitespaces)
        label = clean.isEmpty ? "Eigene Schrift" : String(clean.prefix(100))
        contentType = byTag["CFF "] != nil ? "font/otf" : "font/ttf"
    }

    private static func names(_ d: [UInt8], _ table: Table) -> [Int: String] {
        guard table.length >= 6 else { return [:] }
        let end = table.offset + table.length, count = u16(d, table.offset + 2), strings = table.offset + u16(d, table.offset + 4)
        var out: [Int: String] = [:]
        for i in 0..<count {
            let at = table.offset + 6 + 12 * i
            guard at + 12 <= end else { break }
            let platform = u16(d, at), id = u16(d, at + 6), length = u16(d, at + 8), from = strings + u16(d, at + 10)
            guard [1, 2, 4, 6, 16, 17].contains(id), from + length <= end else { continue }
            let bytes = d[from..<(from + length)]
            let text = platform == 1 ? String(bytes: bytes, encoding: .macOSRoman) : String(bytes: bytes, encoding: .utf16BigEndian)
            if let text, !text.isEmpty, platform != 1 || out[id] == nil { out[id] = text }
        }
        return out
    }

    /// Family name the template uses for this file; two uploads with the same family never get mixed up.
    static func family(_ sha256: String) -> String { "LH " + sha256.prefix(16) }

    /// The font with the family name replaced (PostScript name kept), otherwise unchanged. Nil for a file `init(checking:)` would reject.
    static func renamed(_ data: Data, family: String) -> Data? {
        let d = [UInt8](data)
        guard let all = tables(d), let nameTable = all.first(where: { $0.tag == "name" }) else { return nil }
        let postScript = names(d, nameTable)[6] ?? family.replacingOccurrences(of: " ", with: "")
        let entries = [(1, family), (2, "Regular"), (4, family), (6, postScript)].map { ($0.0, Array($0.1.utf16).flatMap { be16(Int($0)) }) }
        var records: [UInt8] = [], strings: [UInt8] = []
        for (id, bytes) in entries {
            records += [3, 1, 0x409, id, bytes.count, strings.count].flatMap(be16)
            strings += bytes
        }
        let newName = be16(0) + be16(entries.count) + be16(6 + 12 * entries.count) + records + strings

        // Order by tag as the format demands; every table on a multiple of four
        let sorted = all.sorted { $0.tag < $1.tag }
        var directory = Array(d[0..<4]) + be16(sorted.count)
        let power = Int(log2(Double(sorted.count)))
        directory += be16(16 << power) + be16(power) + be16(16 * sorted.count - (16 << power))
        var body: [UInt8] = [], start = 12 + 16 * sorted.count
        for table in sorted {
            let bytes = table.tag == "name" ? newName : Array(d[table.offset..<(table.offset + table.length)])
            let padded = bytes + [UInt8](repeating: 0, count: (4 - bytes.count % 4) % 4)
            var sum: UInt32 = 0
            for i in stride(from: 0, to: padded.count, by: 4) { sum = sum &+ UInt32(truncatingIfNeeded: u32(padded, i)) }
            directory += Array(table.tag.utf8) + be32(Int(sum)) + be32(start) + be32(bytes.count)
            body += padded
            start += padded.count
        }
        return Data(directory + body)
    }
}
