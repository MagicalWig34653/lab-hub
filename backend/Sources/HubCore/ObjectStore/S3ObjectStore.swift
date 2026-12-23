import Foundation
import AsyncHTTPClient
import Crypto
import NIOCore
import NIOHTTP1
import SQLKit

/// Access to an S3-compatible server (`OBJECT_STORE=s3`). The server is run by the operator, never part of the stack.
public struct S3Config: Sendable, Equatable {
    /// `http(s)://host[:port]`, no path; the bucket is addressed in the path (path style).
    public var endpoint: String
    public var region: String
    public var bucket: String
    public var accessKey: String
    public var secretKey: String

    public init(endpoint: String, region: String = "us-east-1", bucket: String, accessKey: String, secretKey: String) {
        self.endpoint = endpoint; self.region = region; self.bucket = bucket; self.accessKey = accessKey; self.secretKey = secretKey
    }

    /// Scheme and `host[:port]` as the HTTP client sends it (default ports omitted; this is what gets signed).
    var origin: (scheme: String, host: String)? {
        guard let c = URLComponents(string: endpoint), let scheme = c.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = c.host, !host.isEmpty, c.user == nil, c.password == nil, c.query == nil, c.fragment == nil,
              c.path.isEmpty || c.path == "/" else { return nil }
        let port = c.port.flatMap { $0 == (scheme == "https" ? 443 : 80) ? nil : ":\($0)" } ?? ""
        return (scheme, host + port)
    }

    /// Names the missing or unusable variable, never its value.
    func validate() throws {
        for (name, value) in [("S3_ENDPOINT", endpoint), ("S3_BUCKET", bucket), ("S3_ACCESS_KEY", accessKey), ("S3_SECRET_KEY", secretKey)] where value.isEmpty {
            throw ConfigError(description: "OBJECT_STORE=s3 braucht \(name)")
        }
        guard origin != nil else { throw ConfigError(description: "S3_ENDPOINT muss http(s)://name[:port] ohne Pfad sein") }
        guard bucket.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == ".") }) else { throw ConfigError(description: "S3_BUCKET ungültig") }
    }
}

/// S3 backend over the plain S3 API (SigV4, path style). Objects up to one part are sent in one `PUT`; larger ones go as a multipart upload to
/// `<tenant>/.staging/<uuid>` (the hash, and with it the key, is only known at the end) and are then copied server side (limit of that copy: 5 GiB).
/// Nothing is written to the local disk, at most one part is held in memory.
public struct S3ObjectStore: ObjectStore {
    public let kind = ObjectStoreKind.s3
    let config: S3Config
    static let partSize = 8 << 20

    public init(_ config: S3Config) { self.config = config }

    /// A server that cannot be reached fails after a few seconds instead of being retried until the request deadline.
    private static let client: HTTPClient = {
        var configuration = HTTPClient.Configuration.singletonConfiguration
        configuration.timeout.connect = .seconds(5)
        configuration.connectionPool.retryConnectionEstablishment = false
        return HTTPClient(eventLoopGroupProvider: .singleton, configuration: configuration)
    }()
    /// For requests without a payload worth waiting for.
    static let probeTimeout = TimeAmount.seconds(10)

    /// Lists, writes and deletes below `.check/` (no tenant prefix): proves address, bucket, keys and rights without touching documents.
    func check() async throws {
        _ = try await request(.GET, nil, query: [("list-type", "2"), ("prefix", ".check/"), ("max-keys", "1")], timeout: Self.probeTimeout).expect(200)
        let key = ".check/\(UUID().uuidString.lowercased())"
        _ = try await request(.PUT, key, body: ByteBuffer(string: "lab-hub"), timeout: Self.probeTimeout).expect(200)
        _ = try await request(.DELETE, key, timeout: Self.probeTimeout).expect(200, 204)
    }

    // MARK: ObjectStore

