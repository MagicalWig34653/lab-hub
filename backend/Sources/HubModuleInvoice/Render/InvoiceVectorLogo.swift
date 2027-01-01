import Foundation
import HubCore

// Card E17CDF68: SVG logos. The file comes from outside, so it is never handed on as it is: it is read by a small strict reader, checked against a list of
// what may be drawn, and written anew. Only that new text is printed and shown. Style sheets are resolved into attributes, so none is left in it.
// Whatever would print as pixels, needs a font, or points outside the file is refused by name; nothing visible is dropped silently.

enum InvoiceVectorLogo {
    static let maxBytes = 2 * 1024 * 1024
    static let maxDepth = 64, maxElements = 10_000
    /// Elements after following `use`, masks, clip paths and patterns: a small file must not unfold into a huge one.
    static let maxExpanded = 50_000
    /// Longest side compared to the shortest.
    static let maxRatio = 50.0

    struct Checked: Equatable, Sendable { let svg: String; let width: Double; let height: Double }

    /// Codes: `script`, `external`, `entities`, `text`, `picture`, `effects`, `unsupported`, `too_complex`, `size`, `invalid`.
    static func refused(_ code: String) -> HubError { InvoiceError.invalid("logo", code) }

    static func check(_ data: Data) throws -> Checked {
        guard data.count <= maxBytes else { throw refused("too_complex") }
        var reader = Reader(data)
        let root = try reader.read()
        try StyleSheet.resolve(root)
        useAlphaMasks(root)
        var ids = Set<String>()
        try clean(root, ids: &ids, isRoot: true)
        guard hasShape(root) else { throw refused("invalid") }
        try limitExpansion(root)

        let (box, width, height) = try size(root)
        root.attributes["viewBox"] = box; root.attributes["width"] = number(width); root.attributes["height"] = number(height)
        for name in ["x", "y", "preserveAspectRatio"] { root.attributes[name] = nil }
        var out = ""
        write(root, isRoot: true, into: &out)
        return Checked(svg: out, width: width, height: height)
    }

    // MARK: Reading

    final class Node {
        let name: String
        var attributes: [String: String] = [:]
        var children: [Node] = []
        var text = ""
        init(_ name: String) { self.name = name }
    }

    private static let svgSpace = "http://www.w3.org/2000/svg", linkSpace = "http://www.w3.org/1999/xlink"
    private static let scripts: Set<String> = ["script", "foreignobject", "handler", "listener", "iframe", "embed", "object", "audio", "video", "canvas", "animate", "animatetransform", "animatemotion", "animatecolor", "set", "discard", "mpath"]

    /// XML without document type contents, entities of its own and processing instructions.
    struct Reader {
        private let d: [UInt8]
        private var i = 0, count = 0
        private let valid: Bool

        init(_ data: Data) {
            valid = String(data: data, encoding: .utf8) != nil
            d = [UInt8](data)
            if d.starts(with: [0xEF, 0xBB, 0xBF]) { i = 3 }
        }

        private func at(_ text: StaticString) -> Bool {
            guard i + text.utf8CodeUnitCount <= d.count else { return false }
            return text.withUTF8Buffer { b in b.indices.allSatisfy { d[i + $0] == b[$0] } }
        }

        private mutating func skip(past end: StaticString) throws -> Range<Int> {
            let start = i
            while i < d.count { if at(end) { let r = start..<i; i += end.utf8CodeUnitCount; return r }; i += 1 }
            throw refused("invalid")
        }

        private static func isSpace(_ c: UInt8) -> Bool { c == 0x20 || c == 0x09 || c == 0x0A || c == 0x0D }
        private mutating func skipSpace() { while i < d.count, Self.isSpace(d[i]) { i += 1 } }

        private mutating func name() throws -> String {
            let start = i
            while i < d.count, !Self.isSpace(d[i]), ![0x2F, 0x3E, 0x3D, 0x3C, 0x22, 0x27, 0x26].contains(d[i]) { i += 1 }
            guard i > start else { throw refused("invalid") }
            return String(decoding: d[start..<i], as: UTF8.self)
        }

