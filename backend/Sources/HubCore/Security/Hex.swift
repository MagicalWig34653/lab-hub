import Foundation
extension Sequence where Element == UInt8 {
    /// Lowercase hex, two characters per byte (digests, keys).
    package var hexString: String { map { String(format: "%02x", $0) }.joined() }
}
