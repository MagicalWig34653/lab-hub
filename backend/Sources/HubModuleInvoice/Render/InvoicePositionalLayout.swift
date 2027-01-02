import Foundation
import HubCore

// Layout schema 2: a positional layout imported from a `.taxlayout` file (`lab.layout` version 1, docs/MODUL-RECHNUNG.md section 22).
// The version row keeps the file's `layout` and `options` as they came, so an export returns the same layout. Only the picture bytes move out:
// they live in the object store and `layout.media[]` holds their SHA-256. `fonts` maps a font name of the layout to an uploaded font of the tenant.
// Coordinates are points (1/72 inch) from the top left corner. They are geometry, not money, so `Double` is fine here.

/// JSON value that keeps what it does not know.
indirect enum JSONValue: Codable, Equatable, Sendable {
    case null, bool(Bool), int(Int), double(Double), string(String), array([JSONValue]), object([String: JSONValue])

    init(from decoder: any Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let v = try? c.decode(Bool.self) { self = .bool(v) }
        else if let v = try? c.decode(Int.self) { self = .int(v) }
        else if let v = try? c.decode(Double.self) { self = .double(v) }
        else if let v = try? c.decode(String.self) { self = .string(v) }
        else if let v = try? c.decode([JSONValue].self) { self = .array(v) }
        else { self = .object(try c.decode([String: JSONValue].self)) }
    }

    func encode(to encoder: any Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let v): try c.encode(v)
        case .int(let v): try c.encode(v)
        case .double(let v): try c.encode(v)
        case .string(let v): try c.encode(v)
        case .array(let v): try c.encode(v)
        case .object(let v): try c.encode(v)
        }
    }

    subscript(key: String) -> JSONValue? {
        get { if case .object(let o) = self { return o[key] }; return nil }
        set { if case .object(var o) = self { o[key] = newValue; self = .object(o) } }
    }
    var text: String? { if case .string(let v) = self { return v }; return nil }
    var items: [JSONValue] { if case .array(let v) = self { return v }; return [] }
}

struct InvoicePositionalLayout: Sendable, Equatable {
    static let schema = 2
    static let fileFormat = "lab.layout", fileVersion = 1
    static let maxFileBytes = 20 * 1024 * 1024
    /// Limits for the layout without its pictures; the reference letterhead has 67 elements and 40 KB.
    static let maxDocumentBytes = 1024 * 1024, maxElements = 1000, maxMedia = 20, maxVectors = 3

    /// The two groups of texts a person can give a font of their own.
    enum FontArea: String, Codable, Sendable, CaseIterable { case letterhead, document }
    struct FontUse: Hashable, Sendable { let area: FontArea; let name: String }

