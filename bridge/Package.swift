// swift-tools-version:6.0
import PackageDescription

// WP-BR2 (docs/SCAN-BRIDGE.md Abschnitt 4): Scan-Bridge als eigener Dienst im Heimnetz. Keine Abhängigkeit vom Hub-Paket, keine Fremdpakete,
// kein Link gegen libsane: SANE (`scanimage`) läuft nur als eigener Prozess mit Argumentliste, nie über eine Shell (`qpdf` nur in den Tests).
let package = Package(
    name: "LabHubBridge",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "lab-hub-bridge", targets: ["BridgeApp"])],
    targets: [
        .target(name: "BridgeCore"),
        .executableTarget(name: "BridgeApp", dependencies: ["BridgeCore"]),
        .testTarget(name: "BridgeCoreTests", dependencies: ["BridgeCore"], resources: [.copy("Fixtures")])
    ]
)