        private func decoded(_ range: Range<Int>) throws -> String {
            let raw = String(decoding: d[range], as: UTF8.self)
            guard raw.utf8.contains(0x26) else { return try printable(raw) }
            var out = "", rest = raw[...]
            while let amp = rest.firstIndex(of: "&") {
                out += rest[..<amp]
                guard let end = rest[amp...].firstIndex(of: ";") else { throw refused("invalid") }
                let entity = rest[rest.index(after: amp)..<end]
                if let known = ["lt": "<", "gt": ">", "amp": "&", "quot": "\"", "apos": "'"][String(entity)] { out += known }
                else if entity.hasPrefix("#") {
                    let digits = entity.dropFirst(), hex = digits.hasPrefix("x")
                    guard let value = UInt32(hex ? digits.dropFirst() : digits, radix: hex ? 16 : 10), let scalar = Unicode.Scalar(value) else { throw refused("invalid") }
                    out.unicodeScalars.append(scalar)
                } else { throw refused("entities") }
                rest = rest[rest.index(after: end)...]
            }
            return try printable(out + rest)
        }

        private func printable(_ s: String) throws -> String {
            guard s.utf8.allSatisfy({ $0 >= 0x20 || Self.isSpace($0) }) else { throw refused("invalid") }
            return s
        }

        mutating func read() throws -> Node {
            guard valid else { throw refused("invalid") }
            var root: Node?
            // nil: an element of another vocabulary (notes of the drawing program) and everything in it is left out
            var open: [(tag: String, node: Node?, spaces: [String: String])] = []
            while i < d.count {
                guard d[i] == 0x3C else {
                    let start = i
                    while i < d.count, d[i] != 0x3C { i += 1 }
                    let text = try decoded(start..<i)
                    if let last = open.last { last.node?.text += text }
                    else if !text.allSatisfy(\.isWhitespace) { throw refused("invalid") }
                    continue
                }
                if at("<!--") { i += 4; _ = try skip(past: "-->"); continue }
                if at("<![CDATA[") {
                    i += 9
                    let r = try skip(past: "]]>")
                    guard let last = open.last else { throw refused("invalid") }
                    last.node?.text += try printable(String(decoding: d[r], as: UTF8.self))
                    continue
                }
                if at("<!") {
                    let r = try skip(past: ">")
                    guard root == nil, open.isEmpty, String(decoding: d[r].prefix(9), as: UTF8.self) == "<!DOCTYPE" else { throw refused("invalid") }
                    guard !d[r].contains(0x5B) else { throw refused("entities") }
                    continue
                }
                if at("<?") {
                    i += 2
                    let text = String(decoding: d[try skip(past: "?>")], as: UTF8.self).lowercased()
                    if text.hasPrefix("xml-stylesheet") { throw refused("external") }
                    continue
                }
                if at("</") {
                    i += 2
                    let tag = try name()
                    skipSpace()
                    guard i < d.count, d[i] == 0x3E, open.last?.tag == tag else { throw refused("invalid") }
                    i += 1
                    open.removeLast()
                    continue
                }
                // Start tag
                i += 1
                let tag = try name()
                var raw: [(String, String)] = [], spaces = open.last?.spaces ?? [:], closed = false
                while true {
                    skipSpace()
                    guard i < d.count else { throw refused("invalid") }
                    if d[i] == 0x3E { i += 1; break }
                    if at("/>") { i += 2; closed = true; break }
                    let key = try name()
                    skipSpace()
                    guard i < d.count, d[i] == 0x3D else { throw refused("invalid") }
                    i += 1; skipSpace()
                    guard i < d.count, d[i] == 0x22 || d[i] == 0x27 else { throw refused("invalid") }
                    let quote = d[i], start = i + 1
                    i = start
                    while i < d.count, d[i] != quote { if d[i] == 0x3C { throw refused("invalid") }; i += 1 }
                    guard i < d.count, raw.count < 200, !raw.contains(where: { $0.0 == key }) else { throw refused("invalid") }
                    let value = try decoded(start..<i)
                    i += 1
                    raw.append((key, value))
                    if key == "xmlns" { spaces[""] = value } else if key.hasPrefix("xmlns:") { spaces[String(key.dropFirst(6))] = value }
                }
                count += 1
                guard count <= maxElements, open.count < maxDepth else { throw refused("too_complex") }

                let (prefix, local) = Self.split(tag)
                if scripts.contains(local.lowercased()) { throw refused("script") }
                var node: Node?
                if spaces[prefix] == svgSpace, open.isEmpty || open.last?.node != nil {
                    let n = Node(local)
                    for (key, value) in raw {
                        let (p, name) = Self.split(key)
                        if name.lowercased().hasPrefix("on") { throw refused("script") }
                        if p.isEmpty { n.attributes[name] = value }
                        else if name == "href", spaces[p] == linkSpace, n.attributes["href"] == nil { n.attributes["href"] = value }
                    }
                    node = n
                }
                if open.isEmpty {
                    guard root == nil, let node, node.name == "svg" else { throw refused("invalid") }
                    root = node
                } else if let node { open.last?.node?.children.append(node) }
                if !closed { open.append((tag, node, spaces)) }
            }
            guard open.isEmpty, let root else { throw refused("invalid") }
            return root
        }

