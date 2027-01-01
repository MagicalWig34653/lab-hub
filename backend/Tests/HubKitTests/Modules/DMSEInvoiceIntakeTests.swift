import XCTVapor
import SQLKit
@testable import HubCore
@testable import HubKit
@testable import HubModuleDMS

// Card 72A50AE1: invoices of suppliers in XML (XRechnung) and PDF with embedded XML (ZUGFeRD/Factur-X) through every way into the archive.
// The fixtures are made up. The official samples are not part of the repository: `scripts/fetch-einvoice-samples.sh <dir>`, LH_EINVOICE_SAMPLES=<dir>.

/// Made-up invoices in both syntaxes of EN 16931 with the same content.
enum EInvoiceFixture {
    static let iban = "DE02120300000000202051"

    static func ubl(number: String = "RE-2026-0815", extra: String = "", prolog: String = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n", seller: String = "Muster Bürobedarf GmbH", lines: Int = 1) -> Data {
        let line = { (n: Int) in """
          <cac:InvoiceLine><cbc:ID>\(n)</cbc:ID><cbc:InvoicedQuantity unitCode="H87">10</cbc:InvoicedQuantity><cbc:LineExtensionAmount currencyID="EUR">100.00</cbc:LineExtensionAmount>
            <cac:Item><cbc:Name>Kopierpapier A4</cbc:Name><cac:ClassifiedTaxCategory><cbc:ID>S</cbc:ID><cbc:Percent>19</cbc:Percent><cac:TaxScheme><cbc:ID>VAT</cbc:ID></cac:TaxScheme></cac:ClassifiedTaxCategory></cac:Item>
            <cac:Price><cbc:PriceAmount currencyID="EUR">10.00</cbc:PriceAmount></cac:Price></cac:InvoiceLine>

        """ }
        return Data((prolog + """
        <ubl:Invoice xmlns:ubl="urn:oasis:names:specification:ubl:schema:xsd:Invoice-2" xmlns:cac="urn:oasis:names:specification:ubl:schema:xsd:CommonAggregateComponents-2" xmlns:cbc="urn:oasis:names:specification:ubl:schema:xsd:CommonBasicComponents-2">
          <cbc:CustomizationID>urn:cen.eu:en16931:2017#compliant#urn:xeinkauf.de:kosit:xrechnung_3.0</cbc:CustomizationID>
          <cbc:ID>\(number)</cbc:ID><cbc:IssueDate>2026-11-03</cbc:IssueDate><cbc:DueDate>2026-12-03</cbc:DueDate><cbc:InvoiceTypeCode>380</cbc:InvoiceTypeCode>
          <cbc:DocumentCurrencyCode>EUR</cbc:DocumentCurrencyCode><cbc:BuyerReference>04011000-12345-34</cbc:BuyerReference>
          \(extra)
          <cac:AccountingSupplierParty><cac:Party><cac:PostalAddress><cbc:StreetName>Beispielweg 1</cbc:StreetName><cbc:CityName>Musterstadt</cbc:CityName><cbc:PostalZone>12345</cbc:PostalZone><cac:Country><cbc:IdentificationCode>DE</cbc:IdentificationCode></cac:Country></cac:PostalAddress>
            <cac:PartyTaxScheme><cbc:CompanyID>DE123456789</cbc:CompanyID><cac:TaxScheme><cbc:ID>VAT</cbc:ID></cac:TaxScheme></cac:PartyTaxScheme><cac:PartyLegalEntity><cbc:RegistrationName>\(seller)</cbc:RegistrationName></cac:PartyLegalEntity></cac:Party></cac:AccountingSupplierParty>
          <cac:AccountingCustomerParty><cac:Party><cac:PartyLegalEntity><cbc:RegistrationName>Beispiel Werkstatt UG</cbc:RegistrationName></cac:PartyLegalEntity></cac:Party></cac:AccountingCustomerParty>
          <cac:PaymentMeans><cbc:PaymentMeansCode>58</cbc:PaymentMeansCode><cac:PayeeFinancialAccount><cbc:ID>\(iban)</cbc:ID><cbc:Name>Muster Bürobedarf GmbH</cbc:Name></cac:PayeeFinancialAccount></cac:PaymentMeans>
          <cac:TaxTotal><cbc:TaxAmount currencyID="EUR">19.00</cbc:TaxAmount><cac:TaxSubtotal><cbc:TaxableAmount currencyID="EUR">100.00</cbc:TaxableAmount><cbc:TaxAmount currencyID="EUR">19.00</cbc:TaxAmount><cac:TaxCategory><cbc:ID>S</cbc:ID><cbc:Percent>19</cbc:Percent><cac:TaxScheme><cbc:ID>VAT</cbc:ID></cac:TaxScheme></cac:TaxCategory></cac:TaxSubtotal></cac:TaxTotal>
          <cac:LegalMonetaryTotal><cbc:LineExtensionAmount currencyID="EUR">100.00</cbc:LineExtensionAmount><cbc:TaxExclusiveAmount currencyID="EUR">100.00</cbc:TaxExclusiveAmount><cbc:TaxInclusiveAmount currencyID="EUR">119.00</cbc:TaxInclusiveAmount><cbc:PayableAmount currencyID="EUR">119.00</cbc:PayableAmount></cac:LegalMonetaryTotal>

        """ + (1...lines).map(line).joined() + "</ubl:Invoice>\n").utf8)
    }

