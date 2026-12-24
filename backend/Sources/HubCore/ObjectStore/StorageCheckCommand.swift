import Foundation
import Vapor

/// `storage-check`: tries the configured object store and says what is wrong with it. Exit code 1 if it cannot be used.
/// The setup and settings scripts run it after applying, so a wrong key or address does not look like success.
public struct StorageCheckCommand: AsyncCommand {
    public struct Signature: CommandSignature { public init() {} }
    public var help: String { "Prüft den Objektspeicher (nur S3 wird angefragt)." }
    public init() {}

    /// Marks every line of this command; the scripts tell an older image without it apart by the missing mark.
    static let mark = "storage-check:"

    public func run(using context: CommandContext, signature: Signature) async throws {
        let environment = ProcessInfo.processInfo.environment
        guard environment["OBJECT_STORE"] == "s3" else {
            context.console.print("\(Self.mark) OBJECT_STORE ist nicht s3, nichts zu prüfen.")
            return
        }
        let problem = await Self.problem(environment: environment)
        if let problem {
            context.console.print("\(Self.mark) \(problem)")
            exit(1)
        }
        context.console.print("\(Self.mark) Objektspeicher ist in Ordnung.")
    }

    /// `nil` if the store works, else one sentence for the operator.
    static func problem(environment: [String: String]) async -> String? {
        do {
            let config = try ObjectStoreConfig.fromEnvironment(environment)
            _ = try config.validate()
            if config.kind == .s3, let s3 = config.s3 { try await S3ObjectStore(s3).check() }
            return nil
        } catch ObjectStoreError.io(let cause) {
            return "\(explain(cause)) (\(cause))"
        } catch {
            return "\(error)"
        }
    }

    private static func explain(_ cause: String) -> String {
        if cause.hasPrefix("s3 unreachable") { return "Der S3-Server antwortet nicht: S3_ENDPOINT, Netz und Server prüfen." }
        if cause.hasSuffix("NoSuchBucket") { return "Den Bucket gibt es nicht: S3_BUCKET prüfen oder den Bucket am Server anlegen." }
        if cause.hasSuffix("RequestTimeTooSkewed") { return "Die Uhren weichen ab: Zeit von S3-Server und lab-hub abgleichen." }
        if cause.hasSuffix("AuthorizationHeaderMalformed") { return "Die Region passt nicht: S3_REGION prüfen." }
        if cause.hasPrefix("s3 status 401") || cause.hasPrefix("s3 status 403") {
            return "Zugriff verweigert: S3_ACCESS_KEY, S3_SECRET_KEY, S3_REGION und die Rechte des Schlüssels auf den Bucket prüfen."
        }
        return "Der S3-Server meldet einen Fehler: S3_ENDPOINT, S3_BUCKET und das Protokoll des S3-Servers prüfen."
    }
}