        private static func split(_ name: String) -> (String, String) {
            guard let colon = name.firstIndex(of: ":") else { return ("", name) }
            return (String(name[..<colon]), String(name[name.index(after: colon)...]))
        }
    }

    // MARK: Checking

    private static let shapes: Set<String> = ["path", "rect", "circle", "ellipse", "line", "polyline", "polygon"]
    private static let containers: Set<String> = ["svg", "g", "defs", "symbol", "use", "linearGradient", "radialGradient", "stop", "clipPath", "mask", "pattern", "marker"]
    /// Never visible: notes, and filters nobody uses (a used one is refused where it is used).
    private static let notes: Set<String> = ["title", "desc", "metadata", "style", "filter", "view", "cursor"]
    private static let texts: Set<String> = ["text", "tspan", "textPath", "tref", "altGlyph", "font", "font-face", "glyph"]

    private static let geometry: Set<String> = ["id", "d", "points", "x", "y", "width", "height", "cx", "cy", "r", "rx", "ry", "fx", "fy", "fr", "x1", "y1", "x2", "y2", "transform", "gradientTransform", "patternTransform",
        "gradientUnits", "patternUnits", "patternContentUnits", "clipPathUnits", "maskUnits", "maskContentUnits", "spreadMethod", "offset", "viewBox", "preserveAspectRatio", "refX", "refY", "markerWidth", "markerHeight",
        "markerUnits", "orient", "href"]
    static let painting: Set<String> = ["fill", "fill-opacity", "fill-rule", "stroke", "stroke-width", "stroke-opacity", "stroke-linecap", "stroke-linejoin", "stroke-miterlimit", "stroke-dasharray", "stroke-dashoffset",
        "opacity", "clip-path", "clip-rule", "mask", "mask-type", "color", "display", "visibility", "overflow", "stop-color", "stop-opacity", "marker-start", "marker-mid", "marker-end", "paint-order"]
    /// Only valid inside `style`.
    private static let blending: Set<String> = ["mix-blend-mode", "isolation"]
    private static let functions: Set<String> = ["url", "rgb", "rgba", "hsl", "hsla", "matrix", "translate", "scale", "rotate", "skewX", "skewY"]