    /// An embedded file, to be passed as `extra`.
    static func attachment(_ name: String, mime: String, _ data: Data) -> String {
        "<cac:AdditionalDocumentReference><cbc:ID>Anlage 1</cbc:ID><cbc:DocumentDescription>Lieferschein</cbc:DocumentDescription><cac:Attachment><cbc:EmbeddedDocumentBinaryObject mimeCode=\"\(mime)\" filename=\"\(name)\">\(data.base64EncodedString())</cbc:EmbeddedDocumentBinaryObject></cac:Attachment></cac:AdditionalDocumentReference>"
    }

    static func cii(number: String = "RE-2026-0816") -> Data {
        Data("""
        <?xml version="1.0" encoding="UTF-8"?>
        <rsm:CrossIndustryInvoice xmlns:rsm="urn:un:unece:uncefact:data:standard:CrossIndustryInvoice:100" xmlns:ram="urn:un:unece:uncefact:data:standard:ReusableAggregateBusinessInformationEntity:100" xmlns:udt="urn:un:unece:uncefact:data:standard:UnqualifiedDataType:100">
          <rsm:ExchangedDocumentContext><ram:GuidelineSpecifiedDocumentContextParameter><ram:ID>urn:cen.eu:en16931:2017</ram:ID></ram:GuidelineSpecifiedDocumentContextParameter></rsm:ExchangedDocumentContext>
          <rsm:ExchangedDocument><ram:ID>\(number)</ram:ID><ram:TypeCode>380</ram:TypeCode><ram:IssueDateTime><udt:DateTimeString format="102">20261103</udt:DateTimeString></ram:IssueDateTime></rsm:ExchangedDocument>
          <rsm:SupplyChainTradeTransaction>
            <ram:IncludedSupplyChainTradeLineItem><ram:AssociatedDocumentLineDocument><ram:LineID>1</ram:LineID></ram:AssociatedDocumentLineDocument><ram:SpecifiedTradeProduct><ram:Name>Kopierpapier A4</ram:Name></ram:SpecifiedTradeProduct>
              <ram:SpecifiedLineTradeAgreement><ram:NetPriceProductTradePrice><ram:ChargeAmount>10.00</ram:ChargeAmount></ram:NetPriceProductTradePrice></ram:SpecifiedLineTradeAgreement>
              <ram:SpecifiedLineTradeDelivery><ram:BilledQuantity unitCode="H87">10</ram:BilledQuantity></ram:SpecifiedLineTradeDelivery>
              <ram:SpecifiedLineTradeSettlement><ram:ApplicableTradeTax><ram:TypeCode>VAT</ram:TypeCode><ram:CategoryCode>S</ram:CategoryCode><ram:RateApplicablePercent>19</ram:RateApplicablePercent></ram:ApplicableTradeTax><ram:SpecifiedTradeSettlementLineMonetarySummation><ram:LineTotalAmount>100.00</ram:LineTotalAmount></ram:SpecifiedTradeSettlementLineMonetarySummation></ram:SpecifiedLineTradeSettlement></ram:IncludedSupplyChainTradeLineItem>
            <ram:ApplicableHeaderTradeAgreement><ram:SellerTradeParty><ram:Name>Muster Bürobedarf GmbH</ram:Name><ram:SpecifiedTaxRegistration><ram:ID schemeID="VA">DE123456789</ram:ID></ram:SpecifiedTaxRegistration></ram:SellerTradeParty><ram:BuyerTradeParty><ram:Name>Beispiel Werkstatt UG</ram:Name></ram:BuyerTradeParty></ram:ApplicableHeaderTradeAgreement>
            <ram:ApplicableHeaderTradeDelivery/>
            <ram:ApplicableHeaderTradeSettlement><ram:InvoiceCurrencyCode>EUR</ram:InvoiceCurrencyCode>
              <ram:SpecifiedTradeSettlementPaymentMeans><ram:TypeCode>58</ram:TypeCode><ram:PayeePartyCreditorFinancialAccount><ram:IBANID>\(iban)</ram:IBANID></ram:PayeePartyCreditorFinancialAccount></ram:SpecifiedTradeSettlementPaymentMeans>
              <ram:ApplicableTradeTax><ram:CalculatedAmount>19.00</ram:CalculatedAmount><ram:TypeCode>VAT</ram:TypeCode><ram:BasisAmount>100.00</ram:BasisAmount><ram:CategoryCode>S</ram:CategoryCode><ram:RateApplicablePercent>19</ram:RateApplicablePercent></ram:ApplicableTradeTax>
              <ram:SpecifiedTradePaymentTerms><ram:DueDateDateTime><udt:DateTimeString format="102">20261203</udt:DateTimeString></ram:DueDateDateTime></ram:SpecifiedTradePaymentTerms>
              <ram:SpecifiedTradeSettlementHeaderMonetarySummation><ram:LineTotalAmount>100.00</ram:LineTotalAmount><ram:TaxBasisTotalAmount>100.00</ram:TaxBasisTotalAmount><ram:TaxTotalAmount currencyID="EUR">19.00</ram:TaxTotalAmount><ram:GrandTotalAmount>119.00</ram:GrandTotalAmount><ram:DuePayableAmount>119.00</ram:DuePayableAmount></ram:SpecifiedTradeSettlementHeaderMonetarySummation>
            </ram:ApplicableHeaderTradeSettlement>
          </rsm:SupplyChainTradeTransaction>
        </rsm:CrossIndustryInvoice>
        """.utf8)
    }

