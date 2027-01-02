import XCTVapor
import Fluent
import SQLKit
@testable import HubCore
@testable import HubKit
@testable import HubModuleInvoice

// Card E17CDF68: what is taken and what is refused. The first class needs no tools and no database.

final class InvoiceVectorLogoCheckTests: XCTestCase {
    private let shape = ##"<rect width="10" height="10" fill="#123a5a"/>"##

    private func code(_ data: Data) -> String {
        do { _ = try InvoiceVectorLogo.check(data); return "accepted" } catch let e as HubError { return e.errors.first?.code ?? "?" } catch { return "\(error)" }
    }
    private func expect(_ expected: String, _ body: String, root: String = #"viewBox="0 0 300 120""#, head: String = "", orUnsupported: Bool = false, line: UInt = #line) {
        let found = code(TestVectors.svg(body, root: root, head: head))
        if orUnsupported, found == "unsupported" { return }
        XCTAssertEqual(found, expected, String(body.prefix(300)), line: line)
    }

    func testScriptsAreRefused() {
        expect("script", shape + "<script>alert(1)</script>")
        expect("script", shape + #"<x:script xmlns:x="http://www.w3.org/1999/xhtml">alert(1)</x:script>"#)
        expect("script", ##"<rect width="10" height="10" onload="alert(1)"/>"##)
        expect("script", shape, root: #"viewBox="0 0 1 1" onload="alert(1)""#)
        expect("script", shape + "<foreignObject><div/></foreignObject>")
        expect("script", ##"<rect width="10" height="10"><animate attributeName="x" to="5"/></rect>"##)
        expect("external", ##"<a href="javascript:alert(1)">\##(shape)</a>"##)
    }

    func testReferencesOutsideTheFileAreRefused() {
        expect("external", ##"<use href="https://tracker.example/logo.svg#a"/>"## + shape)
        expect("external", ##"<use xlink:href="file:///etc/passwd"/>"## + shape)
        expect("external", ##"<rect width="10" height="10" fill="url(https://tracker.example/a.svg#g)"/>"##)
        expect("external", ##"<rect width="10" height="10" style="fill:URL( 'http://tracker.example/a' )"/>"##)
        expect("external", "<style>@import url(http://tracker.example/a.css);</style>" + shape)
        expect("external", "<style>.a{fill:url(//tracker.example/a)}</style>" + shape)
        expect("external", "<style>.a{cursor:url(//tracker.example/a)}</style>" + shape)
        expect("external", shape, head: #"<?xml-stylesheet href="http://tracker.example/a.css"?>"#)
        expect("unsupported", ##"<rect width="10" height="10" style="fill:u\72l(http://tracker.example/a)"/>"##)
        expect("external", ##"<mask id="a"/><rect width="10" height="10" mask="url(#a&#x600;), url(http://tracker.example/x.svg#m)"/>"##, orUnsupported: true)
        expect("unsupported", ##"<g id="a"/><use href="#%61"/>"## + shape); expect("unsupported", ##"<use href="#gone"/>"## + shape)
    }

    func testEntitiesAreRefused() {
        expect("entities", "&boom;" + shape, head: #"<!DOCTYPE svg [<!ENTITY boom "boom">]>"#)
        expect("entities", shape, head: #"<!DOCTYPE svg [<!ENTITY x SYSTEM "file:///etc/passwd">]>"#)
        expect("entities", ##"<rect width="10" height="10" fill="&colour;"/>"##)
        expect("accepted", shape, head: #"<?xml version="1.0" encoding="UTF-8"?><!DOCTYPE svg PUBLIC "-//W3C//DTD SVG 1.1//EN" "http://www.w3.org/Graphics/SVG/1.1/DTD/svg11.dtd">"#)
    }

    func testTextPicturesAndEffectsAreRefused() {
        expect("text", shape + "<text>Beispiel</text>")
        expect("text", shape + "<text><tspan>Beispiel</tspan></text>")
        expect("text", "<style>@font-face{font-family:x;src:url(data:font/ttf;base64,AAAA)}</style>" + shape)
        expect("accepted", shape + "<text> </text>")
        expect("picture", shape + #"<image href="data:image/png;base64,AAAA" width="1" height="1"/>"#)
        expect("effects", ##"<filter id="f"><feGaussianBlur stdDeviation="2"/></filter><rect width="10" height="10" filter="url(#f)"/>"##)
        expect("effects", ##"<style>.a{filter:url(#f)}</style><rect class="a" width="10" height="10"/>"##)
        expect("accepted", ##"<filter id="f"><feGaussianBlur stdDeviation="2"/></filter>"## + shape)
        expect("unsupported", ##"<rect width="10" height="10" fill="device-cmyk(0 1 1 0)"/>"##)
        expect("unsupported", "<style>g > rect{fill:red}</style>" + shape)
    }

    /// What the browser and the printer would read differently is refused, so the picture on the page is the one on paper.
    func testOnlyValuesEveryoneReadsAlikeAreTaken() {
        for fill in ["#0a6", "#0a6f", "#00AA66", "Red", "none", "currentColor", "rgb(1, 2, 3)", "rgb(0%, 66.667175%, 39.99939%)", "rgba(1,2,3,.5)", "hsl(210, 100%, 50%)"] { expect("accepted", "<rect width=\"10\" height=\"10\" fill=\"\(fill)\"/>") }
        for fill in ["rgb(255 0 0 / 50%)", "rgba(255,0,0,50%)", "hsl(210deg 100% 50%)", "rebeccapurple", "LinkText", "red/*c*/", "red !important", "var(--x)", "#12"] {
            expect("unsupported", "<rect width=\"10\" height=\"10\" fill=\"\(fill)\"/>"); expect("unsupported", "<linearGradient><stop stop-color=\"\(fill)\"/></linearGradient>" + shape)
        }
        expect("unsupported", #"<g font-size="50"><rect width="1em" height="1em"/></g>"#); expect("accepted", #"<rect width="1e1" height="5mm" stroke-dasharray="1,2 3"/>"#)
        expect("unsupported", "<style media=\"(prefers-color-scheme: dark)\">rect{fill:white}</style>" + shape); expect("accepted", "<style media=\"all\">rect{fill:white}</style>" + shape)
        expect("unsupported", #"<circle r="5" pathLength="1" stroke-dasharray=".5"/>"#); expect("accepted", #"<circle r="5" pathLength="1"/>"#)
        expect("unsupported", #"<g systemLanguage="xx"><rect width="1" height="1"/></g>"#)
    }

    /// Small files that would become a lot of work or text. Each has to be refused quickly, because this runs in the server itself.
    func testFilesThatBlowUpAreRefusedQuickly() {
        let started = Date(), many = String(repeating: "<g/>", count: 9000) + shape
        expect("unsupported", "<style>*{fill:\(String(repeating: "A", count: 100_000))}</style>" + many)
        expect("too_complex", "<style>*{fill:red}\(String(repeating: "/**/", count: 400_000))</style>" + many)
        expect("too_complex", "<style>*{\(String(repeating: "fill:red;", count: 200_000))}</style>" + many)
        expect("accepted", "<style>*{\(String(repeating: "fill:red;", count: 10_000))}\(String(repeating: "/**/", count: 9000))</style>" + many)
        expect("too_complex", "<style>\(String(repeating: "a,", count: 50_000))a{fill:red}</style>" + many)
        expect("too_complex", "<style>*{stroke-dasharray:\(String(repeating: "1 ", count: 2000))}</style>" + many)
        XCTAssertLessThan(Date().timeIntervalSince(started), 30)
    }

    func testSizeDepthAndNumberOfElementsAreLimited() {
        expect("size", shape, root: ""); expect("size", shape, root: #"width="100%" height="100%""#)
        expect("size", shape, root: #"viewBox="0 0 0 10""#); expect("size", shape, root: #"viewBox="0 0 nan 10""#); expect("size", shape, root: #"viewBox="0 0 1000 1""#)
        expect("too_complex", String(repeating: "<g>", count: 70) + shape + String(repeating: "</g>", count: 70))
        expect("too_complex", String(repeating: "<g/>", count: InvoiceVectorLogo.maxElements + 1) + shape)
        XCTAssertEqual(code(TestVectors.svg("<!--" + String(repeating: "x", count: InvoiceVectorLogo.maxBytes) + "-->" + shape)), "too_complex")
        // Ten levels of ten copies: small file, ten thousand million squares
        var doubling = ##"<g id="l0">\##(shape)</g>"##
        for i in 1...10 { doubling += ##"<g id="l\##(i)">"## + String(repeating: ##"<use href="#l\##(i - 1)"/>"##, count: 10) + "</g>" }
        expect("too_complex", doubling)
        expect("invalid", ##"<g id="a"><use href="#a"/></g>"## + shape)
    }

    func testDamagedFilesAreRefused() {
        for raw in ["", "<", "<svg", "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 1 1\">", "<html/>", "<svg viewBox=\"0 0 1 1\"><rect/></svg>", "no tag"] { XCTAssertEqual(code(Data(raw.utf8)), "invalid", raw) }
        expect("invalid", "<g><rect></g></rect>"); expect("invalid", "<g/>"); expect("invalid", #"<rect width="1" width="2"/>"#)
        XCTAssertEqual(code(Data([0xFF, 0xFE, 0x3C, 0x00])), "invalid")
        XCTAssertEqual(code(Data([0x1F, 0x8B, 0x08, 0x00])), "invalid", "compressed SVG")
    }

    /// Only the new text is used: style sheets become attributes, notes and foreign elements are gone, the shape comes from `viewBox`.
    func testTheFileIsWrittenAnew() throws {
        let checked = try InvoiceVectorLogo.check(TestVectors.svg(##"""
            <!-- <script> --><metadata><r:RDF xmlns:r="urn:r"><r:x/></r:RDF></metadata><style>/* x */ rect{fill:red} .a{fill:#00f;mix-blend-mode:multiply} #k{opacity:.5}</style>
            <rect id="k" class="a" data-name="&lt;b&gt;" width="10" height="10" style="stroke:none;-inkscape-x:1"/>
            """##, root: #"viewBox="0,0,30 10" width="100mm" height="5mm" id="a&quot;b""#))
        XCTAssertEqual(checked.width, 30); XCTAssertEqual(checked.height, 10)
        XCTAssertEqual(checked.svg, ##"<svg xmlns="http://www.w3.org/2000/svg" height="10" id="i0" viewBox="0 0 30 10" width="30"><rect fill="#00f" height="10" id="i1" opacity=".5" stroke="none" width="10" style="mix-blend-mode:multiply"/></svg>"##)
        XCTAssertEqual(try InvoiceVectorLogo.check(Data(checked.svg.utf8)).svg, checked.svg, "a second look changes nothing")
        let measured = try InvoiceVectorLogo.check(TestVectors.svg(shape, root: #"width="25.4mm" height="2in""#))
        XCTAssertEqual(measured.width, 96, accuracy: 0.01); XCTAssertEqual(measured.height, 192, accuracy: 0.01)
    }

    func testPixelLogosAreCheckedAsBefore() throws {
        XCTAssertEqual(try InvoiceLogo.inspect(TestImages.png(width: 30, height: 10), contentType: "image/png"), .init(contentType: "image/png", width: 30, height: 10))
        XCTAssertEqual(try InvoiceLogo.inspect(TestImages.jpeg(width: 40, height: 20), contentType: "image/jpeg"), .init(contentType: "image/jpeg", width: 40, height: 20))
        XCTAssertThrowsError(try InvoiceLogo.inspect(TestVectors.svg(), contentType: "image/svg+xml"))
    }
}

/// The part with the real tools: poppler, qpdf, Typst.
final class InvoiceVectorLogoToolTests: XCTestCase {
    private func code(_ data: Data, _ type: String = "application/pdf") async -> String {
        do { _ = try await InvoiceLogoTools(tools: RenderFixtures.tools).trace(data, contentType: type); return "accepted" } catch let e as HubError { return e.errors.first?.code ?? "?" } catch { return "\(error)" }
    }

    func testPDFsThatAreNoPlainDrawingAreRefused() async throws {
        try await RenderFixtures.requireTools(qpdf: true)
        let font = "/Font<</F<</Type/Font/Subtype/Type1/BaseFont/Helvetica>>>>"
        let pixel = "<</Type/XObject/Subtype/Image/Width 1/Height 1/ColorSpace/DeviceRGB/BitsPerComponent 8/Length 3>>stream\nabc\nendstream"
        let cases: [(String, Data)] = [
            ("accepted", TestVectors.pdf()), ("accepted", TestVectors.richPDF),
            ("pages", TestVectors.pdf(pages: 2)),
            ("script", TestVectors.pdf(catalog: "/OpenAction<</S/JavaScript/JS(app.alert\\(1\\))>>")),
            ("script", TestVectors.pdf(page: "/AA<</O 5 0 R>>", objects: ["<</S/Launch/F(x)>>"])),
            ("attachment", TestVectors.pdf(catalog: "/Names<</EmbeddedFiles<</Names[(a)5 0 R]>>>>", objects: ["<</Type/Filespec/F(a.txt)/EF<</F 6 0 R>>>>", "<</Type/EmbeddedFile/Length 1>>stream\na\nendstream"])),
            ("form", TestVectors.pdf(page: "/Annots[5 0 R]", catalog: "/AcroForm<</Fields[5 0 R]>>", objects: ["<</Type/Annot/Subtype/Widget/FT/Tx/T(a)/Rect[0 0 9 9]>>"])),
            ("text", TestVectors.pdf("BT /F 40 Tf 10 40 Td (Muster) Tj ET", resources: font)),
            ("text", TestVectors.pdf("BT /F 40 Tf 10 40 Td (Muster) Tj ET", resources: "/Font<</F<</Subtype/Type1/BaseFont/Helvetica>>>>")),
            ("text", TestVectors.pdf("0 0 9 9 re f BT /F 40 Tf 10 40 Td (Muster) Tj ET", resources: "/Font<</F 5 0 R>>", objects: ["<</Type/Font/Subtype/TrueType/BaseFont/Abc/FirstChar 0/LastChar 1/Widths[1 1]/FontDescriptor 6 0 R>>",
                "<</Type/FontDescriptor/FontName/Abc/Flags 32/FontBBox[0 0 1 1]/ItalicAngle 0/Ascent 1/Descent 0/CapHeight 1/StemV 1/FontFile2 7 0 R>>", "<</Length 4>>stream\njunk\nendstream"])),
            ("picture", TestVectors.pdf("q 99 0 0 99 0 0 cm /I Do Q", resources: "/XObject<</I 5 0 R>>", objects: [pixel])),
            ("invalid", Data("%PDF-1.4\nnothing".utf8))]
        for (expected, file) in cases { let found = await code(file); XCTAssertEqual(found, expected, String(decoding: file.prefix(400), as: UTF8.self)) }

        let dir = try RenderFixtures.scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        try TestVectors.pdf().write(to: dir.appendingPathComponent("a.pdf"))
        for password in ["secret", ""] {
            let r = try await ToolProcess.run(RenderFixtures.tools.qpdf, ["--encrypt", password, "owner", "256", "--", "a.pdf", "b\(password).pdf"], workDir: dir, timeout: 30)
            XCTAssertEqual(r.exitCode, 0, r.stderr)
            let found = await code(try Data(contentsOf: dir.appendingPathComponent("b\(password).pdf")))
            XCTAssertEqual(found, "encrypted")
        }
    }

    /// Drawings of all kinds become paths; a picture is found if one should ever slip through.
    func testAcceptedLogosPrintWithoutPixels() async throws {
        try await RenderFixtures.requireTools(qpdf: true)
        let found = await code(TestVectors.rich, "image/svg+xml")
        XCTAssertEqual(found, "accepted")
        XCTAssertTrue(InvoiceLogoTools.hasPixels(Data("<</Type /XObject /Subtype /Image>>".utf8))); XCTAssertFalse(InvoiceLogoTools.hasPixels(TestVectors.richPDF))
    }
}

/// Routes, job, database and object store are real; the worker draws with the real tools.
final class InvoiceVectorLogoTests: InvoiceImportedLayoutTestBase {
    private func withWorker<T>(_ renderer: FakeRenderer = FakeRenderer(), _ body: () async throws -> T) async throws -> T {
        let worker = makeWorkers(app2, renderer), run = Task { await worker.run() }
        do { let r = try await body(); worker.requestShutdown(); await run.value; return r } catch { worker.requestShutdown(); await run.value; throw error }
    }
    private func post(_ s: Setup, _ data: Data, _ type: String, token: String? = nil) async throws -> RenderResp { try await send(s, .POST, "/layouts/logos", data, type: type, token: token) }

    func testUploadShowAndPrint() async throws {
        try await RenderFixtures.requireTools(qpdf: true)
        let s = try await setup(), renderer = FakeRenderer()
        try await withWorker(renderer) {
            for (type, file) in [("image/svg+xml", TestVectors.rich), ("application/pdf", TestVectors.richPDF)] {
                let r = try await post(s, file, type)
                XCTAssertEqual(r.status, .created, "\(r.json)")
                XCTAssertEqual(r.json["content_type"] as? String, type); XCTAssertEqual(r.json["sha256"] as? String, RenderFixtures.sha256(file))
                XCTAssertEqual(r.json["width"] as? Int, 300); XCTAssertEqual(r.json["height"] as? Int, 120)
                let again = try await post(s, file, type)
                XCTAssertEqual(again.status, .created)

                let shown = try await send(s, .GET, "/layouts/logos/\(RenderFixtures.sha256(file))")
                XCTAssertEqual(shown.status, .ok); XCTAssertEqual(shown.headers.first(name: .contentType), "image/svg+xml")
                XCTAssertEqual(shown.headers.first(name: "X-Content-Type-Options"), "nosniff")
                let policy = shown.headers.first(name: "Content-Security-Policy") ?? ""
                XCTAssertTrue(policy.contains("default-src 'none'") && policy.contains("sandbox"), policy)
                XCTAssertEqual(try InvoiceVectorLogo.check(shown.body).svg, String(decoding: shown.body, as: UTF8.self))

                _ = try await send(s, .PATCH, "/layouts/standard", json: ["logo_sha256": RenderFixtures.sha256(file)])
                let before = try await jobsDone()
                _ = try await finalDocument(s)
                try await waitFor("printed") { try await jobsDone() == before + 1 }
                XCTAssertEqual(renderer.layouts.last?.logo, shown.body, "printed is what is shown"); XCTAssertEqual(renderer.layouts.last?.logoFileName, "logo.svg")
            }
        }
        try await aEq(try await count("invoice_logo_checks"), 0, "nothing of the way through the worker stays")
        try await aEq(try await count("invoice_layout_assets"), 2)
    }

    func testRefusedFilesAreNotStored() async throws {
        try await RenderFixtures.requireTools(qpdf: true)
        let s = try await setup()
        // Without a worker: an SVG is read before anything is queued
        for (body, expected) in [("<script/>", "script"), ("<text>Beispiel</text>", "text"), (#"<use href="http://tracker.example/#a"/>"#, "external"), ("<foreignObject/>", "script")] {
            let r = try await post(s, TestVectors.svg(body), "image/svg+xml")
            XCTAssertEqual(r.status, .unprocessableEntity); XCTAssertEqual(issue(r), "logo:" + expected)
        }
        for (data, type) in [(TestVectors.pdf(), "image/svg+xml"), (TestVectors.svg(), "application/pdf"), (TestVectors.svg(), "image/png"), (TestImages.png(), "image/svg+xml")] {
            let r = try await post(s, data, type)
            XCTAssertEqual(issue(r), "logo:type_mismatch", type)
        }
        try await withWorker {
            let r = try await post(s, TestVectors.pdf(pages: 2), "application/pdf")
            XCTAssertEqual(r.status, .unprocessableEntity); XCTAssertEqual(issue(r), "logo:pages")
        }
        for table in ["invoice_layout_assets", "invoice_logo_checks", "files"] { try await aEq(try await count(table), 0, table) }
    }

    /// A worker that gives up (for example one from before this card) ends the wait at once.
    func testWithoutAVerdictNothingIsStored() async throws {
        let s = try await setup()
        let old = JobWorker(db: app2.db(.psql) as! any SQLDatabase, kinds: [InvoicePreviewJob.kind], handlers: [InvoicePreviewJob.kind: InvoicePreviewJob.handler(renderer: FakeRenderer(), storeFactory: Self.store)],
                            leaseSeconds: 30, pollInterval: .milliseconds(50), retryBackoffSeconds: 0, logger: Logger(label: "test.old")), run = Task { await old.run() }
        let r = try await post(s, TestVectors.svg(), "image/svg+xml")
        old.requestShutdown(); await run.value
        XCTAssertEqual(r.status, .serviceUnavailable); XCTAssertEqual(r.json["code"] as? String, "logo_check_unavailable")
        for table in ["invoice_layout_assets", "invoice_logo_checks"] { try await aEq(try await count(table), 0, table) }
    }

    func testRolesAndForeignTenants() async throws {
        let s = try await setup()
        let png = TestImages.png(width: 30, height: 10), sha = try await logo(s, png)
        let own = try await send(s, .GET, "/layouts/logos/\(sha)")
        XCTAssertEqual(own.status, .ok); XCTAssertEqual(own.body, png); XCTAssertEqual(own.headers.first(name: .contentType), "image/png")
        let member = try await addUser("member", handle: "bert", tenant: s.w.tenantA, by: s.w.alice)
        let looked = try await send(s, .GET, "/layouts/logos/\(sha)", token: member.token), sent = try await post(s, TestVectors.svg(), "image/svg+xml", token: member.token)
        XCTAssertEqual(looked.status, .ok); XCTAssertEqual(sent.status, .forbidden)
        let tenantB = (try await call(app1, .POST, "api/v1/tenants", json: ["name": "Zweiter Mandant"], token: s.w.alice.token)).json["id"] as! String
        let carol = try await addUser("owner", handle: "carol", tenant: tenantB, by: s.w.alice)
        try await setModule(tenantB, true, by: carol)
        let foreign = try await send(s, .GET, "/layouts/logos/\(sha)", token: carol.token, tenant: tenantB)
        XCTAssertEqual(foreign.status, .notFound)
        for bad in ["x", String(repeating: "0", count: 64)] { let r = try await send(s, .GET, "/layouts/logos/\(bad)"); XCTAssertEqual(r.status, .notFound) }
    }

    /// Layout files: the vector stays the file it was, in and out again. A picture the hub cannot print leaves its place empty and is named.
    func testLayoutFilesKeepVectorLogos() async throws {
        try await RenderFixtures.requireTools(qpdf: true)
        let s = try await setup()
        try await withWorker {
            for (type, file, kind) in [("application/pdf", TestVectors.richPDF, "pdf"), ("image/svg+xml", TestVectors.rich, "unknown")] {
                let id = try await importedID(s)
                _ = try await post(s, file, type)
                let set = try await send(s, .PATCH, "/layouts/\(id)", json: ["logo_sha256": RenderFixtures.sha256(file)])
                XCTAssertEqual(set.status, .ok, "\(set.json)")
                let exported = try await send(s, .GET, "/layouts/\(id)/export")
                let media = ((exported.json["layout"] as? [String: Any])?["media"] as? [[String: Any]])?.first { $0["id"] as? String == "logo" }
                XCTAssertEqual(media?["kind"] as? String, kind); XCTAssertEqual(media?["data"] as? String, file.base64EncodedString())
                let back = try await importLayout(s, exported.body)
                XCTAssertEqual(back.status, .created, "\(back.json)")
                XCTAssertEqual(params(back)["logo_sha256"] as? String, RenderFixtures.sha256(file)); XCTAssertEqual((params(back)["warnings"] as? [Any])?.count, 0)

                let broken = String(decoding: exported.body, as: UTF8.self).replacingOccurrences(of: file.base64EncodedString(), with: TestVectors.pdf(pages: 2).base64EncodedString())
                let partly = try await importLayout(s, Data(broken.utf8))
                XCTAssertEqual(partly.status, .created, "\(partly.json)"); XCTAssertTrue(params(partly)["logo_sha256"] is NSNull)
                XCTAssertEqual((params(partly)["warnings"] as? [[String: Any]])?.first?["code"] as? String, "picture_not_supported")
            }
        }
    }

    func testAgentUploadsVectorLogos() async throws {
        try await RenderFixtures.requireTools(qpdf: true)
        let s = try await setup()
        let token = (try await call(app1, .POST, "api/v1/auth/api-tokens", json: ["name": "MCP Test", "scopes": ["invoice.layouts.write"], "tenant_id": s.w.tenantA], token: s.w.alice.token)).json["token"] as? String ?? ""
        func update(_ file: Data, _ type: String) async throws -> (failed: Bool, content: [String: Any]) {
            let r = try await call(app1, .POST, "mcp", json: ["jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": ["name": "invoice_update_layout", "arguments": ["layout_id": "standard", "logo_base64": file.base64EncodedString(), "logo_content_type": type]]], token: token)
            let result = r.json["result"] as? [String: Any] ?? [:]
            return (result["isError"] as? Bool ?? true, result["structuredContent"] as? [String: Any] ?? [:])
        }
        try await withWorker {
            for (type, file) in [("image/svg+xml", TestVectors.rich), ("application/pdf", TestVectors.richPDF), ("image/png", TestImages.png())] {
                let r = try await update(file, type)
                XCTAssertFalse(r.failed, "\(r.content)"); XCTAssertEqual(r.content["logo_sha256"] as? String, RenderFixtures.sha256(file))
            }
            for (type, file, expected) in [("image/svg+xml", TestVectors.svg("<text>x</text>"), "logo: text"), ("application/pdf", TestVectors.pdf(pages: 2), "logo: pages")] {
                let r = try await update(file, type)
                XCTAssertTrue(r.failed && "\(r.content)".contains(expected), "\(r.content)")
            }
        }
    }

    func testMigrationRevertsAndAppliesAgain() async throws {
        try await RenderFixtures.requireTools(qpdf: true)
        let s = try await setup(), m = CreateInvoiceVectorLogos(), database = app1.db(.psql)
        try await withWorker { _ = try await post(s, TestVectors.rich, "image/svg+xml") }
        try await m.revert(on: database)
        try await aEq(try await count("information_schema.columns", where: "table_name = 'invoice_layout_assets' AND column_name = 'print_svg'"), 0)
        try await m.prepare(on: database)
        let sha = RenderFixtures.sha256(TestVectors.rich)
        let lost = try await send(s, .GET, "/layouts/logos/\(sha)")
        XCTAssertEqual(lost.status, .notFound)
        try await withWorker { let r = try await post(s, TestVectors.rich, "image/svg+xml"); XCTAssertEqual(r.status, .created) }
        let back = try await send(s, .GET, "/layouts/logos/\(sha)")
        XCTAssertEqual(back.status, .ok, "uploading it again fills the gap")
    }
}
