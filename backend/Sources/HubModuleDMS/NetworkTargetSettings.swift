import Foundation
import HubCore

/// WP-ST3: Der Schalter für interne Ziele ist eine Einstellung des DMS (Mail-Quelle, Paperless-Import); die Zieladress-Prüfung im Kern kennt ihn nicht.
extension NetworkTargetPolicy {
    /// `DMS_ALLOW_INTERNAL_TARGETS` (card 7B6E2581): missing or empty allows devices in the own network, `false` blocks them, `true` also opens the server itself.
    static func fromEnvironment(_ env: [String: String] = ProcessInfo.processInfo.environment) -> NetworkTargetPolicy {
        NetworkTargetPolicy(operatorSwitch: env["DMS_ALLOW_INTERNAL_TARGETS"])
    }
}
