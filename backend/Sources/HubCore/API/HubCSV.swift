import Foundation

package enum HubCSV {
    /// Neutralize spreadsheet formulas in text entered by users before CSV escaping.
    package static func text(_ cell: String?) -> String {
        guard let cell else { return "" }
        let unsafe = cell.first.map { "\t\r\n".contains($0) } == true
            || cell.drop(while: \.isWhitespace).first.map { "=+-@".contains($0) } == true
        return unsafe ? "'" + cell : cell
    }

    /// RFC 4180, UTF-8. Numeric cells supplied by the caller keep their minus sign.
    package static func data(_ rows: [[String]]) -> Data {
        let lines = rows.map { $0.map(quote).joined(separator: ",") }
        return Data((lines.joined(separator: "\r\n") + "\r\n").utf8)
    }

    private static func quote(_ cell: String) -> String {
        guard cell.unicodeScalars.contains(where: { ",\"\r\n".unicodeScalars.contains($0) }) else { return cell }
        return "\"" + cell.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }
}
