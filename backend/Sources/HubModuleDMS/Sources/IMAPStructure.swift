import Foundation

// Card 96C2AA27: envelope and structure of a mail without loading it (RFC 3501 7.4.2), and the flags a folder setting asks for.

/// One value of a `FETCH` answer.
indirect enum IMAPValue: Sendable, Equatable {
    case nothing, text(String), list([IMAPValue])

    var string: String? { if case .text(let s) = self { s } else { nil } }
    var items: [IMAPValue] { if case .list(let l) = self { l } else { [] } }

    /// The list of `* n FETCH (...)` as name and value pairs, names in capitals.
    static func fetch(_ line: IMAPLine) -> [String: IMAPValue]? {
        guard line.text.hasPrefix("*"), let open = line.text.range(of: " FETCH (", options: .caseInsensitive) else { return nil }
        var rest = Substring(line.text[line.text.index(before: open.upperBound)...]), literals = line.literals[...]
        let pairs = parse(&rest, &literals, depth: 0).items
        var out: [String: IMAPValue] = [:]
        var i = 0
        while i + 1 < pairs.count { out[(pairs[i].string ?? "").uppercased()] = pairs[i + 1]; i += 2 }
        return out
    }

    private static func parse(_ rest: inout Substring, _ literals: inout ArraySlice<[UInt8]>, depth: Int) -> IMAPValue {
        rest = rest.drop { $0 == " " }
        guard let first = rest.first else { return .nothing }
        switch first {
        case "(":
            rest = rest.dropFirst()
            var list: [IMAPValue] = []
            while true {
                rest = rest.drop { $0 == " " }
                if rest.isEmpty { break }
                if rest.first == ")" { rest = rest.dropFirst(); break }
                if depth > 40 { rest = ""; break }   // hostile nesting must not exhaust the stack
                list.append(parse(&rest, &literals, depth: depth + 1))
            }
            return .list(list)
        case "\"":
            rest = rest.dropFirst()
            var out = "", escaped = false
            while let c = rest.popFirst() {
                if escaped { out.append(c); escaped = false } else if c == "\\" { escaped = true } else if c == "\"" { break } else { out.append(c) }
            }
            return .text(out)
        case "\u{0}":
            rest = rest.dropFirst()
            return .text(String(decoding: literals.popFirst() ?? [], as: UTF8.self))
        default:
            // `BODY[]` and the like keep their brackets
            let atom = rest.prefix { $0 != " " && $0 != "(" && $0 != ")" }
            if atom.isEmpty { rest = rest.dropFirst(); return .nothing }
            rest = rest.dropFirst(atom.count)
            return atom.uppercased() == "NIL" ? .nothing : .text(String(atom))
        }
    }
}

/// The parts of a mail as the server describes them.
struct MailPart: Sendable, Equatable {
    var type: String, subtype: String
    var name: String?
    var disposition: String?
    var hasContentID: Bool

    /// Pictures that are part of the text (signatures, logos).
    var isEmbeddedPicture: Bool { type == "image" && disposition == "inline" && hasContentID }
    var isText: Bool { type == "text" && (subtype == "plain" || subtype == "html") && name == nil && disposition != "attachment" }

    static func parts(_ structure: IMAPValue, depth: Int = 0) -> [MailPart] {
        let items = structure.items
        guard let first = items.first else { return [] }
        // Too deeply forwarded to look through: "*" makes the mail be loaded whole instead of being passed over.
        guard depth < 10 else { return [MailPart(type: "*", subtype: "", name: nil, disposition: nil, hasContentID: false)] }
        if case .list = first { return items.prefix { if case .list = $0 { true } else { false } }.flatMap { parts($0, depth: depth + 1) } }
        guard items.count >= 7 else { return [] }
        let type = first.string?.lowercased() ?? "", subtype = items[1].string?.lowercased() ?? ""
        if type == "message", subtype == "rfc822", items.count > 8 { return parts(items[8], depth: depth + 1) }
        func parameter(_ list: IMAPValue, _ key: String) -> String? {
            let l = list.items
            return stride(from: 0, to: max(l.count - 1, 0), by: 2).first { l[$0].string?.lowercased().hasPrefix(key) == true }.flatMap { l[$0 + 1].string }
        }
        let disposition = items.dropFirst(7).first { ["attachment", "inline"].contains($0.items.first?.string?.lowercased() ?? "") }?.items
        let name = disposition.flatMap { $0.count > 1 ? parameter($0[1], "filename") : nil } ?? parameter(items[2], "name")
        return [MailPart(type: type, subtype: subtype, name: name.map(MailParser.decodeWords), disposition: disposition?.first?.string?.lowercased(), hasContentID: items[3] != .nothing)]
    }

