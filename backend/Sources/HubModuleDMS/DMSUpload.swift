import Vapor
import Foundation
import Crypto
import NIOCore
import SQLKit
import Fluent
import HubCore

// WP-D2: Upload-Pfad. Der Request-Body wird gestreamt (kein Vollpuffern), der Typ per Magic Bytes bestimmt (nicht per Endung oder Content-Type),
// das Größenlimit während des Streams durchgesetzt, der SHA-256 inkrementell vom ObjectStore berechnet. F-18: Upload immer über das Backend.

/// Erlaubte Dateitypen (Erkennung am Dateianfang). Weitere Typen (Office, ZIP-Container) folgen mit den jeweiligen WPs.
enum DMSFileKind: String, Sendable {
    case pdf, png, jpeg, tiff, webp
    /// WP-D7: nur aus dem Mail-Ingest (die Erkennung am Dateianfang liefert diese Arten nie): die Mail selbst (.eml) und ihr HTML-Teil als Derivat.
    case eml, html
    /// Card 72A50AE1: XML. The beginning only says "maybe": it is taken only after `EInvoiceReader` has read it as an invoice.
    case xml

    var mime: String {
        switch self {
        case .pdf: "application/pdf"
        case .png: "image/png"
        case .jpeg: "image/jpeg"
        case .tiff: "image/tiff"
        case .webp: "image/webp"
        case .eml: "message/rfc822"
        case .html: "text/html"
        case .xml: DMSEInvoice.mime
        }
    }
    var fileExtension: String { self == .jpeg ? "jpg" : rawValue }

    /// Mindestens so viele Bytes werden zur Erkennung gelesen (kürzere Dateien werden vollständig geprüft).
    static let sniffLength = 12

    static func sniff(_ b: [UInt8]) -> DMSFileKind? {
        func starts(_ p: [UInt8], at o: Int = 0) -> Bool { b.count >= o + p.count && Array(b[o..<(o + p.count)]) == p }
        if starts([0x25, 0x50, 0x44, 0x46, 0x2D]) { return .pdf }                                  // %PDF-
        if starts([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) { return .png }
        if starts([0xFF, 0xD8, 0xFF]) { return .jpeg }
        if starts([0x49, 0x49, 0x2A, 0x00]) || starts([0x4D, 0x4D, 0x00, 0x2A]) { return .tiff }
        if starts([0x52, 0x49, 0x46, 0x46]) && starts([0x57, 0x45, 0x42, 0x50], at: 8) { return .webp }  // RIFF....WEBP
        if looksLikeXML(b) { return .xml }
        return nil
    }

    /// `<` after an optional byte order mark (UTF-8, UTF-16) and white space.
    private static func looksLikeXML(_ b: [UInt8]) -> Bool {
        var rest = b[...]
        if rest.starts(with: [0xEF, 0xBB, 0xBF]) { rest = rest.dropFirst(3) }
        else if rest.starts(with: [0xFF, 0xFE]) || rest.starts(with: [0xFE, 0xFF]) { rest = rest.dropFirst(2) }
        return rest.first { ![0x00, 0x09, 0x0A, 0x0D, 0x20].contains($0) } == 0x3C
    }
}

/// Parameter des Uploads (Query). Alles wird vor dem Lesen des Bodys geprüft.
struct DMSUploadParams: Sendable {
    let originalName: String?
    let title: String
    let docDate: String?
    let typeID: UUID?
    let archive: Bool
    let folderID: UUID?

