import AsyncHTTPClient
import Foundation
import NIOCore
import NIOPosix

/// One request to an address somebody entered (webhook endpoints, the operator's Todolino). The connection goes to an address that was just
/// checked (no second DNS lookup); redirects are not followed.
enum OutboundHTTP {
    /// `maxAnswer`: the answer is read up to this size and larger ones fail; `nil` ignores it.
    static func send(_ request: HTTPClientRequest, to target: WebhookTarget.Target, policy: NetworkTargetPolicy, resolver: NetworkTarget.Resolver,
                     maxAnswer: Int?) async throws -> (status: Int, body: ByteBuffer) {
        let addresses = try await WebhookTarget.addresses(target, policy: policy, resolver: resolver)
        var configuration = HTTPClient.Configuration(redirectConfiguration: .disallow)
        // A refused connection is reported at once, and an attempt ends before the whole request does:
        // otherwise both end together and nobody can tell whether the request arrived.
        configuration.timeout = .init(connect: .seconds(8), read: .seconds(10))
        configuration.connectionPool.retryConnectionEstablishment = false
        if NetworkTarget.parseLiteral(target.host) == nil, let first = addresses.first { configuration.dnsOverride = [target.host: first.text] }
        let client = HTTPClient(eventLoopGroupProvider: .singleton, configuration: configuration)
        var request = request
        request.url = target.url
        do {
            let response = try await client.execute(request, timeout: .seconds(10))
            var body = ByteBuffer()
            if let maxAnswer { body = try await response.body.collect(upTo: maxAnswer) } else { _ = try? await response.body.collect(upTo: 64 * 1024) }
            try await client.shutdown()
            return (Int(response.status.code), body)
        } catch {
            try? await client.shutdown()
            throw error
        }
    }

    /// Whether the request never reached the other side, so that nothing can have happened there.
    static func neverArrived(_ error: any Error) -> Bool {
        if error is NetworkTargetError || error is HubError || error is NIOConnectionError { return true }
        // With a plain IP address NIO passes on what the operating system said.
        if let error = error as? IOError { return error.errnoCode == ECONNREFUSED }
        guard let error = error as? HTTPClientError else { return false }
        return error == .connectTimeout || error == .getConnectionFromPoolTimeout
    }
}
