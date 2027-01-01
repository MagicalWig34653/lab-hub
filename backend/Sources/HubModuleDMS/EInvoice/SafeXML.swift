import Foundation

// Card 72A50AE1: reader for XML from strangers (invoices of suppliers). It is deliberately not a general XML library: document type declarations and every
// entity beyond the five predefined ones are refused, so nothing in a file can make the hub open another file or address or expand text. Size, depth and
// counts are limited. Everything is decoded to UTF-8 before it is looked at, so no encoding can hide a declaration.

enum SafeXMLError: Error, Equatable {
    case malformed
    /// Document type declaration or an entity that only a declaration could define.
    case declaration
    /// Too deep, too many elements, attributes or namespaces.
    case limit
    case tooLarge
}

struct SafeXMLLimits: Sendable {
    /// Embedded attachments are part of the XML, hence the generous size.
    var bytes = 30 * 1024 * 1024
    var depth = 64
    /// Elements and attributes together: each costs far more memory than its bytes in the file.
    var nodes = 500_000
    var attributesPerElement = 64
    var namespaces = 1_000
    var nameLength = 256
}

/// One element. `name` is the local name, `namespace` the resolved URI (empty without one).
final class SafeXMLElement {
    let name: String
    let namespace: String
    let attributes: [String: String]
    fileprivate(set) var children: [SafeXMLElement] = []
    fileprivate(set) var text = ""

    fileprivate init(name: String, namespace: String, attributes: [String: String]) {
        self.name = name; self.namespace = namespace; self.attributes = attributes
    }

    func all(_ name: String) -> [SafeXMLElement] { children.filter { $0.name == name } }
    /// First element at the path of local names.
    func first(_ path: String...) -> SafeXMLElement? {
        var node = self
        for name in path {
            guard let next = node.children.first(where: { $0.name == name }) else { return nil }
            node = next
        }
        return node
    }
}

enum SafeXML {
    static func parse(_ data: Data, limits: SafeXMLLimits = SafeXMLLimits()) throws -> SafeXMLElement {
        guard data.count <= limits.bytes else { throw SafeXMLError.tooLarge }
        var parser = Parser(bytes: try utf8(data), limits: limits)
        return try parser.run()
    }

    // MARK: Encoding

    /// The document as valid UTF-8 without byte order mark. Unknown encodings are refused instead of guessed.
    private static func utf8(_ data: Data) throws -> [UInt8] {
        let head = [UInt8](data.prefix(200))
        let text: String?
        if head.starts(with: [0xFF, 0xFE]) || head.starts(with: [0xFE, 0xFF]) {
            text = String(data: data, encoding: .utf16)
        } else if head.starts(with: [0xEF, 0xBB, 0xBF]) {
            text = String(data: data.dropFirst(3), encoding: .utf8)
        } else {
            switch declaredEncoding(head) {
            case nil, "utf-8", "utf8", "us-ascii", "ascii": text = String(data: data, encoding: .utf8)
            case "iso-8859-1", "latin1": text = String(data: data, encoding: .isoLatin1)
            case "windows-1252", "cp1252": text = String(data: data, encoding: .windowsCP1252)
            // Differs from Latin-1 in eight characters, the euro sign is the one that matters here.
            case "iso-8859-15": text = String(data: data, encoding: .isoLatin1)?.replacingOccurrences(of: "\u{A4}", with: "€")
            default: text = nil
            }
        }
        guard let text else { throw SafeXMLError.malformed }
        return Array(text.utf8)
    }

    private static func declaredEncoding(_ head: [UInt8]) -> String? {
        let text = String(decoding: head, as: UTF8.self)
        guard text.hasPrefix("<?xml"), let end = text.range(of: "?>"),
              let match = text[..<end.lowerBound].range(of: "encoding\\s*=\\s*[\"'][A-Za-z0-9._-]+[\"']", options: .regularExpression) else { return nil }
        return text[match].split(whereSeparator: { $0 == "\"" || $0 == "'" }).last.map { $0.lowercased() }
    }

    // MARK: Parser

    private struct Parser {
        let b: [UInt8]
        let limits: SafeXMLLimits
        var i = 0
        var nodes = 0, namespaceCount = 0

        /// An open element: text is collected as bytes and turned into a string once.
        struct Open { let element: SafeXMLElement; let qualified: ArraySlice<UInt8>; let scope: [String: String]; var text: [UInt8] = [] }
        var stack: [Open] = []
        var root: SafeXMLElement?

