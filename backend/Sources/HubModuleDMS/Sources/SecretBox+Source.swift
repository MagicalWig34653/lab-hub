import Foundation
import HubCore

/// WP-D4: source credentials are bound to tenant and source, so a copied row cannot move to another source.
extension SecretBox {
    private static var purpose: String { "dms-source-credentials v1" }

    init?(secretKey: String?) { self.init(secretKey: secretKey, info: Self.purpose) }

    static func fromEnvironment(_ env: [String: String] = ProcessInfo.processInfo.environment) -> SecretBox? {
        fromEnvironment(env, info: purpose)
    }

    private static func aad(tenant: UUID, source: UUID) -> Data { Data("dms-source|\(tenant.uuidString.lowercased())|\(source.uuidString.lowercased())".utf8) }

    func seal(_ plaintext: String, tenant: UUID, source: UUID) throws -> String {
        try seal(plaintext, aad: Self.aad(tenant: tenant, source: source))
    }

    func open(_ sealed: String, tenant: UUID, source: UUID) throws -> String {
        try open(sealed, aad: Self.aad(tenant: tenant, source: source))
    }
}
