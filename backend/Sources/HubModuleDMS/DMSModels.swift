import Vapor
import Foundation
import HubCore

// WP-D2: Ein- und Ausgabeformate des DMS. Felder in snake_case wie im Vertrag (contracts/openapi.yaml).

enum DMSError {
    static func invalid(_ field: String, _ code: String = "invalid") -> HubError { HubError.invalid(field, code) }
    static let notFound = HubError(.notFound, "not_found")
    static let trashed = HubError(.conflict, "document_trashed")
}

struct DMSFileOut: Content, Sendable, Equatable {
    var id: UUID
    var created_at: String
    let role: String
    let mime: String
    let size_bytes: Int64
    let sha256: String
    let page_count: Int?
    let original_name: String?
}

struct DMSDocumentOut: Content, Sendable {
    let id: UUID
    let title: String
    let doc_date: String?
    let received_at: String
    let document_type_id: UUID?
    let storage_path_id: UUID?
    /// Card 02AB965A: the one folder of the document; missing = inbox.
    let folder_id: UUID?
    let correspondent_id: UUID?
    let asn: Int64?
    let status: String
    let trashed_at: String?
    let trash_reason: String?
    let created_by: UUID?
    let created_at: String
    let updated_at: String
    let rev: Int
    /// WP-D9: Eingangsquelle (upload, mail, folder, share, import, api, unknown).
    let source: String
    /// WP-D9: Anzahl offener Vorschläge (Regeln, Kontakt-Abgleich, Extraktion).
    let open_suggestions: Int
    /// WP-PA4: Miniatur (Rolle `thumbnail`) vorhanden.
    let has_thumbnail: Bool
    var tag_ids: [UUID]?
    var fields: [String: DMSFieldValue]?
    /// Card C7552498: the one field "Art". `kind_id` = `document_type_id`; `kind` = the built-in kind the document counts as (chosen, else detected).
    var kind_id: UUID?
    var kind: String?
    /// Detected kind that disagreed with the chosen one at the update.
    var kind_conflict: String?
    var files: [DMSFileOut]?
    /// Nur bei Upload: andere Dokumente des Mandanten mit demselben Original (Hinweis, nie Ablehnung).
    var duplicates: [UUID]?
    /// Nur bei Upload (WP-O2): Eingangsvorgang; Fortschritt über `GET documents/{id}/processing`.
    var ingest_item_id: UUID?
    /// WP-D7: Dokumentart und wichtigste Fakten (Betrag, Währung, Datum, Fälligkeit, Referenz); in der Einzelansicht mit allen Fakten. Fehlt, solange nichts extrahiert wurde.
    var extraction: DMSExtractionOut?
    /// Detail view only: where the document came from.
    var origin: DMSOriginOut?
    /// Detail view only (card 87B0610A): the finished record this document was filed for. Such a document cannot be deleted.
    var filed_record: DMSFiledRecordOut?
}

/// Wert eines benutzerdefinierten Feldes (JSON-Skalar).
enum DMSFieldValue: Codable, Sendable, Equatable {
    case string(String), int(Int64), bool(Bool)

    init(from decoder: any Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let b = try? c.decode(Bool.self) { self = .bool(b) }
        else if let i = try? c.decode(Int64.self) { self = .int(i) }
        else if let s = try? c.decode(String.self) { self = .string(s) }
        else { throw DecodingError.dataCorruptedError(in: c, debugDescription: "unsupported field value") }
    }
    func encode(to encoder: any Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self { case .string(let s): try c.encode(s); case .int(let i): try c.encode(i); case .bool(let b): try c.encode(b) }
    }
}