        init(bytes: [UInt8], limits: SafeXMLLimits) { b = bytes; self.limits = limits }

        mutating func run() throws -> SafeXMLElement {
            while i < b.count {
                if b[i] == UInt8(ascii: "<") { try markup() } else { try characters() }
            }
            guard stack.isEmpty, let root else { throw SafeXMLError.malformed }
            return root
        }

        private func at(_ s: StaticString) -> Bool {
            let n = s.utf8CodeUnitCount
            guard i + n <= b.count else { return false }
            return s.withUTF8Buffer { p in (0..<n).allSatisfy { b[i + $0] == p[$0] } }
        }

        /// Index behind the next occurrence of `s`.
        private func end(of s: StaticString, from start: Int) throws -> Int {
            let n = s.utf8CodeUnitCount
            var j = start
            // `withUTF8Buffer` takes no throwing closure.
            let found: Int? = s.withUTF8Buffer { p in
                while j + n <= b.count {
                    if b[j] == p[0], (1..<n).allSatisfy({ b[j + $0] == p[$0] }) { return j + n }
                    j += 1
                }
                return nil
            }
            guard let found else { throw SafeXMLError.malformed }
            return found
        }

        private static func isSpace(_ c: UInt8) -> Bool { c == 0x20 || c == 0x0A || c == 0x0D || c == 0x09 }
        private static func isAllowed(_ c: UInt8) -> Bool { c >= 0x20 || isSpace(c) }
        private mutating func skipSpace() { while i < b.count, Self.isSpace(b[i]) { i += 1 } }

        private mutating func markup() throws {
            if at("<!--") { i = try end(of: "-->", from: i + 4); return }
            if at("<![CDATA[") {
                guard !stack.isEmpty else { throw SafeXMLError.malformed }
                let start = i + 9
                i = try end(of: "]]>", from: start)
                let content = b[start..<(i - 3)]
                guard content.allSatisfy(Self.isAllowed) else { throw SafeXMLError.malformed }
                stack[stack.count - 1].text.append(contentsOf: content)
                return
            }
            if at("<!") { throw SafeXMLError.declaration }
            if at("<?") { i = try end(of: "?>", from: i + 2); return }
            if at("</") { try close() } else { try open() }
        }

        private mutating func name() throws -> ArraySlice<UInt8> {
            let start = i
            while i < b.count {
                let c = b[i]
                let letter = (c | 0x20) >= 0x61 && (c | 0x20) <= 0x7A || c == UInt8(ascii: "_") || c >= 0x80
                let other = c >= 0x30 && c <= 0x39 || c == UInt8(ascii: "-") || c == UInt8(ascii: ".") || c == UInt8(ascii: ":")
                guard letter || (other && i > start) else { break }
                i += 1
            }
            guard i > start, i - start <= limits.nameLength else { throw SafeXMLError.malformed }
            return b[start..<i]
        }

        private static func split(_ name: ArraySlice<UInt8>) throws -> (prefix: String, local: String) {
            let parts = name.split(separator: UInt8(ascii: ":"), omittingEmptySubsequences: false)
            guard parts.count <= 2, parts.allSatisfy({ !$0.isEmpty }) else { throw SafeXMLError.malformed }
            return (parts.count == 2 ? String(decoding: parts[0], as: UTF8.self) : "", String(decoding: parts[parts.count - 1], as: UTF8.self))
        }

