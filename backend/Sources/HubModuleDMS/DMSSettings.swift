import Vapor
import SQLKit
import Logging

// Platzhalter vor der Umsetzung (Karte 22D52A15).
enum DMSSettings {
    static func importEnvironment(_ env: [String: String], logger: Logger, on s: any SQLDatabase) async throws -> [String]? { nil }
}
