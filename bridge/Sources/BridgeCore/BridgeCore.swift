// WP-BR2: Kern der Scan-Bridge (docs/SCAN-BRIDGE.md Abschnitt 4).
import Foundation

/// SHA-256 (FIPS 180-4) ohne Fremdpaket: die Gerätekennung geht nur als Hash an den Hub, nie als Name, IP oder URL.
enum SHA256 {
    private static let k: [UInt32] = [
        0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5, 0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3,
        0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174, 0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
        0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967, 0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13,
        0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85, 0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
        0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3, 0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208,
        0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2
    ]

    static func hex(_ text: String) -> String {
        hash(Array(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    static func hash(_ message: [UInt8]) -> [UInt8] {
        var h: [UInt32] = [0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, 0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19]
        var data = message
        let bitLength = UInt64(message.count) * 8
        data.append(0x80)
        while data.count % 64 != 56 { data.append(0) }
        for i in (0..<8).reversed() { data.append(UInt8((bitLength >> (UInt64(i) * 8)) & 0xff)) }
        func rotr(_ x: UInt32, _ n: UInt32) -> UInt32 { (x >> n) | (x << (32 - n)) }
        var w = [UInt32](repeating: 0, count: 64)
        for chunk in stride(from: 0, to: data.count, by: 64) {
            for i in 0..<16 {
                let j = chunk + i * 4
                w[i] = UInt32(data[j]) << 24 | UInt32(data[j + 1]) << 16 | UInt32(data[j + 2]) << 8 | UInt32(data[j + 3])
            }
            for i in 16..<64 {
                let s0 = rotr(w[i - 15], 7) ^ rotr(w[i - 15], 18) ^ (w[i - 15] >> 3)
                let s1 = rotr(w[i - 2], 17) ^ rotr(w[i - 2], 19) ^ (w[i - 2] >> 10)
                w[i] = w[i - 16] &+ s0 &+ w[i - 7] &+ s1
            }
            var a = h[0], b = h[1], c = h[2], d = h[3], e = h[4], f = h[5], g = h[6], hh = h[7]
            for i in 0..<64 {
                let s1 = rotr(e, 6) ^ rotr(e, 11) ^ rotr(e, 25)
                let ch = (e & f) ^ (~e & g)
                let t1 = hh &+ s1 &+ ch &+ k[i] &+ w[i]
                let s0 = rotr(a, 2) ^ rotr(a, 13) ^ rotr(a, 22)
                let maj = (a & b) ^ (a & c) ^ (b & c)
                let t2 = s0 &+ maj
                hh = g; g = f; f = e; e = d &+ t1; d = c; c = b; b = a; a = t1 &+ t2
            }
            h[0] &+= a; h[1] &+= b; h[2] &+= c; h[3] &+= d; h[4] &+= e; h[5] &+= f; h[6] &+= g; h[7] &+= hh
        }
        return h.flatMap { v in (0..<4).map { UInt8((v >> (24 - UInt32($0) * 8)) & 0xff) } }
    }
}

/// Konfiguration nur über die Umgebung (docs/SCAN-BRIDGE.md Abschnitt 4; Variablen in docs/SCAN-BRIDGE.md Abschnitt „Betrieb der Bridge“).
public struct BridgeConfig: Sendable {
    public var hubURL: URL
    public var tenantID: UUID
    public var token: String
    public var name = "Scan-Bridge"
    public var version = bridgeVersion
    public var pollSeconds = 3.0
    public var idlePollSeconds = 15.0
    public var heartbeatSeconds = 15.0
    public var deviceRefreshSeconds = 300.0
    public var maxPages = 100
    public var maxUploadBytes: Int64 = 100 * 1024 * 1024
    public var scanTimeoutSeconds = 300.0
    public var pageWaitSeconds = 600.0
    public var spoolMaxAgeSeconds = 86_400.0
    public var spoolDir: URL
    public var workDir: URL

    public init(hubURL: URL, tenantID: UUID, token: String, spoolDir: URL, workDir: URL) {
        self.hubURL = hubURL
        self.tenantID = tenantID
        self.token = token
        self.spoolDir = spoolDir
        self.workDir = workDir
    }

    /// Basis aller Bridge-Aufrufe: `<HUB_URL>/api/v1/tenants/<tenant>/dms`.
    public var apiBase: URL {
        var base = hubURL.absoluteString
        while base.hasSuffix("/") { base.removeLast() }
        return URL(string: "\(base)/api/v1/tenants/\(tenantID.uuidString.lowercased())/dms")!
    }

    public static func fromEnvironment(_ env: [String: String]) throws -> BridgeConfig {
        func fail(_ message: String) -> ConfigError { ConfigError(message: message) }
        guard let raw = env["HUB_URL"], let url = URL(string: raw), let scheme = url.scheme?.lowercased(), url.host != nil else {
            throw fail("HUB_URL fehlt oder ist keine URL")
        }
        let allowHTTP = ["1", "true", "yes"].contains(env["BRIDGE_ALLOW_HTTP"]?.lowercased() ?? "")
        guard scheme == "https" || (scheme == "http" && allowHTTP) else {
            throw fail("HUB_URL muss https verwenden (http nur mit BRIDGE_ALLOW_HTTP=true für lokale Tests)")
        }
        guard let tenant = env["HUB_TENANT_ID"].flatMap(UUID.init(uuidString:)) else { throw fail("HUB_TENANT_ID fehlt oder ist keine UUID") }
        guard let tokenFile = env["HUB_TOKEN_FILE"], let tokenText = try? String(contentsOfFile: tokenFile, encoding: .utf8) else {
            throw fail("HUB_TOKEN_FILE fehlt oder ist nicht lesbar")
        }
        let token = tokenText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else { throw fail("HUB_TOKEN_FILE ist leer") }
        let tmp = env["TMPDIR"].map { URL(fileURLWithPath: $0) } ?? URL(fileURLWithPath: "/tmp")
        var config = BridgeConfig(hubURL: url, tenantID: tenant, token: token,
                                  spoolDir: URL(fileURLWithPath: env["BRIDGE_SPOOL_DIR"] ?? "/var/lib/lab-hub-bridge/spool"),
                                  workDir: tmp.appendingPathComponent("lab-hub-bridge"))
        if let name = env["BRIDGE_NAME"]?.trimmingCharacters(in: .whitespaces), !name.isEmpty { config.name = String(name.prefix(100)) }
        func number(_ key: String, _ range: ClosedRange<Double>) throws -> Double? {
            guard let text = env[key] else { return nil }
            guard let value = Double(text), range.contains(value) else { throw fail("\(key) muss zwischen \(range.lowerBound) und \(range.upperBound) liegen") }
            return value
        }
        if let v = try number("BRIDGE_POLL_SECONDS", 1...60) { config.pollSeconds = v; config.idlePollSeconds = max(v, config.idlePollSeconds) }
        if let v = try number("BRIDGE_MAX_PAGES", 1...500) { config.maxPages = Int(v) }
        if let v = try number("BRIDGE_MAX_UPLOAD_BYTES", 1_024...10_737_418_240) { config.maxUploadBytes = Int64(v) }
        if let v = try number("BRIDGE_SCAN_TIMEOUT_SECONDS", 10...3_600) { config.scanTimeoutSeconds = v }
        if let v = try number("BRIDGE_PAGE_WAIT_SECONDS", 10...3_600) { config.pageWaitSeconds = v }
        return config
    }
}

public struct ConfigError: Error, CustomStringConvertible {
    public let message: String
    public var description: String { message }
}

public let bridgeVersion = "0.1.0"

// MARK: - Schnittstelle zum Hub (contracts/openapi.yaml, WP-BR1)

public struct ScanParams: Codable, Sendable, Equatable {
    public var source: String
    public var resolution: Int
    public var color: String
    public var format: String
    public var title: String?
    public var documentTypeID: UUID?
    public var archive: Bool

    public init(source: String, resolution: Int, color: String, format: String, title: String? = nil, documentTypeID: UUID? = nil, archive: Bool) {
        self.source = source
        self.resolution = resolution
        self.color = color
        self.format = format
        self.title = title
        self.documentTypeID = documentTypeID
        self.archive = archive
    }

    enum CodingKeys: String, CodingKey {
        case source, resolution, color, format, title, archive
        case documentTypeID = "document_type_id"
    }
}

public struct Capabilities: Codable, Sendable, Equatable {
    public var sources: [String]
    public var resolutions: [Int]
    public var colorModes: [String]
    public var formats: [String]

    enum CodingKeys: String, CodingKey {
        case sources, resolutions, formats
        case colorModes = "color_modes"
    }
}

public struct DeviceRegistration: Encodable, Sendable {
    public let key: String
    public let name: String
    public let capabilities: Capabilities
}

public struct ClaimedJob: Decodable, Sendable {
    public let id: UUID
    public let deviceKey: String
    public let params: ScanParams
    public let leaseSeconds: Int

    public init(id: UUID, deviceKey: String, params: ScanParams, leaseSeconds: Int) {
        self.id = id
        self.deviceKey = deviceKey
        self.params = params
        self.leaseSeconds = leaseSeconds
    }

    enum CodingKeys: String, CodingKey {
        case id, params
        case deviceKey = "device_key"
        case leaseSeconds = "lease_seconds"
    }
}

public struct JobReport: Encodable, Sendable {
    public var state: String?
    public var pages: Int?
    public var errorCode: String?
    public var documentID: UUID?

    public init(state: String? = nil, pages: Int? = nil, errorCode: String? = nil, documentID: UUID? = nil) {
        self.state = state
        self.pages = pages
        self.errorCode = errorCode
        self.documentID = documentID
    }

    enum CodingKeys: String, CodingKey {
        case state, pages
        case errorCode = "error_code"
        case documentID = "document_id"
    }
}

public struct ReportResult: Decodable, Sendable {
    public let state: String
    public let pages: Int
    public let commands: [String]

    public init(state: String, pages: Int, commands: [String]) {
        self.state = state
        self.pages = pages
        self.commands = commands
    }
}

public enum HubFailure: Error, Equatable {
    /// Netz, Zeitüberschreitung, 5xx, 408, 429: später erneut versuchen.
    case transient(String)
    /// Der Hub lehnt endgültig ab (4xx): nicht wiederholen.
    case rejected(status: Int, code: String)
}

public protocol HubAPI: Sendable {
    func register(name: String, version: String, devices: [DeviceRegistration]) async throws
    func claim() async throws -> ClaimedJob?
    func report(job: UUID, _ report: JobReport) async throws -> ReportResult
    /// Ergebnis über die vorhandene Scan-API `POST dms/share` mit `Idempotency-Key: scan-<job>`; liefert die Dokument-ID.
    func upload(job: UUID, file: URL, filename: String, params: ScanParams) async throws -> UUID
}
