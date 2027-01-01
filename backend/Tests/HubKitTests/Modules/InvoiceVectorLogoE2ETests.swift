import XCTVapor
import Fluent
import SQLKit
@testable import HubCore
@testable import HubKit
@testable import HubModuleInvoice

/// Invented vector logos.
enum TestVectors {
    static func svg(_ body: String = ##"<rect width="120" height="120" fill="#123a5a"/><path d="M20 100L60 20L100 100Z" fill="#fff"/>"##, root: String = #"viewBox="0 0 300 120""#, head: String = "") -> Data {
        Data("\(head)<svg xmlns=\"http://www.w3.org/2000/svg\" xmlns:xlink=\"http://www.w3.org/1999/xlink\" \(root)>\(body)</svg>".utf8)
    }

    /// Gradient, transparency, clip path, mask and a style sheet: what drawing programs write.
    static let rich = svg(#"""
        <style>.a{fill:url(#g)} .b,.c{opacity:.5}</style>
        <defs><linearGradient id="g"><stop offset="0" stop-color="#0a6"/><stop offset="1" stop-color="#06c" stop-opacity=".4"/></linearGradient>
        <clipPath id="c"><circle cx="230" cy="60" r="50"/></clipPath><mask id="m"><rect width="300" height="120" fill="#aaa"/></mask></defs>
        <rect class="a" width="160" height="120" rx="20"/><circle class="b" cx="150" cy="60" r="40" fill="#c30"/><g mask="url(#m)"><rect x="180" width="120" height="120" fill="#123a5a" clip-path="url(#c)"/></g>
        """#)

    /// A one-page PDF. `pages` and the extra entries make the refused kinds.
    static func pdf(_ content: String = "0.1 0.3 0.5 rg 0 0 120 120 re f", resources: String = "", page: String = "", catalog: String = "", trailer: String = "", objects extra: [String] = [], pages: Int = 1) -> Data {
        let kids = (0..<pages).map { _ in "3 0 R" }.joined(separator: " ")
        let objects = ["<</Type/Catalog/Pages 2 0 R\(catalog)>>", "<</Type/Pages/Kids[\(kids)]/Count \(pages)>>",
                       "<</Type/Page/Parent 2 0 R/MediaBox[0 0 300 120]/Contents 4 0 R/Resources<<\(resources)>>\(page)>>",
                       "<</Length \(content.utf8.count)>>stream\n\(content)\nendstream"] + extra
        var out = "%PDF-1.4\n", offsets: [Int] = []
        for (i, body) in objects.enumerated() { offsets.append(out.utf8.count); out += "\(i + 1) 0 obj\n\(body)\nendobj\n" }
        let start = out.utf8.count
        out += "xref\n0 \(objects.count + 1)\n0000000000 65535 f \n" + offsets.map { String(repeating: "0", count: 10 - String($0).count) + "\($0) 00000 n \n" }.joined()
        return Data((out + "trailer\n<</Size \(objects.count + 1)/Root 1 0 R\(trailer)>>\nstartxref\n\(start)\n%%EOF\n").utf8)
    }

    /// CMYK, gradient and transparency as print files have them.
    static let richPDF = pdf("/G gs 1 .5 0 .2 k 0 0 120 120 re f 0 1 1 0 k 90 10 80 100 re f q 180 0 120 120 re W n /S sh Q",
                             resources: "/ExtGState<</G<</ca .6/CA .6>>>>/Shading<</S 5 0 R>>",
                             objects: ["<</ShadingType 2/ColorSpace/DeviceRGB/Coords[180 0 300 0]/Function<</FunctionType 2/Domain[0 1]/C0[0 .6 .4]/C1[0 .4 .8]/N 1>>/Extend[true true]>>"])
}

/// Card E17CDF68: upload, preview and finished invoice with a vector logo, through a real worker process. Skipped without Typst, qpdf and poppler.
/// The files go on to veraPDF (`LH_RENDER_OUT`) and the KoSIT validator (`LH_EINVOICE_OUT`).
final class InvoiceEInvoiceVectorLogoE2ETests: InvoiceEInvoiceTestBase {
    override var testModules: [any HubModule] { InstalledModules.all }

    func testVectorLogosStayPathsInThePrintedInvoice() async throws {
        try await RenderFixtures.requireTools(qpdf: true)
        let s = try await completeSetup(), token = s.w.alice.token, path = base(s.w.tenantA) + "/layouts"
        let worker = try startRenderWorker(kinds: [InvoiceRenderJob.kind, InvoicePreviewJob.kind])
        defer { if worker.isRunning { kill(worker.processIdentifier, SIGKILL) } }
        for (i, (kind, type, file)) in [("svg", "image/svg+xml", TestVectors.rich), ("pdf", "application/pdf", TestVectors.richPDF)].enumerated() {
            var headers = HTTPHeaders(); headers.bearerAuthorization = BearerAuthorization(token: token); headers.replaceOrAdd(name: .contentType, value: type)
            let status = UnsafeSendableBox<(HTTPStatus, String)>((.ok, ""))
            try await app1.test(.POST, path + "/logos", headers: headers, body: ByteBuffer(data: file)) { res async throws in status.value = (res.status, res.body.string) }
            XCTAssertEqual(status.value.0, .created, "\(kind): \(status.value.1)")
            guard status.value.0 == .created else { continue }
            let set = try await call(app2, .PATCH, path + "/standard", json: ["logo_sha256": RenderFixtures.sha256(file)], token: token)
            XCTAssertEqual(set.status, .ok, "\(set.json)")
            let asked = try await call(app1, .POST, path + "/standard/preview", token: token)
            let previewID = try XCTUnwrap(asked.json["id"] as? String, "\(asked.json)"), doc = try await finalInvoice(s)
            try await waitFor("\(kind) rendered", timeout: 60) { let n = try await count("invoice_render_states"), p = try await count("invoice_previews", where: "pdf IS NOT NULL"); return n == Int64(i + 1) && p == Int64(i + 1) }
            let printed = try await pdf(s, doc), preview = try await raw(app1, .GET, base(s.w.tenantA) + "/previews/\(previewID)", token: token)
            let facturx = try await eInvoice(s, doc), xr = try await eInvoice(s, doc, format: "xrechnung")
            for r in [printed, preview] {
                XCTAssertEqual(r.status, .ok, kind)
                XCTAssertNil(r.body.range(of: Data("/Subtype /Image".utf8)), "\(kind): no pixels"); XCTAssertNil(r.body.range(of: Data("/Subtype/Image".utf8)), "\(kind): no pixels")
                XCTAssertNotNil(r.body.range(of: Data("/ShadingType".utf8)), "\(kind): the gradient of the logo is drawn, not photographed")
            }
            try RenderFixtures.keep(printed.body, as: "e2e-vector-logo-\(kind)"); try RenderFixtures.keep(preview.body, as: "e2e-vector-logo-\(kind)-preview")
            if let out = ProcessInfo.processInfo.environment["LH_EINVOICE_OUT"] {
                try FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)
                try facturx.body.write(to: URL(fileURLWithPath: out).appendingPathComponent("e2e-vector-logo-\(kind).en16931.xml"))
                try xr.body.write(to: URL(fileURLWithPath: out).appendingPathComponent("e2e-vector-logo-\(kind).xrechnung.xml"))
            }
        }
    }
}
