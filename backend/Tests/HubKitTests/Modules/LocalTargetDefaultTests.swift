import XCTest
@testable import HubCore
@testable import HubModuleDMS

/// Card 7B6E2581: devices in the operator's own network are reachable out of the box for mail intake, import and webhooks.
/// Only an explicit `false` blocks them; loopback, link-local, metadata and reserved addresses still need an explicit `true`.
final class LocalTargetDefaultTests: XCTestCase {
    private static let local = ["10.1.2.3", "172.16.5.5", "172.31.0.9", "192.168.1.20", "100.64.0.1", "100.101.102.103", "fd12:3456:789a::5", "::ffff:192.168.1.20"]
    private static let reserved = ["127.0.0.1", "::1", "0.0.0.0", "::", "169.254.169.254", "169.254.1.1", "fe80::1", "::ffff:127.0.0.1", "::ffff:169.254.169.254", "64:ff9b::a9fe:a9fe",
                                   "2002:7f00:1::", "2002:c0a8:101::", "192.0.0.192", "198.18.0.1", "224.0.0.1", "255.255.255.255", "ff02::1",
                                   // Metadata services that live inside otherwise private ranges
                                   "100.100.100.200", "fd00:ec2::254", "fd20:ce::254"]
    private static let publicIP = "93.184.216.34"
    private static let unset: [String?] = [nil, "", "  "]

    private func environment(_ name: String, _ value: String?) -> [String: String] { value.map { [name: $0] } ?? [:] }
    private func resolver(_ addresses: [String]) -> NetworkTarget.Resolver {
        let ips = addresses.compactMap(NetworkTarget.parseLiteral)
        return { _ in ips }
    }
    private func url(_ scheme: String, _ ip: String) -> String { "\(scheme)://" + (ip.contains(":") ? "[\(ip)]" : ip) + "/x" }

    /// Result of resolving a name that points to `ip`: `nil` means the hub may connect.
    private func refusal(_ policy: NetworkTargetPolicy, _ addresses: [String]) async -> String? {
        do { _ = try await NetworkTarget.resolve(host: "device.example.org", policy: policy, resolver: resolver(addresses)); return nil }
        catch { return String(describing: error) }
    }
    private func importRefusal(_ env: [String: String], _ addresses: [String]) async -> String? {
        var policy = PaperlessEndpoint.Policy.fromEnvironment(env)
        policy.resolver = resolver(addresses)
        do { _ = try await PaperlessEndpoint.vetTarget(try PaperlessEndpoint.parse("https://device.example.org", policy: policy), policy: policy); return nil }
        catch { return (error as? ImportError)?.code ?? "other" }
    }
    private func importLiteralRefusal(_ env: [String: String], _ ip: String) -> String? {
        do { _ = try PaperlessEndpoint.parse(url("https", ip), policy: .fromEnvironment(env)); return nil } catch { return (error as? ImportError)?.code ?? "other" }
    }
    private func webhookRefusal(_ env: [String: String], _ raw: String) -> String? {
        do { _ = try WebhookTarget.validate(raw, policy: WebhookDelivery.policy(env)); return nil }
        catch let e as NetworkTargetError { return e.code }
        catch { return (error as? HubError)?.errors.first?.code ?? "other" }
    }
    private func mailRefusal(_ env: [String: String], _ host: String) -> String? {
        do { _ = try DMSSources.validate(kind: .mail, config: ["host": host, "username": "u"], env: env); return nil }
        catch { return (error as? HubError)?.errors.first?.code ?? "other" }
    }

    func testWithoutASettingLocalDevicesAreReachableForMailImportAndWebhooks() async {
        for value in Self.unset {
            let dms = environment("DMS_ALLOW_INTERNAL_TARGETS", value), hook = environment("WEBHOOK_ALLOW_INTERNAL_TARGETS", value)
            for ip in Self.local {
                let mail = await refusal(IMAPOptions.fromEnvironment(dms).targetPolicy, [ip]); XCTAssertNil(mail, "mail \(ip)")
                let paperless = await importRefusal(dms, [ip]); XCTAssertNil(paperless, "import \(ip)")
                XCTAssertNil(importLiteralRefusal(dms, ip), "import literal \(ip)")
                let webhook = await refusal(WebhookDelivery.policy(hook), [ip]); XCTAssertNil(webhook, "webhook \(ip)")
                XCTAssertNil(webhookRefusal(hook, url("https", ip)), "webhook literal \(ip)")
                XCTAssertNil(webhookRefusal(hook, url("http", ip)), "webhook http literal \(ip)")
            }
            for name in ["mail.lan", "nas.local", "imap.home.arpa", "server.internal"] {
                XCTAssertNil(mailRefusal(dms, name), "mail \(name)")
                XCTAssertNil(webhookRefusal(hook, "http://\(name)/x"), "webhook \(name)")
            }
        }
    }