    public func put(tenant: UUID, stream: ByteStream, expectedSHA256: String?) async throws -> StoredObject {
        let expected = try normalizedExpectedHash(expectedSHA256)
        let staging = "\(tenant.uuidString.lowercased())/.staging/\(UUID().uuidString.lowercased())"
        var hasher = StreamHasher()
        var pending = ByteBuffer()
        var uploadID: String?
        var etags: [String] = []
        do {
            for try await chunk in stream {
                hasher.update(chunk)
                var c = chunk
                pending.writeBuffer(&c)
                while pending.readableBytes > Self.partSize {
                    if uploadID == nil { uploadID = try await startUpload(staging) }
                    etags.append(try await uploadPart(staging, uploadID!, etags.count + 1, pending.readSlice(length: Self.partSize)!))
                }
                pending.discardReadBytes()
            }
            if let id = uploadID { etags.append(try await uploadPart(staging, id, etags.count + 1, pending)) }
            let size = hasher.size
            let hash = hasher.finish()
            if let expected, expected != hash { throw ObjectStoreError.hashMismatch }
            let key = try ObjectKey(tenantID: tenant, sha256: hash)
            // Identical bytes are written again on purpose: that renews `Last-Modified`, the grace period of the orphan sweep.
            let existed = try await head(key.path) != nil
            if let id = uploadID {
                try await completeUpload(staging, id, etags)
                uploadID = nil
                try await copy(from: staging, to: key.path)
                try? await remove(staging)   // a leftover is removed by the orphan sweep
            } else {
                _ = try await request(.PUT, key.path, body: pending).expect(200)
            }
            return StoredObject(key: key, size: size, deduplicated: existed)
        } catch {
            if let id = uploadID { _ = try? await request(.DELETE, staging, query: [("uploadId", id)]) }
            throw error
        }
    }

    public func get(_ key: ObjectKey) async throws -> ByteStream {
        let response = try await request(.GET, key.path, timeout: .hours(1))
        if response.status == .notFound { throw ObjectStoreError.notFound }
        let body = try await response.expect(200).body
        let iterator = UnsafeSendableBox(body.makeAsyncIterator())
        return ByteStream(unfolding: {
            do { return try await iterator.value.next() } catch { throw ObjectStoreError.io("s3 read") }
        })
    }

    public func exists(_ key: ObjectKey) async throws -> Bool { try await head(key.path) != nil }

    public func delete(_ key: ObjectKey) async throws { try await remove(key.path) }

    // MARK: S3 operations

    struct Entry: Sendable { let key: String; let modified: Date }