    struct Rect: Decodable, Equatable, Sendable { let x, y, width, height: Double }
    struct Token: Decodable, Equatable, Sendable {
        private struct Value: Decodable { let _0: String }
        private enum Key: String, CodingKey { case literal, placeholder }
        let literal: String?, placeholder: String?
        init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: Key.self)
            literal = try c.decodeIfPresent(Value.self, forKey: .literal)?._0
            placeholder = try c.decodeIfPresent(Value.self, forKey: .placeholder)?._0
        }
    }
    struct TextStyle: Decodable, Equatable, Sendable {
        let tokens: [Token], fontName: String, fontSize: Double
        let alignment: String?, lineHeight: Double?, kern: Double?, underline: Bool?
        var placeholders: [String] { tokens.compactMap(\.placeholder) }
    }
    struct Decoration: Decodable, Equatable, Sendable { let isLine: Bool?, stroke: [Double]?, fill: [Double]?, width: Double? }
    struct Element: Decodable, Equatable, Sendable {
        struct Visibility: Decodable, Equatable, Sendable { let hidden: Bool? }
        let id: String, kind: String
        let frame: Rect?, visibility: Visibility?, mediaIDs: [String]?, children: [Element]?
        /// A picture whose id starts with `logo` is a place for the logo.
        var isLogoPlace: Bool { kind == "image" && id.hasPrefix("logo") }
    }
    struct Sheet: Decodable, Equatable, Sendable { let id: String?, identifier: String?, bounds: Rect?, backgroundMediaID: String?; let elements: [Element] }
    struct Media: Decodable, Equatable, Sendable { let id: String, kind: String, sha256: String? }
    struct Layout: Decodable, Equatable, Sendable { let modelVersion: Int; let pages: [Sheet]; let rowTemplates: [Sheet]; let media: [Media]? }
    struct Options: Decodable, Equatable, Sendable {
        let text: [String: TextStyle]?, textColors: [String: [Double]]?, decorations: [String: Decoration]?
        let follows: [String: String]?, hideWithout: [String: String]?, shortDates: Bool?
    }
    struct Font: Codable, Equatable, Sendable { let area: FontArea; let name: String; let sha256: String; let label: String }

    /// Kept as imported (pictures replaced by their hash).
    private(set) var document: JSONValue
    private(set) var layout: Layout
    private(set) var options: Options
    private(set) var fonts: [Font]

    static func == (a: Self, b: Self) -> Bool { a.document == b.document }

    // MARK: Reading

    struct Picture: Sendable { let contentType: String; let data: Data; let info: InvoiceLogo.Info; var svg: String? }
    /// `vectors`: SVG and PDF pictures by SHA-256, still to be checked by the worker.
    struct Imported: Sendable { let name: String; var layout: InvoicePositionalLayout; let pictures: [Picture]; let vectors: [(sha256: String, picture: (contentType: String, data: Data))] }

    private struct FileHeader: Decodable { let format: String; let formatVersion: Int }

    /// Reads a layout file. Errors name the field `file` with a code the user interface has a sentence for.
    static func read(file data: Data) throws -> Imported {
        guard data.count <= maxFileBytes else { throw HubError(.payloadTooLarge, "payload_too_large") }
        guard let header = try? JSONDecoder().decode(FileHeader.self, from: data), header.format == fileFormat else { throw InvoiceError.invalid("file", "not_a_layout") }
        guard header.formatVersion <= fileVersion else { throw InvoiceError.invalid("file", "newer_version") }
        guard let file = try? JSONDecoder().decode(JSONValue.self, from: data), var layout = file["layout"], case .object = layout, let options = file["options"], case .object = options
        else { throw InvoiceError.invalid("file", "damaged") }

        // Scripts are never run, so they are not kept either
        layout["scripts"] = .array([])
        var pictures: [Picture] = [], media: [JSONValue] = [], vectors: [(sha256: String, picture: (contentType: String, data: Data))] = []
        // Letter paper behind the page is not printed here, so only pictures that stand in a place are taken over
        let placed = Set(((layout["pages"]?.items ?? []) + (layout["rowTemplates"]?.items ?? [])).flatMap { $0["elements"]?.items ?? [] }.flatMap { $0["mediaIDs"]?.items ?? [] }.compactMap(\.text))
        guard layout["media"]?.items.count ?? 0 <= maxMedia else { throw InvoiceError.invalid("file", "too_many_pictures") }
        for var item in layout["media"]?.items ?? [] {
            guard let id = item["id"]?.text, let kind = item["kind"]?.text, !id.isEmpty else { throw InvoiceError.invalid("file", "damaged") }
            // Other kinds cannot be printed here: the place stays empty and the layout says so (`warnings`)
            if let type = ["png": "image/png", "jpeg": "image/jpeg"][kind] {
                guard let bytes = item["data"]?.text.flatMap({ Data(base64Encoded: $0, options: .ignoreUnknownCharacters) }) else { throw InvoiceError.invalid("file", "damaged") }
                pictures.append(try picture(bytes, contentType: type, field: "file"))
                item["sha256"] = .string(InvoiceValidation.sha256([bytes]))
            } else if ["pdf", "svg", "unknown"].contains(kind), placed.contains(id), let bytes = item["data"]?.text.flatMap({ Data(base64Encoded: $0, options: .ignoreUnknownCharacters) }),
                      bytes.count <= InvoiceLogo.maxBytes, let type = InvoiceLogo.detect([UInt8](bytes.prefix(1024))), InvoiceLogo.vectorTypes.contains(type) {
                let sha = InvoiceValidation.sha256([bytes])
                if !vectors.contains(where: { $0.sha256 == sha }) { vectors.append((sha, (type, bytes))) }
                // Each one is checked by the worker while the import waits
                guard vectors.count <= maxVectors else { throw InvoiceError.invalid("file", "too_many_pictures") }
                item["sha256"] = .string(sha)
            }
            item["data"] = nil
            media.append(item)
        }
        layout["media"] = .array(media)
        let name = String((file["name"]?.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines).prefix(100))
        let result = try parse(.object(["schema": .int(schema), "layout": layout, "options": options, "fonts": .array([])])).stampingKind()
        return Imported(name: name.isEmpty ? "Rechnungslayout" : name, layout: result, pictures: pictures, vectors: vectors)
    }

    static func picture(_ data: Data, contentType: String, field: String) throws -> Picture {
        guard data.count <= InvoiceLogo.maxBytes else { throw InvoiceError.invalid(field, "picture_too_large") }
        do { return Picture(contentType: contentType, data: data, info: try InvoiceLogo.inspect(data, contentType: contentType)) }
        catch let e as HubError where e.errors.first?.code == "dimensions" { throw InvoiceError.invalid(field, "picture_too_large") }
        catch { throw InvoiceError.invalid(field, "picture_damaged") }
    }

    static func fromStored(_ json: String) throws -> InvoicePositionalLayout { try parse(try JSONDecoder().decode(JSONValue.self, from: Data(json.utf8))) }

    /// Schema number of a stored parameter document.
    static func schemaNumber(_ json: String) -> Int? {
        struct Head: Decodable { let schema: Int }
        return try? JSONDecoder().decode(Head.self, from: Data(json.utf8)).schema
    }

    static func parse(_ document: JSONValue) throws -> InvoicePositionalLayout {
        struct Stored: Decodable { let schema: Int; let layout: Layout; let options: Options; let fonts: [Font]? }
        guard let bytes = try? JSONEncoder().encode(document), let stored = try? JSONDecoder().decode(Stored.self, from: bytes), stored.schema == schema, stored.layout.modelVersion == 1
        else { throw InvoiceError.invalid("file", "damaged") }
        // PostgreSQL cannot keep U+0000 in jsonb
        guard bytes.count <= maxDocumentBytes else { throw InvoiceError.invalid("file", "too_complex") }
        guard bytes.range(of: Data("\\u0000".utf8)) == nil else { throw InvoiceError.invalid("file", "damaged") }
        let sheets = stored.layout.pages + stored.layout.rowTemplates
        guard !stored.layout.pages.isEmpty, stored.layout.pages.allSatisfy({ page in page.elements.contains { $0.kind == "table" && $0.frame != nil } }) else { throw InvoiceError.invalid("file", "no_table") }
        guard sheets.reduce(0, { $0 + $1.elements.count }) <= maxElements else { throw InvoiceError.invalid("file", "too_complex") }
        func fine(_ r: Rect?, page: Bool = false) -> Bool {
            guard let r else { return false }
            return [r.x, r.y, r.width, r.height].allSatisfy { $0.isFinite && abs($0) <= 5000 } && r.width >= 0 && r.height >= 0 && (!page || (r.width >= 100 && r.height >= 100))
        }
        guard stored.layout.pages.allSatisfy({ fine($0.bounds, page: true) }), stored.layout.rowTemplates.allSatisfy({ fine($0.bounds) }),
              sheets.allSatisfy({ $0.elements.allSatisfy { fine($0.frame) } }),
              // a page must have room for rows, otherwise a long invoice would never end
              stored.layout.pages.allSatisfy({ $0.elements.first { $0.kind == "table" }?.frame.map { $0.height >= 100 } ?? false }),
              (stored.options.text ?? [:]).values.allSatisfy({ (1...200).contains($0.fontSize) && $0.fontName.count <= 100 && ($0.lineHeight.map { (1...500).contains($0) } ?? true) && abs($0.kern ?? 0) <= 100 })
        else { throw InvoiceError.invalid("file", "damaged") }
        return InvoicePositionalLayout(document: document, layout: stored.layout, options: stored.options, fonts: stored.fonts ?? [])
    }

    var canonicalJSON: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return String(decoding: (try? encoder.encode(document)) ?? Data("{}".utf8), as: UTF8.self)
    }

    // MARK: Writing

    /// The layout as a file for the invoice app. `pictures` holds the bytes by SHA-256.
    func file(name: String, pictures: [String: Data]) throws -> Data {
        var out = document["layout"] ?? .object([:])
        out["media"] = .array((out["media"]?.items ?? []).compactMap { item in
            var item = item
            guard let sha = item["sha256"]?.text, let bytes = pictures[sha] else { return nil }
            item["sha256"] = nil
            item["data"] = .string(bytes.base64EncodedString())
            return item
        })
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(JSONValue.object(["format": .string(Self.fileFormat), "formatVersion": .int(Self.fileVersion), "name": .string(name),
                                                    "layout": out, "options": document["options"] ?? .object([:])]))
    }

    // MARK: Logo and fonts

    var hasLogoPlace: Bool { layout.pages.contains { $0.elements.contains(where: \.isLogoPlace) } }
    var pictureHashes: Set<String> { Set((layout.media ?? []).compactMap(\.sha256)) }

    /// SHA-256 of the picture in the first filled logo place.
    var logo: String? {
        let id = layout.pages.lazy.flatMap(\.elements).first { $0.isLogoPlace && !($0.mediaIDs ?? []).isEmpty }?.mediaIDs?.first
        return layout.media?.first { $0.id == id }?.sha256
    }

    /// Puts one picture into every logo place (nil empties them).
    func settingLogo(_ asset: (sha256: String, contentType: String, size: Int)?) throws -> InvoicePositionalLayout {
        guard hasLogoPlace else { throw InvoiceError.invalid("logo_sha256", "no_place") }
        let logoID = "logo"
        var used = Set<String>()
        func update(_ sheet: JSONValue) -> JSONValue {
            var sheet = sheet
            sheet["elements"] = .array((sheet["elements"]?.items ?? []).map { element in
                var element = element
                if element["kind"]?.text == "image", element["id"]?.text?.hasPrefix("logo") == true { element["mediaIDs"] = .array(asset == nil ? [] : [.string(logoID)]) }
                else { used.formUnion((element["mediaIDs"]?.items ?? []).compactMap(\.text)) }
                return element
            })
            return sheet
        }
        var copy = document
        var inner = copy["layout"] ?? .object([:])
        inner["pages"] = .array((inner["pages"]?.items ?? []).map(update))
        // Pictures no element uses any more leave the layout; one another element shares under the same id keeps its bytes
        var media = (inner["media"]?.items ?? []).filter { item in item["id"]?.text.map(used.contains) ?? false }
        if let asset {
            guard !used.contains(logoID) else { throw InvoiceError.invalid("logo_sha256", "no_place") }
            media.append(.object(["id": .string(logoID), "kind": .string(Self.mediaKind(asset.contentType)), "byteCount": .int(asset.size),
                                  "location": .string("native"), "sha256": .string(asset.sha256)]))
        }
        inner["media"] = .array(media)
        copy["layout"] = inner
        return try Self.parse(copy)
    }

    /// Forgets the bytes of a picture; its entry stays, so `warnings` names it.
    func withoutPicture(_ sha256: String) throws -> InvoicePositionalLayout {
        var copy = document, inner = document["layout"] ?? .object([:])
        inner["media"] = .array((inner["media"]?.items ?? []).map { item in var item = item; if item["sha256"]?.text == sha256 { item["sha256"] = nil }; return item })
        copy["layout"] = inner
        return try Self.parse(copy)
    }

    /// Kind of a picture in a layout file. The invoice app knows no SVG; `unknown` lets it open the file, and the bytes tell what it is.
    private static func mediaKind(_ contentType: String) -> String { ["image/png": "png", "image/jpeg": "jpeg", "application/pdf": "pdf"][contentType] ?? "unknown" }

    /// Texts with a font, grouped the way a person sees them: the letterhead (page texts about the sender only) and the invoice text (everything else).
    var fontUses: [FontUse] {
        var seen = Set<FontUse>(), out: [FontUse] = []
        for (sheets, page) in [(layout.pages, true), (layout.rowTemplates, false)] {
            for element in sheets.flatMap(\.elements) where element.kind == "text" {
                guard let style = options.text?[element.id], !style.tokens.isEmpty else { continue }
                let use = FontUse(area: area(element, style, onPage: page), name: style.fontName)
                if seen.insert(use).inserted { out.append(use) }
            }
        }
        return out.sorted { ($0.area.rawValue == "letterhead" ? 0 : 1, $0.name) < ($1.area.rawValue == "letterhead" ? 0 : 1, $1.name) }
    }

    /// A label such as „IBAN“ belongs to the value it is hidden without.
    func area(_ element: Element, _ style: TextStyle, onPage: Bool) -> FontArea {
        let names = style.placeholders + [options.hideWithout?[element.id]].compactMap { $0 }
        return onPage && !names.isEmpty && names.allSatisfy { $0.hasPrefix("me.") } ? .letterhead : .document
    }

    func font(_ use: FontUse) -> Font? { fonts.first { $0.area == use.area && $0.name == use.name } }

    func settingFont(_ use: FontUse, to font: (sha256: String, label: String)?) throws -> InvoicePositionalLayout {
        guard fontUses.contains(use) else { throw InvoiceError.invalid("fonts", "not_used") }
        var list = fonts.filter { $0.area != use.area || $0.name != use.name }
        if let font { list.append(Font(area: use.area, name: use.name, sha256: font.sha256, label: font.label)) }
        var copy = document
        copy["fonts"] = .array(list.sorted { ($0.area.rawValue, $0.name) < ($1.area.rawValue, $1.name) }.map {
            .object(["area": .string($0.area.rawValue), "name": .string($0.name), "sha256": .string($0.sha256), "label": .string($0.label)])
        })
        return try Self.parse(copy)
    }

    // MARK: What the hub cannot print

    struct Warning: Encodable, Equatable, Sendable { let code: String; var detail: String? }

    /// Shown with the layout, so nothing disappears silently.
    var warnings: [Warning] {
        var out: [Warning] = []
        let sheets = layout.pages + layout.rowTemplates
        let styles = sheets.flatMap(\.elements).compactMap { options.text?[$0.id] }
        let used = Set(styles.flatMap(\.placeholders))
        for name in used.sorted() where !InvoicePositionalData.knownPlaceholders.contains(name) { out.append(Warning(code: "unknown_placeholder", detail: name)) }
        for e in sheets.flatMap(\.elements) where !["text", "shape", "image", "table"].contains(e.kind) || !(e.children ?? []).isEmpty { out.append(Warning(code: "unsupported_element", detail: e.id)) }
        if sheets.contains(where: { $0.backgroundMediaID != nil }) || (layout.media ?? []).contains(where: { $0.sha256 == nil }) { out.append(Warning(code: "picture_not_supported")) }
        for (code, names) in [("missing_number", ["entry.nr", "object.nr"]), ("missing_date", ["entry.entryDate", "object.entryDate"]), ("missing_recipient", Array(InvoicePositionalData.recipientPlaceholders)),
                              ("missing_total", ["entry.openBalance", "entry.gross", "object.openBalance", "object.totalPriceIncludingTax"])] where used.isDisjoint(with: names) { out.append(Warning(code: code)) }
        let rows = Set(layout.rowTemplates.compactMap(\.identifier))
        if !rows.contains("_$(EntryItem)") { out.append(Warning(code: "missing_positions")) }
        return out
    }
}