    init(_ req: Request) throws {
        let name: String? = req.query["filename"]
        var cleaned: String?
        if let name, !name.isEmpty {
            // nur der Dateiname, keine Pfade oder Steuerzeichen
            let base = name.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init) ?? ""
            let c = String(base.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }).trimmingCharacters(in: .whitespaces)
            guard !c.isEmpty, c.count <= 255 else { throw DMSError.invalid("filename") }
            cleaned = c.precomposedStringWithCanonicalMapping
        }
        originalName = cleaned
        let explicit: String? = req.query["title"]
        if let explicit { title = try DMSError.title(explicit) } else {
            let stem = cleaned.map { ($0 as NSString).deletingPathExtension } ?? ""
            title = stem.trimmingCharacters(in: .whitespaces).isEmpty ? "Dokument" : String(stem.prefix(300))
        }
        if let d: String = req.query["doc_date"] { docDate = try DMSError.date(d, "doc_date") } else { docDate = nil }
        if let t: String = req.query["document_type_id"] {
            guard let id = UUID(uuidString: t) else { throw DMSError.invalid("document_type_id") }
            typeID = id
        } else { typeID = nil }
        if let f: String = req.query["folder_id"] {
            guard let id = UUID(uuidString: f) else { throw DMSError.invalid("folder_id") }
            folderID = id
        } else { folderID = nil }
        let a: String? = req.query["archive"]
        switch a { case nil, "false": archive = false; case "true": archive = true; default: throw DMSError.invalid("archive") }
    }
}

/// Pull-basierter Eingangsstrom: erst die schon gelesenen Anfangs-Chunks, dann der Rest des Bodys; bricht beim Überschreiten des Limits ab.
private final class UploadSource: @unchecked Sendable {
    var iterator: Request.Body.AsyncIterator
    var head: [ByteBuffer]
    var received: Int64
    let limit: Int64
    init(iterator: Request.Body.AsyncIterator, head: [ByteBuffer], received: Int64, limit: Int64) {
        self.iterator = iterator; self.head = head; self.received = received; self.limit = limit
    }
    func next() async throws -> ByteBuffer? {
        if !head.isEmpty { return head.removeFirst() }
        guard let chunk = try await iterator.next() else { return nil }
        received += Int64(chunk.readableBytes)
        if received > limit { throw HubError(.payloadTooLarge, "payload_too_large") }
        return chunk
    }
}

enum DMSUpload {
    /// Liest den Anfang, bestimmt den Typ und liefert den gesamten Body als Strom. Unbekannter Typ: 415, bevor etwas gespeichert wird.
    static func open(_ req: Request, limit: Int64) async throws -> (kind: DMSFileKind, stream: ByteStream) {
        if let length = req.headers.first(name: .contentLength).flatMap(Int64.init), length > limit { throw HubError(.payloadTooLarge, "payload_too_large") }
        var iterator = req.body.makeAsyncIterator()
        var head: [ByteBuffer] = [], sniffed: [UInt8] = [], received: Int64 = 0
        while sniffed.count < DMSFileKind.sniffLength, let chunk = try await iterator.next() {
            received += Int64(chunk.readableBytes)
            if received > limit { throw HubError(.payloadTooLarge, "payload_too_large") }
            sniffed.append(contentsOf: chunk.readableBytesView.prefix(DMSFileKind.sniffLength - sniffed.count))
            head.append(chunk)
        }
        guard let kind = DMSFileKind.sniff(sniffed) else { throw HubError(.unsupportedMediaType, "unsupported_media_type") }
        let source = UploadSource(iterator: iterator, head: head, received: received, limit: limit)
        return (kind, ByteStream(unfolding: { try await source.next() }))
    }

    /// Stabiler Hash der Anfrage für den Idempotency-Key: Inhalt (SHA-256) plus alle Parameter. Gleicher Key + anderer Inhalt/Parameter = 422.
    static func requestHash(sha256: String, params: DMSUploadParams) -> String {
        var h = SHA256()
        h.update(data: Data("dms-upload\n\(sha256)\n\(params.originalName ?? "")\n\(params.title)\n\(params.docDate ?? "")\n\(params.typeID?.uuidString ?? "")\n\(params.archive)".utf8))
        // Only when given: a retry of an upload from before this field keeps its key.
        if let folder = params.folderID { h.update(data: Data("\n\(folder.uuidString)".utf8)) }
        return h.finalize().hexString
    }

    // MARK: Blob-Lebenszyklus und Quota (WP-H6)

