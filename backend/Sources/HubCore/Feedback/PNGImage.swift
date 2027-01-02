import Foundation

/// The picture of a feedback message, checked and reduced to what draws it: everything else a file can carry (text, camera data, colour profiles,
/// anything after the end) is left out before it goes on.
enum PNGImage {
    static let maxBytes = 5 * 1024 * 1024
    private static let signature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
    private static let kept: Set<String> = ["IHDR", "PLTE", "tRNS", "sRGB", "gAMA", "IDAT", "IEND"]

    /// `nil` when it is no complete PNG.
    static func cleaned(_ file: Data) -> Data? {
        let bytes = [UInt8](file)
        guard bytes.count <= maxBytes, bytes.starts(with: signature) else { return nil }
        func number(_ at: Int) -> Int { bytes[at..<at + 4].reduce(0) { $0 << 8 | Int($1) } }
        var out = signature, at = signature.count, seen: [String] = []
        while at + 12 <= bytes.count {
            let length = number(at), end = at + 12 + length
            guard end <= bytes.count else { return nil }
            let kind = String(decoding: bytes[at + 4..<at + 8], as: UTF8.self)
            if seen.isEmpty {
                guard kind == "IHDR", length == 13, (1...10_000).contains(number(at + 8)), (1...10_000).contains(number(at + 12)) else { return nil }
            }
            seen.append(kind)
            if kept.contains(kind) { out += bytes[at..<end] }
            if kind == "IEND" { return seen.contains("IDAT") ? Data(out) : nil }
            at = end
        }
        return nil
    }
}