    private static func clean(_ node: Node, ids: inout Set<String>, isRoot: Bool = false) throws {
        for (key, value) in node.attributes {
            switch key {
            case "filter": guard value.trimmed == "none" else { throw refused("effects") }; node.attributes[key] = nil
            case "marker":
                for part in ["marker-start", "marker-mid", "marker-end"] where node.attributes[part] == nil { node.attributes[part] = try checked(value) }
                node.attributes[key] = nil
            case "vector-effect", "transform-origin", "transform-box":
                guard ["none", "0", "0 0", "0px 0px", "view-box"].contains(value.trimmed) else { throw refused("unsupported") }
                node.attributes[key] = nil
            case "href":
                guard value.trimmed.hasPrefix("#") else { throw refused("external") }
                node.attributes[key] = value.trimmed
            case "id": if !ids.insert(value).inserted { node.attributes[key] = nil }
            case _ where blending.contains(key):
                guard value.trimmed.allSatisfy({ $0.isLetter || $0 == "-" }) else { throw refused("unsupported") }
                node.attributes[key] = value.trimmed
            case _ where geometry.contains(key) || painting.contains(key): node.attributes[key] = try checked(value)
            default: node.attributes[key] = nil
            }
        }
        var kept: [Node] = []
        for child in node.children {
            if texts.contains(child.name) {
                // An empty text box is a leftover of the drawing program
                if child.name.hasPrefix("font") || hasText(child) { throw refused("text") }
                continue
            }
            if notes.contains(child.name) { continue }
            if child.name == "image" || child.name == "feImage" { throw refused("picture") }
            if child.name == "a" { throw refused("external") }
            guard shapes.contains(child.name) || containers.contains(child.name) else { throw refused("unsupported") }
            try clean(child, ids: &ids)
            kept.append(child)
        }
        node.children = kept
    }

    private static func hasText(_ node: Node) -> Bool { !node.text.allSatisfy(\.isWhitespace) || node.attributes["href"] != nil || node.children.contains(where: hasText) }
    private static func hasShape(_ node: Node) -> Bool { shapes.contains(node.name) || node.children.contains(where: hasShape) }

    /// Only known functions, and `url()` only within the file. A backslash could hide either.
    static func checked(_ value: String) throws -> String {
        guard value.utf8.contains(0x28) || value.utf8.contains(0x5C) else { return value }
        guard !value.contains("\\") else { throw refused("unsupported") }
        var rest = value[...]
        while let open = rest.firstIndex(of: "(") {
            let name = rest[..<open].reversed().prefix { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }.reversed()
            let after = rest[rest.index(after: open)...]
            guard let close = after.firstIndex(of: ")") else { throw refused("invalid") }
            if String(name).lowercased() == "url" {
                let target = after[..<close].trimmingCharacters(in: CharacterSet(charactersIn: " \t\r\n\"'"))
                guard target.hasPrefix("#") else { throw refused("external") }
            } else if !functions.contains(String(name)) { throw refused("unsupported") }
            rest = after[after.index(after: close)...]
        }
        return value
    }

    /// Ids a node points to.
    private static func targets(_ node: Node) -> [String] {
        var out: [String] = []
        if let href = node.attributes["href"] { out.append(String(href.dropFirst())) }
        for key in ["fill", "stroke", "clip-path", "mask", "marker-start", "marker-mid", "marker-end"] {
            guard let value = node.attributes[key], let hash = value.firstIndex(of: "#"), value.lowercased().contains("url("), let end = value[hash...].firstIndex(of: ")") else { continue }
            out.append(value[value.index(after: hash)..<end].trimmingCharacters(in: CharacterSet(charactersIn: " \t\r\n\"'")))
        }
        return out
    }

    private static func limitExpansion(_ root: Node) throws {
        var byID: [String: Node] = [:], cost: [ObjectIdentifier: Int] = [:], active = Set<ObjectIdentifier>()
        func collect(_ n: Node) { if let id = n.attributes["id"] { byID[id] = n }; n.children.forEach(collect) }
        collect(root)
        func measure(_ n: Node, _ depth: Int) throws -> Int {
            let key = ObjectIdentifier(n)
            if let known = cost[key] { return known }
            guard active.insert(key).inserted else { throw refused("invalid") }   // it contains itself
            guard depth < 4 * maxDepth else { throw refused("too_complex") }
            var sum = 1
            for next in n.children + targets(n).compactMap({ byID[$0] }) {
                sum += try measure(next, depth + 1)
                guard sum <= maxExpanded else { throw refused("too_complex") }
            }
            active.remove(key)
            cost[key] = sum
            return sum
        }
        _ = try measure(root, 0)
    }