    func testAnExplicitFalseKeepsLocalDevicesBlocked() async {
        var cases: [(ip: String, code: String)] = []
        for ip in Self.local { cases.append((ip, "local_network_blocked")) }
        for ip in Self.reserved { cases.append((ip, "target_not_allowed")) }
        for value in ["false", "False", " false ", "0", "no", "off"] {
            let dms = environment("DMS_ALLOW_INTERNAL_TARGETS", value), hook = environment("WEBHOOK_ALLOW_INTERNAL_TARGETS", value)
            for (ip, code) in cases {
                let mail = await refusal(IMAPOptions.fromEnvironment(dms).targetPolicy, [ip]); XCTAssertEqual(mail, code, "mail \(ip)")
                let paperless = await importRefusal(dms, [ip]); XCTAssertEqual(paperless, code, "import \(ip)")
                XCTAssertEqual(importLiteralRefusal(dms, ip), code, "import literal \(ip)")
                let webhook = await refusal(WebhookDelivery.policy(hook), [ip]); XCTAssertEqual(webhook, code, "webhook \(ip)")
                XCTAssertEqual(webhookRefusal(hook, url("https", ip)), code, "webhook literal \(ip)")
            }
            XCTAssertEqual(mailRefusal(dms, "mail.lan"), "local_network_blocked")
            XCTAssertEqual(webhookRefusal(hook, "https://nas.local/x"), "local_network_blocked")
            // The hub itself is never reported as a blocked device, also next to one.
            XCTAssertEqual(mailRefusal(dms, "localhost"), "target_not_allowed")
            let mixed = await refusal(IMAPOptions.fromEnvironment(dms).targetPolicy, ["192.168.1.20", "127.0.0.1"]); XCTAssertEqual(mixed, "target_not_allowed")
            XCTAssertEqual(webhookRefusal(hook, "http://hooks.example.org/x"), "https_required")
        }
    }

    func testLoopbackLinkLocalAndMetadataNeedAnExplicitTrue() async {
        for value in Self.unset {
            let dms = environment("DMS_ALLOW_INTERNAL_TARGETS", value), hook = environment("WEBHOOK_ALLOW_INTERNAL_TARGETS", value)
            for ip in Self.reserved {
                // A public or local address next to a reserved one does not help.
                for addresses in [[ip], [Self.publicIP, ip], ["192.168.1.20", ip]] {
                    let mail = await refusal(IMAPOptions.fromEnvironment(dms).targetPolicy, addresses); XCTAssertEqual(mail, "target_not_allowed", "mail \(addresses)")
                    let paperless = await importRefusal(dms, addresses); XCTAssertEqual(paperless, "target_not_allowed", "import \(addresses)")
                    let webhook = await refusal(WebhookDelivery.policy(hook), addresses); XCTAssertEqual(webhook, "target_not_allowed", "webhook \(addresses)")
                }
                for scheme in ["https", "http"] { XCTAssertEqual(webhookRefusal(hook, url(scheme, ip)), "target_not_allowed", "webhook \(scheme) \(ip)") }
            }
            for name in ["localhost", "x.localhost", "metadata", "metadata.google.internal"] {
                XCTAssertEqual(mailRefusal(dms, name), "target_not_allowed", name)
                XCTAssertEqual(webhookRefusal(hook, "https://\(name)/x"), "target_not_allowed", name)
            }
        }
        for ip in Self.reserved {
            let mail = await refusal(IMAPOptions.fromEnvironment(["DMS_ALLOW_INTERNAL_TARGETS": "true"]).targetPolicy, [ip]); XCTAssertNil(mail, ip)
            XCTAssertNil(webhookRefusal(["WEBHOOK_ALLOW_INTERNAL_TARGETS": "true"], url("http", ip)), ip)
        }
    }

    func testPlainHTTPToTheInternetStaysClosedByDefault() {
        for value in Self.unset {
            let hook = environment("WEBHOOK_ALLOW_INTERNAL_TARGETS", value)
            XCTAssertEqual(webhookRefusal(hook, url("http", Self.publicIP)), "https_required")
            XCTAssertNil(webhookRefusal(hook, url("https", Self.publicIP)))
        }
        // The import never sends its token in clear text, local or not.
        XCTAssertThrowsError(try PaperlessEndpoint.parse("http://192.168.1.20", policy: .fromEnvironment([:]))) { XCTAssertEqual(($0 as? ImportError)?.code, "scheme_not_allowed") }
    }

    func testRefusalNamesTheListWhenTheListRefuses() {
        XCTAssertEqual(importLiteralRefusal(["DMS_IMPORT_HOST_ALLOWLIST": "paperless.example.org"], "192.168.1.20"), "host_not_allowed")
        XCTAssertEqual(importLiteralRefusal(["DMS_IMPORT_HOST_ALLOWLIST": "paperless.example.org"], "127.0.0.1"), "target_not_allowed")
        XCTAssertEqual(mailRefusal(["DMS_MAIL_HOST_ALLOWLIST": "imap.example.org"], "mail.lan"), "host_not_allowed")
        XCTAssertEqual(mailRefusal([:], "not a host"), "invalid")
    }
}