    /// All objects below `prefix` (ListObjectsV2, every page).
    func list(prefix: String) async throws -> [Entry] {
        var out: [Entry] = []
        var token: String?
        repeat {
            var query = [("list-type", "2"), ("prefix", prefix)]
            if let token { query.append(("continuation-token", token)) }
            let xml = try await request(.GET, nil, query: query).expect(200).text()
            for block in Self.elements("Contents", in: xml) {
                guard let key = Self.elements("Key", in: block).first, let raw = Self.elements("LastModified", in: block).first,
                      let date = (try? Date(raw, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true))) ?? (try? Date(raw, strategy: .iso8601))
                else { throw ObjectStoreError.io("s3 list") }
                out.append(Entry(key: key, modified: date))
            }
            token = Self.elements("IsTruncated", in: xml).first == "true" ? Self.elements("NextContinuationToken", in: xml).first : nil
        } while token != nil
        return out
    }

    /// `Last-Modified` of an object, `nil` if there is none.
    func head(_ key: String) async throws -> Date? {
        let response = try await request(.HEAD, key, timeout: Self.probeTimeout)
        if response.status == .notFound { return nil }
        let ok = try await response.expect(200)
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX"); format.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        guard let raw = ok.headers.first(name: "last-modified"), let date = format.date(from: raw) else { throw ObjectStoreError.io("s3 head") }
        return date
    }

    func remove(_ key: String) async throws {
        let response = try await request(.DELETE, key)
        if response.status != .notFound { _ = try await response.expect(200, 204) }
    }

    private func startUpload(_ key: String) async throws -> String {
        let xml = try await request(.POST, key, query: [("uploads", "")]).expect(200).text()
        guard let id = Self.elements("UploadId", in: xml).first else { throw ObjectStoreError.io("s3 multipart") }
        return id
    }

    private func uploadPart(_ key: String, _ id: String, _ number: Int, _ data: ByteBuffer) async throws -> String {
        let response = try await request(.PUT, key, query: [("partNumber", "\(number)"), ("uploadId", id)], body: data).expect(200)
        guard let etag = response.headers.first(name: "etag") else { throw ObjectStoreError.io("s3 part") }
        return etag
    }

    private func completeUpload(_ key: String, _ id: String, _ etags: [String]) async throws {
        let parts = etags.enumerated().map { "<Part><PartNumber>\($0.offset + 1)</PartNumber><ETag>\($0.element)</ETag></Part>" }.joined()
        let xml = try await request(.POST, key, query: [("uploadId", id)], body: ByteBuffer(string: "<CompleteMultipartUpload>\(parts)</CompleteMultipartUpload>"),
                                    timeout: .minutes(30)).expect(200).text()
        // S3 may report a failure inside a 200 answer
        guard !xml.contains("<Error>") else { throw ObjectStoreError.io("s3 complete") }
    }

    private func copy(from: String, to: String) async throws {
        let xml = try await request(.PUT, to, headers: [("x-amz-copy-source", "/\(config.bucket)/\(Self.encode(from, keepSlash: true))")],
                                    timeout: .minutes(30)).expect(200).text()
        guard !xml.contains("<Error>") else { throw ObjectStoreError.io("s3 copy") }
    }

    /// Copies one local file to `key` (backup target, card 2EB68EE8); larger than one part as multipart, at most one part in memory.
    func upload(file: URL, to key: String) async throws {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        func part() throws -> ByteBuffer { ByteBuffer(data: try handle.read(upToCount: Self.partSize) ?? Data()) }
        var pending = try part()
        var next = try part()
        if next.readableBytes == 0 {
            _ = try await request(.PUT, key, body: pending, timeout: .hours(1)).expect(200)
            return
        }
        let id = try await startUpload(key)
        do {
            var etags: [String] = []
            while pending.readableBytes > 0 {
                etags.append(try await uploadPart(key, id, etags.count + 1, pending))
                pending = next
                next = try part()
            }
            try await completeUpload(key, id, etags)
        } catch {
            _ = try? await request(.DELETE, key, query: [("uploadId", id)])
            throw error
        }
    }

    // MARK: HTTP and SigV4

    struct Response {
        let status: HTTPResponseStatus
        let headers: HTTPHeaders
        let body: HTTPClientResponse.Body

        /// The error carries status and S3 error code (never the message: it can quote keys).
        func expect(_ codes: UInt...) async throws -> Response {
            guard codes.contains(status.code) else {
                let xml = (try? await body.collect(upTo: 64 << 10)).map { String(buffer: $0) } ?? ""
                let code = S3ObjectStore.elements("Code", in: xml).first.map { String($0.filter { $0.isASCII && $0.isLetter }.prefix(60)) }
                throw ObjectStoreError.io("s3 status \(status.code)" + (code.map { " \($0)" } ?? ""))
            }
            return self
        }
        func text() async throws -> String { String(buffer: try await body.collect(upTo: 16 << 20)) }
    }

    /// `key == nil` addresses the bucket itself.
    func request(_ method: HTTPMethod, _ key: String?, query: [(String, String)] = [], headers extra: [(String, String)] = [],
                         body: ByteBuffer? = nil, timeout: TimeAmount = .minutes(5)) async throws -> Response {
        guard let origin = config.origin else { throw ObjectStoreError.io("s3 endpoint") }
        let path = "/" + config.bucket + (key.map { "/" + Self.encode($0, keepSlash: true) } ?? "")
        let queryString = query.map { (Self.encode($0.0), Self.encode($0.1)) }.sorted { $0.0 < $1.0 }.map { "\($0.0)=\($0.1)" }.joined(separator: "&")

        let now = Self.timestamp(Date())
        let day = String(now.prefix(8))
        let payload = (body.map { SHA256.hash(data: Data($0.readableBytesView)) } ?? SHA256.hash(data: Data())).hexString
        let signed = ([("host", origin.host), ("x-amz-content-sha256", payload), ("x-amz-date", now)] + extra).sorted { $0.0 < $1.0 }
        let names = signed.map(\.0).joined(separator: ";")
        let canonical = [method.rawValue, path, queryString, signed.map { "\($0.0):\($0.1)\n" }.joined(), names, payload].joined(separator: "\n")
        let scope = "\(day)/\(config.region)/s3/aws4_request"
        let toSign = ["AWS4-HMAC-SHA256", now, scope, SHA256.hash(data: Data(canonical.utf8)).hexString].joined(separator: "\n")
        var signingKey = SymmetricKey(data: Data("AWS4\(config.secretKey)".utf8))
        for part in [day, config.region, "s3", "aws4_request"] {
            signingKey = SymmetricKey(data: Data(HMAC<SHA256>.authenticationCode(for: Data(part.utf8), using: signingKey)))
        }
        let signature = HMAC<SHA256>.authenticationCode(for: Data(toSign.utf8), using: signingKey).hexString

        var request = HTTPClientRequest(url: "\(origin.scheme)://\(origin.host)\(path)" + (queryString.isEmpty ? "" : "?" + queryString))
        request.method = method
        for (name, value) in signed where name != "host" { request.headers.add(name: name, value: value) }
        request.headers.add(name: "authorization", value: "AWS4-HMAC-SHA256 Credential=\(config.accessKey)/\(scope), SignedHeaders=\(names), Signature=\(signature)")
        if let body { request.body = .bytes(body) }
        do {
            let response = try await Self.client.execute(request, timeout: timeout)
            return Response(status: response.status, headers: response.headers, body: response.body)
        } catch {
            throw ObjectStoreError.io("s3 unreachable (\(type(of: error)))")
        }
    }

    /// URI encoding as SigV4 wants it: everything except unreserved characters.
    static func encode(_ s: String, keepSlash: Bool = false) -> String {
        var allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        if keepSlash { allowed.insert("/") }
        return s.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
    }


    private static func timestamp(_ date: Date) -> String {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX"); format.timeZone = TimeZone(identifier: "UTC"); format.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        return format.string(from: date)
    }

    /// Contents of every `<name>…</name>` element (S3 answers only, no attributes, no nesting of the same name).
    static func elements(_ name: String, in xml: String) -> [String] {
        xml.components(separatedBy: "<\(name)>").dropFirst().compactMap { part in
            guard let end = part.range(of: "</\(name)>") else { return nil }
            return String(part[..<end.lowerBound]).replacingOccurrences(of: "&quot;", with: "\"").replacingOccurrences(of: "&lt;", with: "<")
                .replacingOccurrences(of: "&gt;", with: ">").replacingOccurrences(of: "&amp;", with: "&")
        }
    }
}