    /// Directory of the official samples; `nil` without them.
    static var samples: URL? { ProcessInfo.processInfo.environment["LH_EINVOICE_SAMPLES"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true) } }
    static func sample(_ path: String) throws -> Data {
        guard let samples else { throw XCTSkip("LH_EINVOICE_SAMPLES not set: scripts/fetch-einvoice-samples.sh <dir>") }
        return try Data(contentsOf: samples.appendingPathComponent(path))
    }
    static func xrechnung(_ name: String) -> String { "xrechnung/instances/standard/\(name)" }
}

class DMSEInvoiceTestBase: DMSSourceTestBase {
    static let limit: Int64 = 5_000_000
    override var testModules: [any HubModule] { [DMSModule(objectStore: ObjectStoreConfig(kind: .db), maxUploadBytes: Self.limit, secretKey: d4Key)] }
    override func limits() -> DMSSourceLimits { var l = super.limits(); l.maxUploadBytes = Self.limit; return l }
    var root = ""

    override func setUp() async throws {
        try await super.setUp()
        root = FileManager.default.temporaryDirectory.appendingPathComponent("labhub-einvoice-\(UUID().uuidString)").path
        try FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
    }
    override func tearDown() async throws {
        try? FileManager.default.removeItem(atPath: root)
        try await super.tearDown()
    }

    func mail(_ name: String, type: String, _ data: Data) -> Data {
        Data(["From: rechnung@example.org", "To: mail@example.org", "Subject: Ihre Rechnung", "Message-ID: <\(UUID().uuidString)@example.org>", "MIME-Version: 1.0", "Content-Type: multipart/mixed; boundary=\"m\"", "",
              "--m", "Content-Type: text/plain; charset=utf-8", "", "Guten Tag, anbei die Rechnung.", "", "--m", "Content-Type: \(type); name=\"\(name)\"", "Content-Disposition: attachment; filename=\"\(name)\"",
              "Content-Transfer-Encoding: base64", "", data.base64EncodedString(options: [.lineLength76Characters, .endLineWithCarriageReturn, .endLineWithLineFeed]), "--m--", ""].joined(separator: "\r\n").utf8)
    }

    func source(_ w: World) async throws -> DMSSourceRow {
        let r = try await call(app1, .POST, src(w.tenantA), json: ["kind": "folder", "name": "Ordner \(UUID().uuidString.prefix(6))", "config": ["path": "eingang", "interval_seconds": 60, "stable_seconds": 0]], token: w.alice.token)
        XCTAssertEqual(r.status, .created, "\(r.json)")
        return try await DMSSources.row(UUID(uuidString: r.json["id"] as! String)!, tenant: UUID(uuidString: w.tenantA)!, on: sql(app1.db(.psql)))!
    }

    func poll(_ raw: Data, _ row: DMSSourceRow) async throws -> (ingested: Int, skipped: Int, failed: Int) {
        let config = MailSourceConfig(host: "127.0.0.1", port: 993, username: "x", mailbox: "INBOX", processed_mailbox: nil, interval_seconds: 60, include_body: false,
                                      sender_contains: nil, subject_contains: nil, max_per_run: 50, keep_mail: "never")
        let r = try await DMSMailPoll.process(raw: raw, source: row, config: config, limits: limits(), objectStore: ObjectStoreConfig(kind: .db), db: app1.db(.psql), requestID: "card-72a50ae1")
        return (r.ingested, r.skipped, r.failed)
    }

