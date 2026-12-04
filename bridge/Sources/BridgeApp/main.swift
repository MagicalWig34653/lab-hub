// WP-BR2: Einstieg der Scan-Bridge.
//   lab-hub-bridge            Dauerbetrieb (Konfiguration aus der Umgebung, docs/SCAN-BRIDGE.md)
//   lab-hub-bridge devices    gefundene Geräte mit Fähigkeiten ausgeben (ohne Hub, zum Einrichten)
//   lab-hub-bridge --version
import BridgeCore
import Foundation

let arguments = CommandLine.arguments.dropFirst()
let environment = ProcessInfo.processInfo.environment
let scanTimeout = environment["BRIDGE_SCAN_TIMEOUT_SECONDS"].flatMap(Double.init) ?? 300

switch arguments.first {
case "--version":
    print("lab-hub-bridge \(bridgeVersion)")
case "devices":
    do {
        let devices = try await SANEScanner(timeoutSeconds: scanTimeout).devices()
        for device in devices {
            let caps = device.options.capabilities
            print("\(device.name)\t\(device.label)\tQuellen \(caps.sources.joined(separator: ",")); Farbe \(caps.colorModes.joined(separator: ",")); "
                  + "dpi \(caps.resolutions.map(String.init).joined(separator: ",")); Format \(caps.formats.joined(separator: ","))")
        }
        if devices.isEmpty { print("keine Geräte gefunden") }
    } catch {
        FileHandle.standardError.write(Data("lab-hub-bridge: Geräteliste fehlgeschlagen\n".utf8))
        exit(1)
    }
case nil:
    let config: BridgeConfig
    do { config = try BridgeConfig.fromEnvironment(environment) } catch {
        FileHandle.standardError.write(Data("lab-hub-bridge: \(error)\n".utf8))
        exit(2)
    }
    FileHandle.standardError.write(Data("lab-hub-bridge \(bridgeVersion): Hub \(config.hubURL.host ?? "-"), Bridge \(config.name)\n".utf8))
    let bridge = Bridge(config: config, hub: HTTPHub(config: config), scanner: SANEScanner(timeoutSeconds: config.scanTimeoutSeconds))
    await bridge.run()
default:
    FileHandle.standardError.write(Data("Aufruf: lab-hub-bridge [devices|--version]\n".utf8))
    exit(2)
}