extension S3ObjectStore: OrphanSweepableStore {
    package func unreferencedObjects(tenant: UUID, graceSeconds: Int, on db: any SQLDatabase) async throws -> UnreferencedObjects {
        let cutoff = try await databaseNow(db).addingTimeInterval(-Double(graceSeconds))
        let referenced = Set(try await db.raw("SELECT sha256 FROM files WHERE tenant_id = \(bind: tenant)").all().map { try $0.decode(column: "sha256", as: String.self) })
        var out = UnreferencedObjects(stale: [], young: 0)
        for entry in try await list(prefix: tenant.uuidString.lowercased() + "/") {
            let name = String(entry.key.split(separator: "/").last ?? "")
            guard ObjectKey.isValidHash(name), try ObjectKey(tenantID: tenant, sha256: name).path == entry.key, !referenced.contains(name) else { continue }
            if entry.modified < cutoff { out.stale.append(name) } else { out.young += 1 }
        }
        out.stale.sort()
        return out
    }

    /// The caller holds the blob lock; a `files` row is only written under it, after it saw the object exist.
    package func deleteIfStale(_ key: ObjectKey, graceSeconds: Int, on db: any SQLDatabase) async throws -> Bool {
        let cutoff = try await databaseNow(db).addingTimeInterval(-Double(graceSeconds))
        guard let modified = try await head(key.path), modified < cutoff else { return false }
        try await remove(key.path)
        return true
    }

    /// Leftovers of a `put` that died between completing and copying. Unfinished multipart uploads are the server's lifecycle rule (guide).
    package func sweepStaging(tenant: UUID, graceSeconds: Int, on db: any SQLDatabase) async throws -> Int {
        let cutoff = try await databaseNow(db).addingTimeInterval(-Double(graceSeconds))
        var removed = 0
        for entry in try await list(prefix: tenant.uuidString.lowercased() + "/.staging/") where entry.modified < cutoff {
            try await remove(entry.key)
            removed += 1
        }
        return removed
    }
}

private func databaseNow(_ db: any SQLDatabase) async throws -> Date {
    guard let row = try await db.raw("SELECT extract(epoch FROM now())::float8 AS t").first() else { throw ObjectStoreError.io("database time") }
    return Date(timeIntervalSince1970: try row.decode(column: "t", as: Double.self))
}