    func inbox(_ w: World) throws -> URL {
        let dir = URL(fileURLWithPath: root).appendingPathComponent(w.tenantA.lowercased()).appendingPathComponent("eingang")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// Two runs: the first only measures the file.
    func scan(_ w: World, _ row: DMSSourceRow) async throws {
        let handler = DMSFolderScan.handler(storeConfig: { ObjectStoreConfig(kind: .db) }, root: root, limits: limits())
        let payload = String(decoding: try JSONEncoder().encode(DMSSources.SourcePayload(source_id: row.id, tenant_id: UUID(uuidString: w.tenantA)!)), as: UTF8.self)
        for _ in 1...2 { try await handler(ClaimedJob(id: UUID(), kind: DMSFolderScan.kind, payload: payload, attempts: 1), app1.db(.psql) as! any SQLDatabase) }
    }

    func shareToken(_ w: World) async throws -> String {
        let r = try await call(app1, .POST, "api/v1/auth/api-tokens", json: ["name": "Scanner", "scopes": ["dms.upload"]], token: w.alice.token)
        return r.json["token"] as? String ?? ""
    }

    func share(_ token: String, _ w: World, _ data: Data) async throws -> Raw {
        try await raw(app1, .POST, base(w.tenantA) + "/share", body: data, token: token, headers: ["Content-Type": "application/octet-stream"])
    }

    func documents() async throws -> Set<String> {
        Set(try await db.raw("SELECT id::text AS v FROM dms_documents").all().map { try $0.decode(column: "v", as: String.self) })
    }

    /// Sends a file through upload, API, mail and folder; returns which ways did not end in exactly one document whose original is the file, byte for byte.
    func intake(_ name: String, _ data: Data, _ w: World) async throws -> [String] {
        let token = try await shareToken(w), row = try await source(w), pdf = name.hasSuffix(".pdf")
        let ways: [(String, () async throws -> Void)] = [
            ("upload", { _ = try await self.upload(w.alice, w.tenantA, data) }),
            ("API", { _ = try await self.share(token, w, data) }),
            ("mail", { _ = try await self.poll(self.mail(name, type: pdf ? "application/pdf" : "application/xml", data), row) }),
            ("folder", {
                try data.write(to: try self.inbox(w).appendingPathComponent(name))
                try await self.scan(w, row)
            }),
        ]
        var failed: [String] = []
        for (way, send) in ways {
            let before = try await documents()
            try await send()
            let new = try await documents().subtracting(before)
            guard new.count == 1, let id = new.first else { failed.append("\(name): \(way)"); continue }
            let original = try await raw(app1, .GET, base(w.tenantA) + "/documents/\(id)/file?role=original", token: w.alice.token)
            if original.status != .ok || original.body != data { failed.append("\(name): \(way), original changed") }
        }
        return failed
    }
}

final class DMSEInvoiceIntakeTests: DMSEInvoiceTestBase {
    /// XRechnung in both syntaxes arrives by upload, API, mail and folder; the original stays as it was sent.
    func testXMLInvoicesPassEveryIntakeUnchanged() async throws {
        let w = try await world()
        var failed: [String] = []
        for (name, data) in [("ubl.xml", EInvoiceFixture.ubl()), ("cii.xml", EInvoiceFixture.cii())] { failed += try await intake(name, data, w) }
        XCTAssertEqual(failed, [])
    }

    /// The same with the official samples: XRechnung UBL and CII (KoSIT) and ZUGFeRD.
    func testOfficialSamplesPassEveryIntakeUnchanged() async throws {
        let files = [EInvoiceFixture.xrechnung("01.01a-INVOICE_ubl.xml"), EInvoiceFixture.xrechnung("01.01a-INVOICE_uncefact.xml"), EInvoiceFixture.xrechnung("02.01a-INVOICE_ubl.xml"),
                     EInvoiceFixture.xrechnung("03.07a-INVOICE_uncefact.xml"), "zugferd/EN16931_Einfach.pdf", "zugferd/EN16931_Elektron.pdf", "zugferd/EN16931_Gutschrift.pdf", "zugferd/XRECHNUNG_Einfach.pdf"]
        let samples = try files.map { (($0 as NSString).lastPathComponent, try EInvoiceFixture.sample($0)) }
        let w = try await world()
        var failed: [String] = []
        for (name, data) in samples { failed += try await intake(name, data, w) }
        XCTAssertEqual(failed, [])
    }
}