    /// Poppler writes a mask by transparency as a mask with a filter that turns everything white. SVG has a word for it that prints without pixels.
    private static func useAlphaMasks(_ root: Node) {
        let white = ["0", "0", "0", "0", "1", "0", "0", "0", "0", "1", "0", "0", "0", "0", "1", "0", "0", "0", "1", "0"]
        var found = Set<String>()
        func search(_ n: Node) {
            if n.name == "filter", let id = n.attributes["id"], n.children.count == 1, n.children[0].name == "feColorMatrix",
               (n.children[0].attributes["values"] ?? "").split(whereSeparator: { $0.isWhitespace || $0 == "," }).map(String.init) == white { found.insert("url(#\(id))") }
            n.children.forEach(search)
        }
        func change(_ n: Node) {
            if n.name == "mask", n.attributes["mask-type"] == nil, n.children.count == 1, let filter = n.children[0].attributes["filter"], found.contains(filter) {
                n.children[0].attributes["filter"] = nil
                n.attributes["mask-type"] = "alpha"
            }
            n.children.forEach(change)
        }
        search(root)
        if !found.isEmpty { change(root) }
    }

    // MARK: Size

    /// The shape comes from `viewBox`; only a file without one is measured by width and height.
    private static func size(_ root: Node) throws -> (String, Double, Double) {
        var box: [Double]
        if let raw = root.attributes["viewBox"] { box = raw.split(whereSeparator: { $0.isWhitespace || $0 == "," }).compactMap { Double($0) } }
        else if let w = length(root.attributes["width"]), let h = length(root.attributes["height"]) { box = [0, 0, w, h] }
        else { throw refused("size") }
        guard box.count == 4, box.allSatisfy({ $0.isFinite && abs($0) <= 1_000_000 }), box[2] >= 0.01, box[3] >= 0.01, max(box[2], box[3]) / min(box[2], box[3]) <= maxRatio else { throw refused("size") }
        return (box.map(number).joined(separator: " "), box[2], box[3])
    }

    private static func length(_ raw: String?) -> Double? {
        guard let text = raw?.trimmed else { return nil }
        for (unit, factor) in [("px", 1.0), ("pt", 96 / 72), ("pc", 16), ("mm", 96 / 25.4), ("cm", 96 / 2.54), ("in", 96), ("", 1)] where text.hasSuffix(unit) {
            return Double(text.dropLast(unit.count).trimmingCharacters(in: .whitespaces)).map { $0 * factor }
        }
        return nil
    }

    private static func number(_ v: Double) -> String { v == v.rounded() ? String(Int(v)) : String(v) }

    // MARK: Writing

    private static func write(_ node: Node, isRoot: Bool = false, into out: inout String) {
        out += "<" + node.name
        if isRoot { out += " xmlns=\"\(svgSpace)\"" }
        for (key, value) in node.attributes.sorted(by: { $0.key < $1.key }) where !blending.contains(key) { out += " \(key)=\"\(escaped(value))\"" }
        let style = blending.sorted().compactMap { key in node.attributes[key].map { "\(key):\($0)" } }
        if !style.isEmpty { out += " style=\"\(style.joined(separator: ";"))\"" }
        if node.children.isEmpty { out += "/>"; return }
        out += ">"
        for child in node.children { write(child, into: &out) }
        out += "</\(node.name)>"
    }

    private static func escaped(_ s: String) -> String {
        guard s.utf8.contains(where: { $0 == 0x26 || $0 == 0x3C || $0 == 0x3E || $0 == 0x22 }) else { return s }
        return s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }

    // MARK: Style sheets

    /// Resolves `<style>` and `style="…"` into attributes: element, class and id selectors, as drawing programs write them. Anything else is refused,
    /// because a rule left out would change the look.
    enum StyleSheet {
        private struct Rule { let element: String?, classes: [String], ids: [String], declarations: [(String, String)], order: Int
            var weight: (Int, Int, Int, Int) { (ids.count, classes.count, element == nil ? 0 : 1, order) }
        }
        /// Words about text, and hints for the screen: without text they change nothing.
        private static let ignored = ["font", "text-", "letter-", "word-", "line-", "white-space", "writing-mode", "direction", "unicode-bidi", "glyph-", "dominant-baseline", "alignment-baseline", "baseline-shift", "-inkscape-",
                                      "inline-size", "shape-", "solid-", "color-", "image-rendering", "enable-background", "cursor", "pointer-events", "user-select", "block-progression", "kerning", "tab-", "-webkit-font", "-moz-font"]

