import Foundation
import Crypto

// WP-D4: encryption of credentials stored in the database (mail password, backup target). Never plain text in database, log or audit.
// Key: `SECRET_KEY` / `SECRET_KEY_FILE` from the environment (HubConfig.secretKey, a secret in compose/swarm), derived with HKDF-SHA256 into a
// 256-bit key, one per purpose (`info`; never change the text of a purpose in use). AES-256-GCM with a random 96-bit nonce per value; the
// associated data (AAD) binds the ciphertext to its row (tenant and source, or the backup target). Format: `v1:<base64(nonce|ciphertext|tag)>`;
// the prefix allows a later key change. Whoever loses SECRET_KEY has to enter the passwords again.

package struct SecretBox: Sendable {
    package static let minimumKeyLength = SecretKeyRule.minimumLength
    private let key: SymmetricKey

    package enum Failure: Error, Equatable { case keyMissing, invalidFormat, authenticationFailed }

    package static let tooShortMessage = SecretKeyRule.tooShortMessage
    package static func isTooShort(_ secretKey: String?) -> Bool { SecretKeyRule.isTooShort(secretKey) }

    /// `nil` if the key is missing or too short (no silent fallback to a weak key).
    package init?(secretKey: String?, info: String) {
        guard let phrase = secretKey else { return nil }
        guard phrase.utf8.count >= Self.minimumKeyLength else { return nil }
        key = HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: Data(phrase.utf8)), salt: Data("labhub-secret-box".utf8),
                                     info: Data(info.utf8), outputByteCount: 32)
    }

    package static func fromEnvironment(_ env: [String: String] = ProcessInfo.processInfo.environment, info: String) -> SecretBox? {
        SecretBox(secretKey: (try? HubConfig.value("SECRET_KEY", env)) ?? nil, info: info)
    }

    package func seal(_ plaintext: String, aad: Data) throws -> String {
        let box = try AES.GCM.seal(Data(plaintext.utf8), using: key, authenticating: aad)
        guard let combined = box.combined else { throw Failure.invalidFormat }
        return "v1:" + combined.base64EncodedString()
    }

    package func open(_ sealed: String, aad: Data) throws -> String {
        guard sealed.hasPrefix("v1:"), let data = Data(base64Encoded: String(sealed.dropFirst(3))) else { throw Failure.invalidFormat }
        do {
            let box = try AES.GCM.SealedBox(combined: data)
            let plain = try AES.GCM.open(box, using: key, authenticating: aad)
            guard let s = String(data: plain, encoding: .utf8) else { throw Failure.invalidFormat }
            return s
        } catch let f as Failure { throw f } catch { throw Failure.authenticationFailed }
    }
}