    /// Sperre je (Mandant, Hash): `create` hält sie bis zum Commit, das Verwerfen nimmt sie vor der Prüfung der `files`-Zeile.
    /// Zwei Schlüssel, immer in dieser Reihenfolge: der bisherige `dms-blob:` (Instanzen vor WP-R6c kennen nur ihn, Rolling Update) und die Sperre des Kerns,
    /// die auch andere Module nehmen (Beleg-PDF). Andere Module nehmen nur die Kern-Sperre, daher entsteht kein Sperrzyklus.
    static func lockBlob(tenant: UUID, sha256: String, on s: any SQLDatabase) async throws {
        try await s.raw("SELECT pg_advisory_xact_lock(hashtextextended(\(bind: "dms-blob:\(tenant.uuidString):\(sha256)"), 0))").run()
        try await FileRecordService.lockBlob(tenant: tenant, sha256: sha256, on: s)
    }

    static func usedBytes(tenant: UUID, on s: any SQLDatabase) async throws -> Int64 {
        try await s.raw("SELECT COALESCE(sum(size_bytes), 0)::bigint AS n FROM files WHERE tenant_id = \(bind: tenant)").first()?.decode(column: "n", as: Int64.self) ?? 0
    }

    /// Serialisiert die Quota-Prüfung je Mandant (Transaktionssperre) und lehnt ab, wenn `adding` das Limit überschreitet: 413 `storage_quota_exceeded`.
    static func enforceQuota(tenant: UUID, adding: Int64, limit: Int64, on s: any SQLDatabase) async throws {
        try await s.raw("SELECT pg_advisory_xact_lock(hashtextextended(\(bind: "dms-quota:\(tenant.uuidString)"), 0))").run()
        if try await usedBytes(tenant: tenant, on: s) + adding > limit { throw HubError(.payloadTooLarge, "storage_quota_exceeded") }
    }

    /// Löscht den Blob nur, wenn im Mandanten keine `files`-Zeile auf ihn zeigt (Zeilen entstehen nur zusammen mit dem Dokument, siehe `DMSDocuments.create`).
    /// Fehler beim Aufräumen sind nicht fatal (der ursprüngliche Fehler gilt); ein übrig gebliebener Blob ist nur Speicherverbrauch, kein Datenverlust.
    static func discardIfUnreferenced(_ key: ObjectKey, config: ObjectStoreConfig, db: any Database, logger: Logger) async {
        do {
            try await db.transaction { tx in
                let s = try sql(tx)
                try await lockBlob(tenant: key.tenantID, sha256: key.sha256, on: s)
                if try await s.raw("SELECT 1 AS x FROM files WHERE tenant_id = \(bind: key.tenantID) AND sha256 = \(bind: key.sha256)").first() == nil {
                    try await config.makeStore(db: s).delete(key)
                }
            }
        } catch {
            logger.warning("upload cleanup failed", metadata: ["error": .string(String(describing: type(of: error)))])
        }
    }

    /// Kompletter Upload: Strom speichern, Datei registrieren, Dokument idempotent anlegen. Antwort 201 mit dem Dokument.
    /// `shareToken`: Aufruf über die Share-/Scan-API (WP-D4). Der Idempotency-Key ist dort optional (Scanner kennen ihn nicht); ohne ihn gilt ein aus Inhalt
    /// und Parametern abgeleiteter Schlüssel: dieselbe Datei mit denselben Parametern erzeugt kein zweites Dokument, sondern liefert die Antwort des ersten.
    static func handle(_ req: Request, module: DMSModule, shareToken: UUID? = nil) async throws -> Response {
        let context = try req.requireTenant()
        let actor = try req.requireAuth().user.id
        let headerKey = req.headers.first(name: IdempotencyService.header)
        if shareToken == nil || headerKey != nil {
            guard let k = headerKey, !k.isEmpty, k.count <= 255 else { throw HubError(.badRequest, "idempotency_key_required") }
        }
        let params = try DMSUploadParams(req)
        let requestID = req.requestId
        let tenant = context.tenantID
        let limits = try await module.limits(req)
        return try await receive(req, module: module, limits: limits, key: headerKey, keyPrefix: "share:", requestHash: { requestHash(sha256: $0, params: params) }) { tx, kind, einvoice, stored, store, config in
            let doc = try await DMSDocuments.create(
                tenant: tenant, actor: actor, requestID: requestID,
                doc: .init(title: params.title, docDate: params.docDate, typeID: params.typeID, originalName: params.originalName, archive: params.archive,
                           kind: kind, stored: stored, backend: store.kind, quotaBytes: limits.quotaBytes,
                           verifyBlob: { s in try await config.makeStore(db: s).exists(stored.key) }, ocrPriority: limits.ocrEnabled ? DMSOCR.priorityManual : nil,
                           ingestSource: shareToken == nil ? .upload : .shareExt, originRef: shareToken.map { "api_token:\($0.uuidString.lowercased())" }, folderID: params.folderID, einvoice: einvoice), on: tx)
            return doc
        }
    }

