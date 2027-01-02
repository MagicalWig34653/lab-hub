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
    static let maxStyleBytes = 128 * 1024, maxRules = 1000

    struct Checked: Equatable, Sendable { let svg: String; let width: Double; let height: Double }

    /// Codes: `script`, `external`, `entities`, `text`, `picture`, `effects`, `unsupported`, `too_complex`, `size`, `invalid`.
    static func refused(_ code: String) -> HubError { InvoiceError.invalid("logo", code) }

    static func check(_ data: Data) throws -> Checked {
        guard data.count <= maxBytes else { throw refused("too_complex") }
        var reader = Reader(data)
        let root = try reader.read()
        try StyleSheet.resolve(root)
        useAlphaMasks(root)
        var known: [String: String] = [:]
        try clean(root, known: &known)
        try renameIDs(root)
        guard hasShape(root) else { throw refused("invalid") }
        try limitExpansion(root)

        let (box, width, height) = try size(root)
        root.attributes["viewBox"] = box; root.attributes["width"] = number(width); root.attributes["height"] = number(height)
        for name in ["x", "y", "preserveAspectRatio"] { root.attributes[name] = nil }
        var out = ""
        try write(root, isRoot: true, into: &out)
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
    /// Shown only under conditions, which paper does not have.
    private static let conditions: Set<String> = ["systemLanguage", "requiredExtensions", "requiredFeatures"]

    /// `known`: one rule of a style sheet can give thousands of elements the same value; it is looked at once.
    private static func clean(_ node: Node, known: inout [String: String]) throws {
        for (key, raw) in node.attributes {
            let value = raw.trimmed
            switch key {
            case "filter": guard value == "none" else { throw refused("effects") }; node.attributes[key] = nil
            case "marker":
                for part in ["marker-start", "marker-mid", "marker-end"] where node.attributes[part] == nil { node.attributes[part] = try VectorValue.checked(value, for: part) }
                node.attributes[key] = nil
            case "vector-effect", "transform-origin", "transform-box":
                guard ["none", "0", "0 0", "0px 0px", "view-box"].contains(value) else { throw refused("unsupported") }
                node.attributes[key] = nil
            case "pathLength":
                guard (node.attributes["stroke-dasharray"] ?? "none").trimmed == "none" else { throw refused("unsupported") }
                node.attributes[key] = nil
            case "id": break
            case _ where conditions.contains(key): throw refused("unsupported")
            case _ where geometry.contains(key) || painting.contains(key) || blending.contains(key):
                let same = key + "=" + value
                if known[same] == nil { known[same] = try VectorValue.checked(value, for: key) }
                node.attributes[key] = known[same]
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
            try clean(child, known: &known)
            kept.append(child)
        }
        node.children = kept
    }

    private static func hasText(_ node: Node) -> Bool { !node.text.allSatisfy(\.isWhitespace) || node.attributes["href"] != nil || node.children.contains(where: hasText) }
    private static func hasShape(_ node: Node) -> Bool { shapes.contains(node.name) || node.children.contains(where: hasShape) }

    /// Every id gets a short name of its own, and every reference has to find one: what is counted here is then what every reader of the file follows.
    private static func renameIDs(_ root: Node) throws {
        var names: [String: String] = [:]
        func collect(_ n: Node) {
            if let id = n.attributes["id"] { if names[id] == nil { names[id] = "i\(names.count)"; n.attributes["id"] = names[id] } else { n.attributes["id"] = nil } }
            n.children.forEach(collect)
        }
        func point(_ n: Node) throws {
            for key in references { if let value = n.attributes[key], let (target, rest) = VectorValue.reference(value, for: key) {
                guard let name = names[target] else { throw refused("unsupported") }
                n.attributes[key] = key == "href" ? "#" + name : "url(#\(name))" + rest
            } }
            try n.children.forEach(point)
        }
        collect(root)
        try point(root)
    }

    private static let references = ["href", "fill", "stroke", "clip-path", "mask", "marker-start", "marker-mid", "marker-end"]
    private static func targets(_ node: Node) -> [String] { references.compactMap { key in node.attributes[key].flatMap { VectorValue.reference($0, for: key)?.target } } }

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
        if let raw = root.attributes["viewBox"] { box = raw.split(whereSeparator: { $0.isWhitespace || $0 == "," }).map { Double($0) ?? .nan } }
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

    private static func write(_ node: Node, isRoot: Bool = false, into out: inout String) throws {
        out += "<" + node.name
        if isRoot { out += " xmlns=\"\(svgSpace)\"" }
        for (key, value) in node.attributes.sorted(by: { $0.key < $1.key }) where !blending.contains(key) { out += " \(key)=\"\(value)\"" }
        let style = blending.sorted().compactMap { key in node.attributes[key].map { "\(key):\($0)" } }
        if !style.isEmpty { out += " style=\"\(style.joined(separator: ";"))\"" }
        // Rules of a style sheet may reach every element: the text must not outgrow the file by much
        guard out.utf8.count <= 2 * maxBytes else { throw refused("too_complex") }
        if node.children.isEmpty { out += "/>"; return }
        out += ">"
        for child in node.children { try write(child, into: &out) }
        out += "</\(node.name)>"
    }

    // MARK: Style sheets

    /// Resolves `<style>` and `style="…"` into attributes: element, class and id selectors, as drawing programs write them. Anything else is refused,
    /// because a rule left out would change the look.
    enum StyleSheet {
        private struct Rule { let element: String?, classes: [String], ids: [String], declarations: [String: String], order: Int
            var weight: (Int, Int, Int, Int) { (ids.count, classes.count, element == nil ? 0 : 1, order) }
        }
        /// Words about text, and hints for the screen: without text they change nothing.
        private static let ignored = ["font", "text-", "letter-", "word-", "line-", "white-space", "writing-mode", "direction", "unicode-bidi", "glyph-", "dominant-baseline", "alignment-baseline", "baseline-shift", "-inkscape-",
                                      "inline-size", "shape-", "solid-", "color-", "image-rendering", "enable-background", "cursor", "pointer-events", "user-select", "block-progression", "kerning", "tab-", "-webkit-font", "-moz-font"]

        static func resolve(_ root: InvoiceVectorLogo.Node) throws {
            var rules: [Rule] = []
            func collect(_ n: InvoiceVectorLogo.Node) throws { if n.name == "style" { try add(n, to: &rules) }; for c in n.children { try collect(c) } }
            try collect(root)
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

        private static func add(_ node: InvoiceVectorLogo.Node, to rules: inout [Rule]) throws {
            guard node.text.utf8.count <= maxStyleBytes else { throw refused("too_complex") }
            guard ["", "all", "print"].contains((node.attributes["media"] ?? "").trimmed.lowercased()) else { throw refused("unsupported") }
            let text = try withoutComments(node.text)
            let lower = text.lowercased()
            if lower.contains("@import") { throw refused("external") }
            if lower.contains("@font-face") { throw refused("text") }
            guard !text.contains("@"), !text.contains("\\") else { throw refused("unsupported") }
            var rest = text[...]
            while let open = rest.firstIndex(of: "{") {
                guard let close = rest[open...].firstIndex(of: "}") else { throw refused("invalid") }
                let found = try declarations(String(rest[rest.index(after: open)..<close]))
                for selector in rest[..<open].split(separator: ",", omittingEmptySubsequences: false) {
                    guard rules.count < maxRules else { throw refused("too_complex") }
                    let s = String(selector).trimmed
                    guard s.range(of: #"^(\*|[A-Za-z][A-Za-z0-9]*)?([.#][A-Za-z_-][A-Za-z0-9_-]*)*$"#, options: .regularExpression) != nil, !s.isEmpty else { throw refused("unsupported") }
                    var element = "", classes: [String] = [], ids: [String] = [], kind: Character = " "
                    for c in s {
                        if c == "." { classes.append(""); kind = c } else if c == "#" { ids.append(""); kind = c }
                        else if kind == "." { classes[classes.count - 1].append(c) } else if kind == "#" { ids[ids.count - 1].append(c) } else { element.append(c) }
                    }
                    rules.append(Rule(element: element.isEmpty || element == "*" ? nil : element, classes: classes, ids: ids, declarations: found, order: rules.count))
                }
                rest = rest[rest.index(after: close)...]
            }
            guard String(rest).trimmed.isEmpty else { throw refused("invalid") }
        }

        private static func withoutComments(_ text: String) throws -> String {
            let bytes = Array(text.utf8)
            var out: [UInt8] = [], i = 0
            while i < bytes.count {
                guard bytes[i] == 0x2F, i + 1 < bytes.count, bytes[i + 1] == 0x2A else { out.append(bytes[i]); i += 1; continue }
                i += 2
                while i + 1 < bytes.count, !(bytes[i] == 0x2A && bytes[i + 1] == 0x2F) { i += 1 }
                guard i + 1 < bytes.count else { throw refused("invalid") }
                i += 2
                out.append(0x20)
            }
            return String(decoding: out, as: UTF8.self)
        }

        /// The last one of a name wins.
        private static func declarations(_ text: String) throws -> [String: String] {
            guard text.utf8.count <= maxStyleBytes else { throw refused("too_complex") }
            var out: [String: String] = [:]
            for part in text.split(separator: ";") {
                let s = String(part).trimmed
                if s.isEmpty { continue }
                guard let colon = s.firstIndex(of: ":") else { throw refused("invalid") }
                let key = String(s[..<colon]).trimmed.lowercased(), value = String(s[s.index(after: colon)...]).trimmed
                if painting.contains(key) || blending.contains(key) { out[key] = try VectorValue.checked(value, for: key) }
                else if ["filter", "marker", "vector-effect", "transform-origin", "transform-box"].contains(key) { out[key] = value }
                else if ignored.contains(where: key.hasPrefix) { if value.lowercased().contains("url") { throw refused("external") } }
                else { throw refused("unsupported") }
            }
            return out
        }
    }
}

/// Values as they are written again: ASCII only, in forms that the browser and the printer read alike. Everything else is refused, because a colour one of
/// them does not know would be black on paper.
enum VectorValue {
    private static let colours: Set<String> = ["fill", "stroke", "stop-color", "color"]
    private static let transforms: Set<String> = ["transform", "gradientTransform", "patternTransform"]
    /// Values that are no lengths.
    private static let free: Set<String> = ["d", "points", "viewBox", "preserveAspectRatio", "orient"]
    private static let units: Set<String> = ["", "px", "pt", "pc", "mm", "cm", "in", "%"]
    private static let words = Set("""
        aliceblue antiquewhite aqua aquamarine azure beige bisque black blanchedalmond blue blueviolet brown burlywood cadetblue chartreuse chocolate coral cornflowerblue cornsilk crimson cyan darkblue darkcyan darkgoldenrod \
        darkgray darkgreen darkgrey darkkhaki darkmagenta darkolivegreen darkorange darkorchid darkred darksalmon darkseagreen darkslateblue darkslategray darkslategrey darkturquoise darkviolet deeppink deepskyblue dimgray dimgrey \
        dodgerblue firebrick floralwhite forestgreen fuchsia gainsboro ghostwhite gold goldenrod gray green greenyellow grey honeydew hotpink indianred indigo ivory khaki lavender lavenderblush lawngreen lemonchiffon lightblue \
        lightcoral lightcyan lightgoldenrodyellow lightgray lightgreen lightgrey lightpink lightsalmon lightseagreen lightskyblue lightslategray lightslategrey lightsteelblue lightyellow lime limegreen linen magenta maroon \
        mediumaquamarine mediumblue mediumorchid mediumpurple mediumseagreen mediumslateblue mediumspringgreen mediumturquoise mediumvioletred midnightblue mintcream mistyrose moccasin navajowhite navy oldlace olive olivedrab \
        orange orangered orchid palegoldenrod palegreen paleturquoise palevioletred papayawhip peachpuff peru pink plum powderblue purple red rosybrown royalblue saddlebrown salmon sandybrown seagreen seashell sienna silver \
        skyblue slateblue slategray slategrey snow springgreen steelblue tan teal thistle tomato turquoise violet wheat white whitesmoke yellow yellowgreen none transparent inherit
        """.split(separator: " ").map(String.init))

    private static func refused(_ code: String) -> HubError { InvoiceVectorLogo.refused(code) }
    private static func matches(_ value: String, _ pattern: String) -> Bool { value.range(of: pattern, options: .regularExpression) != nil }

    /// The id a value points to, and what follows the reference (a colour to fall back to).
    static func reference(_ value: String, for key: String) -> (target: String, rest: String)? {
        if key == "href" { return value.hasPrefix("#") ? (String(value.dropFirst()), "") : nil }
        guard value.hasPrefix("url(#"), let end = value.unicodeScalars.firstIndex(of: ")") else { return nil }
        return (String(value.unicodeScalars[value.unicodeScalars.index(value.startIndex, offsetBy: 5)..<end]), String(value.unicodeScalars[value.unicodeScalars.index(after: end)...]))
    }

    static func checked(_ value: String, for key: String) throws -> String {
        if key == "href" {
            guard value.hasPrefix("#") else { throw refused("external") }
            return value
        }
        let isColour = colours.contains(key)
        if isColour || ["clip-path", "mask", "marker-start", "marker-mid", "marker-end"].contains(key) {
            guard value.utf8.count <= 1000 else { throw refused("unsupported") }
            if value.lowercased().hasPrefix("url(") {
                let scalars = value.unicodeScalars
                guard let end = scalars.firstIndex(of: ")") else { throw refused("invalid") }
                let inside = String(scalars[scalars.index(scalars.startIndex, offsetBy: 4)..<end]).trimmingCharacters(in: CharacterSet(charactersIn: " \t\r\n\"'"))
                guard inside.hasPrefix("#") else { throw refused("external") }
                let rest = String(scalars[scalars.index(after: end)...]).trimmed
                guard rest.isEmpty || isColour else { throw refused("unsupported") }
                return "url(\(inside))" + (rest.isEmpty ? "" : " " + (try colour(rest)))
            }
            if isColour { return try colour(value) }
            guard value == "none" || value == "inherit" else { throw refused(value.lowercased().contains("url") ? "external" : "unsupported") }
            return value
        }
        if key == "d" || key == "points" {
            guard value.utf8.allSatisfy({ (0x2B...0x39).contains($0) || (0x41...0x5A).contains($0) || (0x61...0x7A).contains($0) || [0x20, 0x09, 0x0A, 0x0D].contains($0) }) else { throw refused("invalid") }
            return value
        }
        guard value.utf8.count <= 4096, matches(value, transforms.contains(key) ? #"^[A-Za-z0-9 \t\r\n.,()+-]*$"# : #"^[A-Za-z0-9 \t\r\n.,%+-]*$"#) else { throw refused(value.lowercased().contains("url") ? "external" : "unsupported") }
        if transforms.contains(key) {
            guard matches(value, #"^((matrix|translate|scale|rotate|skewX|skewY)[ \t\r\n]*\([^()A-DF-Za-df-z]*\)[ \t\r\n,]*)*$"#) else { throw refused("unsupported") }
        } else if !free.contains(key), value.utf8.first.map({ (0x30...0x39).contains($0) || [0x2B, 0x2D, 0x2E].contains($0) }) == true {
            for part in value.split(whereSeparator: { $0 == "," || $0.isWhitespace }) {
                // „1e3“ is a number, „1em“ a length that depends on a font
                guard let number = part.range(of: #"^[+-]?([0-9]+\.?[0-9]*|\.[0-9]+)([eE][+-]?[0-9]+)?"#, options: .regularExpression), units.contains(String(part[number.upperBound...])) else { throw refused("unsupported") }
            }
        }
        return value
    }

    private static func colour(_ value: String) throws -> String {
        let small = value.lowercased()
        if small == "currentcolor" { return "currentColor" }
        if words.contains(small) || matches(small, "^#([0-9a-f]{3}|[0-9a-f]{4}|[0-9a-f]{6}|[0-9a-f]{8})$") { return small }
        let number = #"[ \t\r\n]*[0-9]*\.?[0-9]+[ \t\r\n]*"#
        guard matches(small, "^(rgba?\\((\(number),\(number),\(number)|\(number)%[ ]*,\(number)%[ ]*,\(number)%[ ]*)|hsla?\\(\(number),\(number)%[ ]*,\(number)%[ ]*)(,\(number))?\\)$") else {
            throw refused(small.contains("url") ? "external" : "unsupported")
        }
        return small
    }
}

fileprivate extension String { var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) } }
