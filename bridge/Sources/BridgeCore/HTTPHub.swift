import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Hub über HTTPS; nur ausgehende Verbindungen. Routen laut contracts/openapi.yaml (WP-BR1), Ergebnis über die vorhandene Scan-API `POST dms/share`.
public struct HTTPHub: HubAPI {
    let base: URL
    let token: String
    let session: URLSession

    public init(config: BridgeConfig) {
        base = config.apiBase
        token = config.token
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 60
        configuration.timeoutIntervalForResource = 600
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        session = URLSession(configuration: configuration)
    }

    private struct Registered: Decodable {}
    private struct Document: Decodable { let id: UUID }
    private struct Problem: Decodable { let code: String? }

    public func register(name: String, version: String, devices: [DeviceRegistration]) async throws {
        struct Body: Encodable { let name: String; let version: String; let devices: [DeviceRegistration] }
        _ = try await send("PUT", base.appendingPathComponent("scan/bridge"), json: Body(name: name, version: version, devices: devices))
    }

    public func claim() async throws -> ClaimedJob? {
        let (status, data) = try await send("POST", base.appendingPathComponent("scan/bridge/claim"), body: nil)
        if status == 204 { return nil }
        return try decode(ClaimedJob.self, data)
    }

    public func report(job: UUID, _ report: JobReport) async throws -> ReportResult {
        let (_, data) = try await send("PUT", base.appendingPathComponent("scan/bridge/jobs/\(job.uuidString.lowercased())"), json: report)
        return try decode(ReportResult.self, data)
    }

    public func upload(job: UUID, file: URL, filename: String, params: ScanParams) async throws -> UUID {
        let body = try Data(contentsOf: file)
        let (_, data) = try await send("POST", Self.uploadURL(base: base, filename: filename, params: params), body: body,
                                       headers: ["Content-Type": "application/pdf", "Idempotency-Key": "scan-\(job.uuidString.lowercased())"])
        return try decode(Document.self, data).id
    }

    /// Query der Scan-API; Werte streng kodiert (ein `+` im Titel bliebe sonst ein Leerzeichen).
    static func uploadURL(base: URL, filename: String, params: ScanParams) -> URL {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        func encode(_ value: String) -> String { value.addingPercentEncoding(withAllowedCharacters: allowed) ?? "" }
        var query = ["filename=\(encode(filename))"]
        if let title = params.title { query.append("title=\(encode(title))") }
        if let type = params.documentTypeID { query.append("document_type_id=\(type.uuidString.lowercased())") }
        if params.archive { query.append("archive=true") }
        return URL(string: base.appendingPathComponent("share").absoluteString + "?" + query.joined(separator: "&"))!
    }

    private func send<T: Encodable>(_ method: String, _ url: URL, json: T) async throws -> (Int, Data) {
        try await send(method, url, body: try JSONEncoder().encode(json), headers: ["Content-Type": "application/json"])
    }

    private func send(_ method: String, _ url: URL, body: Data?, headers: [String: String] = [:]) async throws -> (Int, Data) {
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.httpBody = body
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("lab-hub-bridge/\(bridgeVersion)", forHTTPHeaderField: "User-Agent")
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await perform(request)
        } catch {
            throw HubFailure.transient("network")
        }
        guard let status = (response as? HTTPURLResponse)?.statusCode else { throw HubFailure.transient("network") }
        if (200..<300).contains(status) { return (status, data) }
        if status >= 500 || status == 408 || status == 429 { throw HubFailure.transient("http_\(status)") }
        let code = (try? JSONDecoder().decode(Problem.self, from: data))?.code ?? "http_\(status)"
        throw HubFailure.rejected(status: status, code: code)
    }

    private func perform(_ request: URLRequest) async throws -> (Data, URLResponse) {
        try await withCheckedThrowingContinuation { continuation in
            session.dataTask(with: request) { data, response, error in
                if let error { continuation.resume(throwing: error) } else if let response { continuation.resume(returning: (data ?? Data(), response)) } else {
                    continuation.resume(throwing: URLError(.badServerResponse))
                }
            }.resume()
        }
    }

    private func decode<T: Decodable>(_ type: T.Type, _ data: Data) throws -> T {
        do { return try JSONDecoder().decode(type, from: data) } catch { throw HubFailure.transient("bad_response") }
    }
}