/// Metadaten ändern (nur gesetzte Felder). `null` löscht `doc_date`, Typ, Pfad und Korrespondent und legt das Dokument zurück in den Eingang (`folder_id`); `tag_ids` ersetzt die Zuordnung vollständig.
/// `fields` setzt Werte je Feldcode (`null` entfernt den Wert).
struct DMSDocumentPatch: Decodable, Sendable {
    var title: String?
    var doc_date: String?
    var document_type_id: UUID?
    var storage_path_id: UUID?
    var folder_id: UUID?
    var correspondent_id: UUID?
    var tag_ids: [UUID]?
    var fields: [String: DMSFieldValue?]?
    /// Card 19349F2B: own values that win over what was recognised; `null` returns to the recognised one.
    var amount: String?
    var currency: String?
    var due_date: String?
    var reference: String?
    private(set) var present: Set<String> = []

    private enum Keys: String, CodingKey { case title, doc_date, document_type_id, kind_id, storage_path_id, folder_id, correspondent_id, tag_ids, fields, amount, currency, due_date, reference }
    /// Leere Änderung für die Massenbearbeitung (WP-PA5), danach je Feld `set`.
    init() {}
    mutating func set(document_type_id v: UUID?) { document_type_id = v; present.insert("document_type_id") }
    mutating func set(correspondent_id v: UUID?) { correspondent_id = v; present.insert("correspondent_id") }
    mutating func set(folder_id v: UUID?) { folder_id = v; present.insert("folder_id") }
    mutating func set(tag_ids v: [UUID]) { tag_ids = v; present.insert("tag_ids") }
    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        for key in c.allKeys { present.insert(key.rawValue) }
        title = try c.decodeIfPresent(String.self, forKey: .title)
        doc_date = try c.decodeIfPresent(String.self, forKey: .doc_date)
        let typeID = try c.decodeIfPresent(UUID.self, forKey: .document_type_id), kindID = try c.decodeIfPresent(UUID.self, forKey: .kind_id)
        if present.contains("kind_id") {
            if present.contains("document_type_id"), typeID != kindID { throw DMSError.invalid("kind_id", "conflicting") }
            present.remove("kind_id"); present.insert("document_type_id")
        }
        document_type_id = kindID ?? typeID
        storage_path_id = try c.decodeIfPresent(UUID.self, forKey: .storage_path_id)
        folder_id = try c.decodeIfPresent(UUID.self, forKey: .folder_id)
        correspondent_id = try c.decodeIfPresent(UUID.self, forKey: .correspondent_id)
        tag_ids = try c.decodeIfPresent([UUID].self, forKey: .tag_ids)
        fields = try c.decodeIfPresent([String: DMSFieldValue?].self, forKey: .fields)
        amount = try c.decodeIfPresent(String.self, forKey: .amount)
        currency = try c.decodeIfPresent(String.self, forKey: .currency)
        due_date = try c.decodeIfPresent(String.self, forKey: .due_date)
        reference = try c.decodeIfPresent(String.self, forKey: .reference)
    }
}

struct DMSTrashBody: Content, Sendable { var reason: String? }

extension DMSError {
    /// `yyyy-MM-dd`, ein gültiger Kalendertag.
    static func date(_ s: String, _ field: String) throws -> String {
        guard s.range(of: "^[0-9]{4}-[0-9]{2}-[0-9]{2}$", options: .regularExpression) != nil else { throw invalid(field) }
        var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "UTC")!
        let p = s.split(separator: "-").compactMap { Int($0) }
        guard p.count == 3, let d = cal.date(from: DateComponents(year: p[0], month: p[1], day: p[2])),
              cal.dateComponents([.year, .month, .day], from: d) == DateComponents(year: p[0], month: p[1], day: p[2]) else { throw invalid(field) }
        return s
    }

    static func title(_ s: String?, _ field: String = "title") throws -> String {
        guard let t = s?.trimmingCharacters(in: .whitespacesAndNewlines).precomposedStringWithCanonicalMapping, !t.isEmpty else { throw invalid(field, "required") }
        guard t.count <= 300 else { throw invalid(field, "too_long") }
        return t
    }
}
