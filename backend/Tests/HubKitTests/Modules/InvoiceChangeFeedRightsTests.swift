import XCTVapor
import Fluent
import SQLKit
@testable import HubCore
@testable import HubKit
@testable import HubModuleInvoice

/// WP-R4c-Rest (a): Der Änderungs-Feed prüft das Leserecht je Art (Beleg und Beleg-Verknüpfung `invoice.document.read`, Zahlung `invoice.payment.read`,
/// Kontakt `contact.contact.read`, Kern-Verknüpfung `contact.link.read`). Ohne `kinds` liefert er die lesbaren Arten, eine ausdrücklich verlangte unlesbare Art ergibt 403.
/// Nur synthetische Daten. Die Rollenmatrix trennt Zahlungs- und Belegrecht heute nicht; der Test ersetzt dafür die Rollen von `invoice.payment.read` (nur Testnaht).
final class InvoiceChangeFeedRightsTests: InvoicePaymentTestBase, @unchecked Sendable {
    override var testModules: [any HubModule] {
        var module = InvoiceModule()
        module.roleOverrides["invoice.payment.read"] = [.accountant]
        return [module]
    }

    private func feed(_ s: Setup, _ token: String, query: String = "", via: Application? = nil) async throws -> Resp {
        try await call(via ?? app1, .GET, s.base + "/sync/changes" + query, token: token)
    }
    private func kinds(_ r: Resp) -> Set<String> { Set(items(r).compactMap { $0["kind"] as? String }) }

    /// AK-R4cRest-1: Reine Zuordnung Recht → lesbare Art.
    func testAKR4cRest1_ReadableKindsFollowThePermissions() {
        let all: Set<String> = ["invoice.document.read", "invoice.payment.read", "contact.contact.read", "contact.link.read"]
        XCTAssertEqual(Set(InvoiceChangeFeed.readableKinds(all)), ["document", "link", "payment", "contact", "core_link"])
        XCTAssertEqual(Set(InvoiceChangeFeed.readableKinds(["invoice.document.read"])), ["document", "link"])
        XCTAssertEqual(Set(InvoiceChangeFeed.readableKinds(["invoice.payment.read"])), ["payment"])
        XCTAssertEqual(Set(InvoiceChangeFeed.readableKinds(["contact.contact.read"])), ["contact"])
        XCTAssertEqual(Set(InvoiceChangeFeed.readableKinds(["contact.link.read"])), ["core_link"])
        XCTAssertEqual(Set(InvoiceChangeFeed.readableKinds(["invoice.master.read", "contact.contact.create"])), [])
    }

    /// AK-R4cRest-1: Ein Mitglied darf Belege und Kontakte lesen, aber keine Zahlungen: Standardabruf ohne Zahlungen, ausdrückliche Zahlungsart 403, Gerätetoken genauso.
    func testAKR4cRest1_PaymentKindNeedsThePaymentRight() async throws {
        let s = try await setup()
        let member = try await addUser("member", handle: "u_member", tenant: s.w.tenantA, by: s.w.alice)
        let accountant = try await addUser("accountant", handle: "u_accountant", tenant: s.w.tenantA, by: s.w.alice)
        let inv = try await invoice(s, "119")
        let pay = try await payment(s, "119")
        // Buchhaltung und Owner sehen alle Arten.
        for token in [s.token, accountant.token] {
            let r = try await feed(s, token)
            XCTAssertEqual(r.status, .ok, "\(r.json)")
            XCTAssertTrue(kinds(r).isSuperset(of: ["document", "contact", "payment"]), "\(kinds(r))")
            XCTAssertTrue(items(r).contains { ($0["id"] as? String) == pay })
        }
        // Mitglied: lesbare Arten ohne Zahlung, ohne Fehler; der Cursor bleibt nutzbar.
        let m = try await feed(s, member.token)
        XCTAssertEqual(m.status, .ok, "\(m.json)")
        XCTAssertEqual(kinds(m), ["document", "contact"])
        XCTAssertFalse(items(m).contains { ($0["id"] as? String) == pay })
        XCTAssertTrue(items(m).contains { ($0["id"] as? String) == inv })
        let next = try XCTUnwrap(m.json["next_cursor"] as? String)
        let again = try await feed(s, member.token, query: "?cursor=\(next)", via: app2)
        XCTAssertEqual(again.status, .ok); XCTAssertEqual(items(again).count, 0)
        // Ausdrücklich verlangte Zahlungsart ohne Recht: 403 ohne Daten, auch zusammen mit lesbaren Arten.
        for q in ["?kinds=payment", "?kinds=document,payment", "?kinds=contact,payment,document"] {
            let r = try await feed(s, member.token, query: q, via: app2)
            XCTAssertEqual(r.status, .forbidden, "\(q) \(r.json)"); XCTAssertEqual(r.problemCode, "forbidden"); XCTAssertNil(r.json["items"])
        }
        let ok = try await feed(s, member.token, query: "?kinds=document,contact")
        XCTAssertEqual(ok.status, .ok); XCTAssertEqual(kinds(ok), ["document", "contact"])
        // Ein Gerätetoken erbt das Recht der Rolle, keine weiteren.
        let dev = try await device(member, tenant: s.w.tenantA)
        let devAll = try await feed(s, dev)
        XCTAssertEqual(devAll.status, .ok, "\(devAll.json)"); XCTAssertEqual(kinds(devAll), ["document", "contact"])
        let devPay = try await feed(s, dev, query: "?kinds=payment", via: app2)
        XCTAssertEqual(devPay.status, .forbidden, "\(devPay.json)")
        // Ungültige Arten bleiben 400 (vor der Rechteprüfung).
        let bad = try await feed(s, member.token, query: "?kinds=payment,nothing")
        XCTAssertEqual(bad.status, .badRequest); XCTAssertEqual(bad.problemCode, "invalid_kinds")
        // Die Zahlung selbst ist über die Zahlungsroute unverändert nur mit eigenem Recht lesbar (Gegenprobe der Testnaht).
        let direct = try await call(app1, .GET, s.payments + "/\(pay)", token: member.token)
        XCTAssertEqual(direct.status, .forbidden, "\(direct.json)")
    }
}