    /// WP-AB3: abgeleitete Fassung (z. B. annotierte PDF) zu einem Dokument. Gleiche Eingangsprüfung, Quota und Idempotenz wie der Upload.
    static func handleDerivative(_ req: Request, module: DMSModule) async throws -> Response {
        let context = try req.requireTenant()
        let actor = try req.requireAuth().user.id
        let id = try dmsDocumentID(req)
        guard let key = req.headers.first(name: IdempotencyService.header), !key.isEmpty, key.count <= 255 else { throw HubError(.badRequest, "idempotency_key_required") }
        let name = try DMSUploadParams(req).originalName
        let requestID = req.requestId
        let tenant = context.tenantID
        let limits = try await module.limits(req)
        let hash: @Sendable (String) -> String = { sha in
            SHA256.hash(data: Data("dms-derivative\n\(id.uuidString)\n\(sha)\n\(name ?? "")".utf8)).hexString
        }
        return try await receive(req, module: module, limits: limits, key: key, keyPrefix: "", requestHash: hash) { tx, kind, _, stored, store, config in
            // An XML next to a document is read as the invoice embedded in it, so it must not come from outside.
            guard kind != .xml else { throw HubError(.unsupportedMediaType, "unsupported_media_type") }
            return try await DMSDocuments.addDerivative(id, tenant: tenant, actor: actor, requestID: requestID, name: name, kind: kind, stored: stored, backend: store.kind,
                                                 quotaBytes: limits.quotaBytes, verifyBlob: { s in try await config.makeStore(db: s).exists(stored.key) }, on: tx)
        }
    }

    /// Strom speichern, dann `write` idempotent in einer Transaktion; Antwort 201 mit dem Dokument. Ohne `key` gilt `keyPrefix` + Anfrage-Hash.
    private static func receive(_ req: Request, module: DMSModule, limits: DMSSourceLimits, key: String?, keyPrefix: String, requestHash: @escaping @Sendable (String) -> String,
                                write: @escaping @Sendable (any Database, DMSFileKind, EInvoice?, StoredObject, any ObjectStore, ObjectStoreConfig) async throws -> DMSDocumentOut) async throws -> Response {
        let tenant = try req.requireTenant().tenantID
        let config = try module.objectStore.get()
        let store = try config.makeStore(db: try sql(req.db))
        let s = try sql(req.db)
        let db = req.db
        // WP-H6: Quota schon vor dem Lesen des Bodys prüfen, wenn die Größe bekannt ist (Endprüfung unter Sperre in `DMSDocuments.create`).
        if let length = req.headers.first(name: .contentLength).flatMap(Int64.init) {
            let used = try await usedBytes(tenant: tenant, on: s)
            if used + length > limits.quotaBytes { throw HubError(.payloadTooLarge, "storage_quota_exceeded") }
        }
        var (kind, stream) = try await open(req, limit: limits.maxUploadBytes)
        var einvoice: EInvoice?
        if kind == .xml {
            // Read completely before anything is stored: only an invoice gets in.
            let data = try await DMSEInvoice.collect(stream)
            do { einvoice = try EInvoiceReader.read(data).invoice } catch { throw error.hubError }
            stream = DMSSourceIngest.stream(data)
        }
        let (fileKind, invoice) = (kind, einvoice)
        let stored = try await store.put(tenant: tenant, stream: stream, expectedSHA256: nil)
        let result: StoredResponse
        do {
            let hash = requestHash(stored.key.sha256)
            result = try await IdempotencyService(s).executeAtomic(tenant: tenant, key: key ?? keyPrefix + hash, requestHash: hash) { s in
                // `write` öffnet seine Transaktion auf derselben Verbindung (Fluent: verschachtelt = dieselbe), Dokument und `done` committen zusammen.
                guard let tx = s as? any Database else { throw Abort(.internalServerError) }
                let doc = try await write(tx, fileKind, invoice, stored, store, config)
                return StoredResponse(status: 201, body: String(decoding: try JSONEncoder().encode(doc), as: UTF8.self))
            }
        } catch {
            // WP-H6: Fehler oder Key-Konflikt nach dem Speichern: den Blob verwerfen, falls ihn keine `files`-Zeile referenziert (Dedup bleibt unberührt).
            await discardIfUnreferenced(stored.key, config: config, db: db, logger: req.logger)
            throw error
        }
        var headers = HTTPHeaders()
        headers.contentType = .json
        return Response(status: HTTPResponseStatus(statusCode: result.status), headers: headers, body: .init(string: result.body))
    }
}