    /// Whether a mail with these parts can give a document of the wanted kinds. The file type is checked again after loading.
    static func mayHold(_ parts: [MailPart], pdf: Bool, images: Bool) -> Bool {
        parts.contains { part in
            if part.type == "*" { return true }
            if part.type == "image" { return images && !part.isEmbeddedPicture }
            // pictures are often sent without their type; the content is looked at after loading
            let pictureName = ["png", "jpg", "jpeg", "tif", "tiff", "webp"].contains { part.name?.lowercased().hasSuffix(".\($0)") == true }
            if images, part.subtype == "octet-stream" || pictureName { return true }
            return pdf && !part.isText
        }
    }

    var isPDF: Bool { (type == "application" && subtype == "pdf") || name?.lowercased().hasSuffix(".pdf") == true }
}

/// What the preview shows of a mail, without its content.
struct MailOverview: Sendable {
    var uid: UInt32
    var subject: String?
    var sender: String?
    var date: String?
    var flagged: Bool
    var parts: [MailPart]
}

extension IMAPSession {
    /// Size and structure of one mail; nil if it is gone.
    func structure(of uid: UInt32) async throws -> (size: Int, parts: [MailPart])? {
        let r = try await command("UID FETCH \(uid) (RFC822.SIZE BODYSTRUCTURE)")
        guard r.status == "OK" else { throw IMAPError.protocolError }
        for line in r.untagged {
            if let values = IMAPValue.fetch(line), let size = values["RFC822.SIZE"]?.string.flatMap(Int.init), let body = values["BODYSTRUCTURE"] { return (size, MailPart.parts(body)) }
        }
        return nil
    }

    func overview(of uids: [UInt32]) async throws -> [MailOverview] {
        guard !uids.isEmpty else { return [] }
        let r = try await command("UID FETCH \(uids.map(String.init).joined(separator: ",")) (UID FLAGS INTERNALDATE ENVELOPE BODYSTRUCTURE)")
        guard r.status == "OK" else { throw IMAPError.protocolError }
        return r.untagged.compactMap { line -> MailOverview? in
            guard let values = IMAPValue.fetch(line), let uid = values["UID"]?.string.flatMap(UInt32.init), uids.contains(uid) else { return nil }
            // envelope: date, subject, from, ...; an address is (name route mailbox host)
            let envelope = values["ENVELOPE"]?.items ?? []
            var subject: String?, sender: String?
            if envelope.count > 2 {
                subject = envelope[1].string.map { MailParser.decodeWords($0).removingControls().prefixScalars(300) }
                if let a = envelope[2].items.first?.items, a.count == 4 {
                    let address = [a[2].string, a[3].string].compactMap { $0 }.joined(separator: "@")
                    sender = (a[0].string.map(MailParser.decodeWords) ?? address).removingControls().prefixScalars(200)
                }
            }
            let flags = values["FLAGS"]?.items.compactMap { $0.string?.lowercased() } ?? []
            return MailOverview(uid: uid, subject: subject, sender: sender,
                                date: MailDate.iso(header: envelope.first?.string, received: values["INTERNALDATE"]?.string),
                                flagged: flags.contains("\\flagged"), parts: values["BODYSTRUCTURE"].map { MailPart.parts($0) } ?? [])
        }.sorted { $0.uid > $1.uid }
    }

    /// Marks a mail; colours need keywords (Apple: three bits, Thunderbird: a tag). Nothing else changes.
    func mark(_ uid: UInt32, color: MailFlagColor?) async throws {
        var add = ["\\Flagged"], remove: [String] = []
        if let color, keepsKeywords {
            for (i, bit) in color.appleBits.enumerated() { if bit { add.append("$MailFlagBit\(i)") } else { remove.append("$MailFlagBit\(i)") } }
            if let label = color.thunderbirdLabel { add.append(label) }
        }
        let r = try await command("UID STORE \(uid) +FLAGS.SILENT (\(add.joined(separator: " ")))")
        guard r.status == "OK" else { throw IMAPError.protocolError }
        if !remove.isEmpty { _ = try await command("UID STORE \(uid) -FLAGS.SILENT (\(remove.joined(separator: " ")))") }
    }
}

enum MailDate {
    /// Day and time of the mail as ISO 8601: its `Date` header, or when that is missing or broken the day the server received it.
    static func iso(header: String?, received: String?) -> String? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        func parse(_ text: String?, _ formats: [String]) -> Date? {
            guard var text = text?.trimmingCharacters(in: .whitespaces) else { return nil }
            if let comment = text.firstIndex(of: "(") { text = String(text[..<comment]).trimmingCharacters(in: .whitespaces) }
            for format in formats { formatter.dateFormat = format; if let d = formatter.date(from: text) { return d } }
            return nil
        }
        let date = parse(header, ["EEE, d MMM yyyy HH:mm:ss Z", "d MMM yyyy HH:mm:ss Z", "EEE, d MMM yyyy HH:mm Z", "EEE, d MMM yyyy HH:mm:ss zzz"])
            ?? parse(received, ["d-MMM-yyyy HH:mm:ss Z"])
        return date.map { ISO8601DateFormatter().string(from: $0) }
    }
}