        private mutating func open() throws {
            guard root == nil || !stack.isEmpty else { throw SafeXMLError.malformed }   // one root only
            nodes += 1
            guard nodes <= limits.nodes, stack.count < limits.depth else { throw SafeXMLError.limit }
            i += 1
            let qualified = try name()
            var scope = stack.last?.scope ?? [:]
            var attributes: [String: String] = [:], seen = Set<String>()
            var selfClosing = false
            while true {
                let before = i
                skipSpace()
                guard i < b.count else { throw SafeXMLError.malformed }
                if b[i] == UInt8(ascii: ">") { i += 1; break }
                if at("/>") { i += 2; selfClosing = true; break }
                guard i > before else { throw SafeXMLError.malformed }   // attributes are separated by white space
                let raw = try name()
                skipSpace()
                guard i < b.count, b[i] == UInt8(ascii: "=") else { throw SafeXMLError.malformed }
                i += 1
                skipSpace()
                guard i < b.count, b[i] == UInt8(ascii: "\"") || b[i] == UInt8(ascii: "'") else { throw SafeXMLError.malformed }
                let quote = b[i]
                i += 1
                var value: [UInt8] = []
                while i < b.count, b[i] != quote {
                    if b[i] == UInt8(ascii: "<") || !Self.isAllowed(b[i]) { throw SafeXMLError.malformed }
                    if b[i] == UInt8(ascii: "&") { try reference(into: &value) } else { value.append(b[i]); i += 1 }
                }
                guard i < b.count else { throw SafeXMLError.malformed }
                i += 1
                guard seen.insert(String(decoding: raw, as: UTF8.self)).inserted else { throw SafeXMLError.malformed }
                nodes += 1
                guard seen.count <= limits.attributesPerElement, nodes <= limits.nodes else { throw SafeXMLError.limit }
                let (prefix, local) = try Self.split(raw), text = String(decoding: value, as: UTF8.self)
                if prefix == "xmlns" || (prefix.isEmpty && local == "xmlns") {
                    namespaceCount += 1
                    guard namespaceCount <= limits.namespaces else { throw SafeXMLError.limit }
                    scope[prefix.isEmpty ? "" : local] = text
                } else if prefix.isEmpty { attributes[local] = text }   // business data never sits in prefixed attributes (xsi:…, xml:…)
            }
            let (prefix, local) = try Self.split(qualified)
            guard let namespace = scope[prefix] ?? (prefix.isEmpty ? "" : nil) else { throw SafeXMLError.malformed }
            let element = SafeXMLElement(name: local, namespace: namespace, attributes: attributes)
            if let parent = stack.last { parent.element.children.append(element) } else { root = element }
            if !selfClosing { stack.append(Open(element: element, qualified: qualified, scope: scope)) }
        }

        private mutating func close() throws {
            i += 2
            let qualified = try name()
            skipSpace()
            guard i < b.count, b[i] == UInt8(ascii: ">"), let open = stack.popLast(), open.qualified == qualified else { throw SafeXMLError.malformed }
            i += 1
            open.element.text = String(decoding: open.text, as: UTF8.self)
        }

        private mutating func characters() throws {
            guard !stack.isEmpty else {
                guard Self.isSpace(b[i]) else { throw SafeXMLError.malformed }
                i += 1
                return
            }
            // Taken out for the time of the loop: `reference` changes `self` as well.
            var text: [UInt8] = []
            swap(&text, &stack[stack.count - 1].text)
            defer { swap(&text, &stack[stack.count - 1].text) }
            while i < b.count, b[i] != UInt8(ascii: "<") {
                if b[i] == UInt8(ascii: "&") { try reference(into: &text); continue }
                if b[i] == 0x0D { i += 1; continue }
                let start = i   // whole runs at once: an embedded attachment is one text of many megabytes
                while i < b.count, b[i] != UInt8(ascii: "<"), b[i] != UInt8(ascii: "&"), b[i] != 0x0D {
                    guard Self.isAllowed(b[i]) else { throw SafeXMLError.malformed }
                    i += 1
                }
                text.append(contentsOf: b[start..<i])
            }
        }

        private mutating func reference(into out: inout [UInt8]) throws {
            let start = i + 1
            var j = start
            while j < b.count, j - start <= 12, b[j] != UInt8(ascii: ";") { j += 1 }
            guard j < b.count, b[j] == UInt8(ascii: ";"), j > start else { throw SafeXMLError.malformed }
            let entity = String(decoding: b[start..<j], as: UTF8.self)
            i = j + 1
            switch entity {
            case "amp": out.append(UInt8(ascii: "&"))
            case "lt": out.append(UInt8(ascii: "<"))
            case "gt": out.append(UInt8(ascii: ">"))
            case "quot": out.append(UInt8(ascii: "\""))
            case "apos": out.append(UInt8(ascii: "'"))
            default:
                guard entity.hasPrefix("#") else { throw SafeXMLError.declaration }
                let digits = entity.dropFirst(), hex = digits.first == "x"
                guard let code = UInt32(hex ? digits.dropFirst() : digits, radix: hex ? 16 : 10), let scalar = Unicode.Scalar(code),
                      code >= 0x20 || code == 0x0A || code == 0x0D || code == 0x09 else { throw SafeXMLError.malformed }
                out.append(contentsOf: Array(String(scalar).utf8))
            }
        }
    }
}