// MARK: Auslieferung

enum DMSDownload {
    static let roles: Set<String> = ["original", "archive", "thumbnail", "derivative"]

    /// `Content-Disposition` mit ASCII-Rückfall und UTF-8-Namen (RFC 6266/5987). Der Name kommt aus dem Titel, nie aus dem Speicherschlüssel.
    static func disposition(_ inline: Bool, title: String, ext: String) -> String {
        var name = title.precomposedStringWithCanonicalMapping.unicodeScalars.map { s -> Character in
            (CharacterSet.controlCharacters.contains(s) || "/\\:*?\"<>|".unicodeScalars.contains(s)) ? "_" : Character(s)
        }.map(String.init).joined().trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        if name.isEmpty { name = "dokument" }
        name = String(name.prefix(120)) + "." + ext
        let ascii = String(name.unicodeScalars.map { $0.isASCII && $0 != "%" ? Character($0) : "_" })
        let encoded = name.addingPercentEncoding(withAllowedCharacters: CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.-_~")) ?? "dokument"
        return "\(inline ? "inline" : "attachment"); filename=\"\(ascii)\"; filename*=UTF-8''\(encoded)"
    }

    static func ext(for mime: String) -> String {
        switch mime { case "application/pdf": "pdf"; case "image/png": "png"; case "image/jpeg": "jpg"; case "image/tiff": "tiff"; case "image/webp": "webp"; case "application/zip": "zip"; case "message/rfc822": "eml"; case "text/html": "html"; case DMSEInvoice.mime: "xml"; default: "bin" }
    }

    static func headers(mime: String, disposition: String) -> HTTPHeaders {
        var headers = HTTPHeaders()
        headers.replaceOrAdd(name: .contentType, value: mime.hasPrefix("text/") ? mime + "; charset=utf-8" : mime)
        headers.replaceOrAdd(name: .contentDisposition, value: disposition)
        headers.replaceOrAdd(name: "X-Content-Type-Options", value: "nosniff")
        headers.replaceOrAdd(name: "Content-Security-Policy", value: "default-src 'none'; sandbox; frame-src 'none'; base-uri 'none'; form-action 'none'")
        headers.replaceOrAdd(name: .cacheControl, value: "private, no-store")
        return headers
    }

    static func response(file: DMSDocuments.StoredFile, tenant: UUID, store: any ObjectStore, inline: Bool) async throws -> Response {
        let key = try ObjectKey(tenantID: tenant, sha256: file.sha256)
        let stream: ByteStream
        do { stream = try await store.get(key) } catch ObjectStoreError.notFound { throw HubError(.notFound, "not_found") }
        // XML is never shown as such: a browser would run its style sheets.
        let headers = headers(mime: file.mime, disposition: disposition(inline && file.mime != DMSEInvoice.mime, title: file.title, ext: ext(for: file.mime)))
        let body = Response.Body(asyncStream: { writer in
            do {
                for try await chunk in stream { try await writer.writeBuffer(chunk) }
                try await writer.write(.end)
            } catch { try await writer.write(.error(error)) }
        }, count: Int(file.size))
        return Response(status: .ok, headers: headers, body: body)
    }
}