        static func resolve(_ root: InvoiceVectorLogo.Node) throws {
            var rules: [Rule] = []
            func collect(_ n: InvoiceVectorLogo.Node) throws { if n.name == "style" { rules += try parse(n.text, from: rules.count) }; for c in n.children { try collect(c) } }
            try collect(root)
            guard rules.count <= 2000 else { throw refused("too_complex") }
            let ordered = rules.sorted { $0.weight < $1.weight }
            func apply(_ n: InvoiceVectorLogo.Node) throws {
                let classes = Set((n.attributes["class"] ?? "").split(whereSeparator: \.isWhitespace).map(String.init))
                for rule in ordered where (rule.element == nil || rule.element == n.name) && rule.ids.allSatisfy({ $0 == n.attributes["id"] }) && rule.classes.allSatisfy(classes.contains) {
                    for (key, value) in rule.declarations { n.attributes[key] = value }
                }
                if let own = n.attributes.removeValue(forKey: "style") { for (key, value) in try declarations(own) { n.attributes[key] = value } }
                for c in n.children { try apply(c) }
            }
            try apply(root)
        }

        private static func parse(_ source: String, from start: Int) throws -> [Rule] {
            var text = source, rules: [Rule] = []
            while let open = text.range(of: "/*") {
                guard let close = text.range(of: "*/", range: open.upperBound..<text.endIndex) else { throw refused("invalid") }
                text.replaceSubrange(open.lowerBound..<close.upperBound, with: " ")
            }
            let lower = text.lowercased()
            if lower.contains("@import") { throw refused("external") }
            if lower.contains("@font-face") { throw refused("text") }
            guard !text.contains("@"), !text.contains("\\") else { throw refused("unsupported") }
            var rest = text[...]
            while let open = rest.firstIndex(of: "{") {
                guard let close = rest[open...].firstIndex(of: "}") else { throw refused("invalid") }
                let found = try declarations(String(rest[rest.index(after: open)..<close]))
                for selector in rest[..<open].split(separator: ",", omittingEmptySubsequences: false) {
                    let s = String(selector).trimmed
                    guard s.range(of: #"^(\*|[A-Za-z][A-Za-z0-9]*)?([.#][A-Za-z_-][A-Za-z0-9_-]*)*$"#, options: .regularExpression) != nil, !s.isEmpty else { throw refused("unsupported") }
                    var element = "", classes: [String] = [], ids: [String] = [], kind: Character = " "
                    for c in s {
                        if c == "." { classes.append(""); kind = c } else if c == "#" { ids.append(""); kind = c }
                        else if kind == "." { classes[classes.count - 1].append(c) } else if kind == "#" { ids[ids.count - 1].append(c) } else { element.append(c) }
                    }
                    rules.append(Rule(element: element.isEmpty || element == "*" ? nil : element, classes: classes, ids: ids, declarations: found, order: start + rules.count))
                }
                rest = rest[rest.index(after: close)...]
            }
            guard String(rest).trimmed.isEmpty else { throw refused("invalid") }
            return rules
        }

        private static func declarations(_ text: String) throws -> [(String, String)] {
            try text.split(separator: ";").compactMap { part in
                let s = String(part).trimmed
                if s.isEmpty { return nil }
                guard let colon = s.firstIndex(of: ":") else { throw refused("invalid") }
                let key = String(s[..<colon]).trimmed.lowercased(), value = String(s[s.index(after: colon)...]).trimmed
                // Checked here too: an ignored word must not hide a way out of the file
                _ = key.hasPrefix("font") ? value : try checked(value)
                if painting.contains(key) || blending.contains(key) || ["filter", "marker", "vector-effect", "transform-origin", "transform-box"].contains(key) {
                    guard !value.contains("!") else { throw refused("unsupported") }
                    return (key, value)
                }
                if ignored.contains(where: key.hasPrefix) { return nil }
                throw refused("unsupported")
            }
        }
    }
}

private extension String { var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) } }
