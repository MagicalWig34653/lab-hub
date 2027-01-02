import Foundation
import Vapor
import Fluent
import SQLKit
import HubCore

// Card E17CDF68: the check of a vector logo that needs the tools of the worker (the API image has neither poppler nor Typst). The API puts the file into a
// short-lived row, queues a job and waits for the verdict, so people and agents hear at once what is wrong with a file. The worker turns a PDF into SVG
// paths (Typst takes no PDF into PDF/A), checks the result like any SVG, and prints it once as PDF/A-3: a logo that is accepted never stops an invoice.

protocol InvoiceLogoTracing: Sendable {
    /// The printable SVG of an SVG or PDF. A refusal is a `HubError` for the field `logo`.
    func trace(_ data: Data, contentType: String) async throws -> InvoiceVectorLogo.Checked
}

struct InvoiceLogoTools: InvoiceLogoTracing {
    var tools = InvoiceRenderTools()
    var pdftocairo = "pdftocairo"
    private static let seconds: TimeInterval = 20

    func trace(_ data: Data, contentType: String) async throws -> InvoiceVectorLogo.Checked {
        let dir = URL(fileURLWithPath: tools.tempRoot, isDirectory: true).appendingPathComponent("lh-logo-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: dir) }
        let checked = try InvoiceVectorLogo.check(contentType == "application/pdf" ? try await paths(ofPDF: data, dir) : data)
        try await printOnce(checked.svg, dir)
        return checked
    }

    private func paths(ofPDF data: Data, _ dir: URL) async throws -> Data {
        try data.write(to: dir.appendingPathComponent("in.pdf"))
        let list = try await run("qpdf", tools.qpdf, ["--json=2", "--json-key=encrypt", "--json-key=pages", "--json-key=qpdf", "in.pdf", "in.json"], dir)
        // 3: read with warnings
        guard list.exitCode == 0 || list.exitCode == 3 else { throw InvoiceVectorLogo.refused(list.stderr.contains("password") ? "encrypted" : "invalid") }
        try InvoiceLogoPDF.check(qpdfJSON: try read(dir.appendingPathComponent("in.json"), limit: 64 << 20))
        let drawn = try await run("pdftocairo", pdftocairo, ["-svg", "-f", "1", "-l", "1", "in.pdf", "out.svg"], dir)
        // Poppler leaves out what it cannot read and still ends well; its complaints tell
        let complaints = drawn.stderr.split(whereSeparator: \.isNewline).filter { !$0.hasPrefix("Fontconfig") }.joined(separator: "\n").lowercased()
        if complaints.contains("font") { throw InvoiceVectorLogo.refused("text") }
        guard drawn.exitCode == 0, !complaints.contains("error") else { throw InvoiceVectorLogo.refused("invalid") }
        return try read(dir.appendingPathComponent("out.svg"), limit: InvoiceVectorLogo.maxBytes)
    }

    private func read(_ url: URL, limit: Int) throws -> Data {
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.intValue ?? 0
        guard size > 0 else { throw InvoiceVectorLogo.refused("invalid") }
        guard size <= limit else { throw InvoiceVectorLogo.refused("too_complex") }
        return try Data(contentsOf: url)
    }

    private func printOnce(_ svg: String, _ dir: URL) async throws {
        try Data(svg.utf8).write(to: dir.appendingPathComponent("logo.svg"))
        let page = "#set document(title: \"Logo\", date: auto)\n#set page(width: 100mm, height: 300mm, margin: 10mm)\n#image(\"logo.svg\", width: 60mm, height: 250mm, fit: \"contain\")\n"
        try Data(page.utf8).write(to: dir.appendingPathComponent("main.typ"))
        let printed = try await run("typst", tools.typst, InvoiceRenderer.typstArguments(dir: dir, fontDirectory: tools.fontDirectory, createdAt: 0), dir)
        guard printed.exitCode == 0 else { throw InvoiceVectorLogo.refused("unsupported") }
        let pdf = try Data(contentsOf: dir.appendingPathComponent("out.pdf"))
        if Self.hasPixels(pdf) { throw InvoiceVectorLogo.refused("effects") }
    }

    static func hasPixels(_ pdf: Data) -> Bool { ["/Subtype /Image", "/Subtype/Image"].contains { pdf.range(of: Data($0.utf8)) != nil } }

    private func run(_ name: String, _ tool: String, _ arguments: [String], _ dir: URL) async throws -> ToolProcessResult {
        let r = try await ToolProcess.run(tool, arguments, workDir: dir, timeout: min(tools.timeout, Self.seconds), memoryBytes: tools.memoryBytes, environment: ["HOME": dir.path, "LC_ALL": "C.UTF-8"], inheritEnvironment: false)
        try Task.checkCancellation()
        if r.timedOut { throw InvoiceVectorLogo.refused("too_complex") }
        if r.exitCode == 127 { throw InvoiceRenderError.toolMissing(name) }
        return r
    }
}

/// What a PDF carries besides its drawing, read from the object list of qpdf (streams are not in it).
enum InvoiceLogoPDF {
    /// Codes: `pages`, `encrypted`, `script`, `attachment`, `form`, `external`, `text`, `invalid`.
    static func check(qpdfJSON data: Data) throws {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let pages = root["pages"] as? [Any], let file = root["qpdf"] as? [Any], file.count == 2,
              let objects = file[1] as? [String: Any] else { throw InvoiceVectorLogo.refused("invalid") }
        if (root["encrypt"] as? [String: Any])?["encrypted"] as? Bool == true { throw InvoiceVectorLogo.refused("encrypted") }
        guard pages.count == 1 else { throw InvoiceVectorLogo.refused("pages") }

        func value(_ any: Any?) -> Any? {
            guard let s = any as? String, s.hasSuffix(" R"), let object = objects["obj:" + s] as? [String: Any] else { return any }
            return object["value"] ?? (object["stream"] as? [String: Any])?["dict"]
        }
        func name(_ any: Any?) -> String { value(any) as? String ?? "" }
        func checkFont(_ font: [String: Any]) throws {
            switch name(font["/Subtype"]) {
            case "/Type3": return
            case "/Type0":
                guard let inner = value(font["/DescendantFonts"]) as? [Any], !inner.isEmpty else { throw InvoiceVectorLogo.refused("text") }
                for f in inner where name((value(f) as? [String: Any])?["/Subtype"]) == "/Type0" { throw InvoiceVectorLogo.refused("text") }
                for f in inner { try checkFont(value(f) as? [String: Any] ?? [:]) }
            default:
                let descriptor = value(font["/FontDescriptor"]) as? [String: Any] ?? [:]
                guard ["/FontFile", "/FontFile2", "/FontFile3"].contains(where: { descriptor[$0] != nil }) else { throw InvoiceVectorLogo.refused("text") }
            }
        }
        func visit(_ any: Any, stream: Bool = false) throws {
            if let list = any as? [Any] { for item in list { try visit(item) }; return }
            guard let o = any as? [String: Any] else { return }
            if o["/JS"] != nil || o["/JavaScript"] != nil || o["/AA"] != nil || ["/JavaScript", "/Launch", "/SubmitForm", "/ImportData", "/GoToR", "/GoToE", "/Rendition"].contains(name(o["/S"])) { throw InvoiceVectorLogo.refused("script") }
            if o["/EmbeddedFiles"] != nil || o["/EF"] != nil || ["/FileAttachment", "/RichMedia", "/Screen", "/Movie", "/Sound", "/3D"].contains(name(o["/Subtype"])) { throw InvoiceVectorLogo.refused("attachment") }
            if name(o["/Subtype"]) == "/Widget" || o["/XFA"] != nil { throw InvoiceVectorLogo.refused("form") }
            if let form = value(o["/AcroForm"]) as? [String: Any], (value(form["/Fields"]) as? [Any])?.isEmpty == false { throw InvoiceVectorLogo.refused("form") }
            if stream, o["/F"] != nil { throw InvoiceVectorLogo.refused("external") }
            if name(o["/Type"]) == "/Font" || o["/BaseFont"] != nil { try checkFont(o) }
            // The entries of a resource dictionary are fonts even when they do not say so
            if let fonts = value(o["/Font"]) as? [String: Any] { for font in fonts.values { try checkFont(value(font) as? [String: Any] ?? [:]) } }
            for child in o.values { try visit(child) }
        }
        for object in objects.values {
            guard let o = object as? [String: Any] else { continue }
            if let v = o["value"] { try visit(v) }
            if let d = (o["stream"] as? [String: Any])?["dict"] { try visit(d, stream: true) }
        }
    }
}

enum InvoiceVectorLogoJob {
    /// Runs as a kind of `invoice.preview`: someone is waiting as well, and workers set up before this card take it without a change of their command line.
    struct Payload: Codable, Sendable { let tenant_id: UUID; let logo_check_id: UUID }
    static let ttlSeconds = 300, maxActivePerTenant = 10, waitSeconds = 45.0

    static func run(_ payload: Payload, tracer: any InvoiceLogoTracing, on s: any SQLDatabase) async throws {
        guard let row = try await s.raw("SELECT content_type, input FROM invoice_logo_checks WHERE tenant_id = \(bind: payload.tenant_id) AND id = \(bind: payload.logo_check_id) AND result IS NULL").first() else { return }
        var result: InvoiceVectorLogo.Checked?, problem: String?
        do { result = try await tracer.trace(try row.decode(column: "input", as: Data.self), contentType: try row.decode(column: "content_type", as: String.self)) }
        catch let e as HubError where e.code == "validation_failed" { problem = e.errors.first?.code ?? "invalid" }
        try await s.raw("""
            UPDATE invoice_logo_checks SET result = \(bind: problem ?? "ok"), svg = \(bind: result?.svg), width = \(bind: result?.width), height = \(bind: result?.height)
            WHERE tenant_id = \(bind: payload.tenant_id) AND id = \(bind: payload.logo_check_id)
            """).run()
    }

    /// Queues the check and waits. Without a verdict in time: 503 `logo_check_unavailable`, nothing is stored.
    static func ask(_ data: Data, contentType: String, tenant: UUID, on db: any Database) async throws -> InvoiceVectorLogo.Checked {
        let id = UUID()
        let job = try await invoiceTransaction(db) { s -> UUID in
            try await s.raw("SELECT pg_advisory_xact_lock(hashtextextended(\(bind: "invoice-logo-check:" + tenant.uuidString), 0))").run()
            try await s.raw("DELETE FROM invoice_logo_checks WHERE tenant_id = \(bind: tenant) AND expires_at < now()").run()
            let active = try await s.raw("SELECT count(*)::int AS n FROM invoice_logo_checks WHERE tenant_id = \(bind: tenant)").first()?.decode(column: "n", as: Int.self) ?? 0
            guard active < maxActivePerTenant else { throw HubError(.tooManyRequests, "too_many_requests") }
            let payload = String(decoding: try JSONEncoder().encode(Payload(tenant_id: tenant, logo_check_id: id)), as: UTF8.self)
            let job = try await JobService(s).enqueue(kind: InvoicePreviewJob.kind, payload: payload, priority: InvoicePreviewJob.priority + 1)
            try await s.raw("""
                INSERT INTO invoice_logo_checks (id, tenant_id, content_type, input, expires_at) VALUES (\(bind: id), \(bind: tenant), \(bind: contentType), \(bind: data), now() + make_interval(secs => \(bind: ttlSeconds)))
                """).run()
            return job
        }
        let s = try sql(db)
        do {
            let end = ContinuousClock.now + .seconds(waitSeconds)
            while ContinuousClock.now < end {
                guard let row = try await s.raw("""
                    SELECT c.result, c.svg, c.width::float8 AS width, c.height::float8 AS height, j.state FROM invoice_logo_checks c LEFT JOIN jobs j ON j.id = \(bind: job) WHERE c.tenant_id = \(bind: tenant) AND c.id = \(bind: id)
                    """).first() else { break }
                if let result = try row.decode(column: "result", as: String?.self) {
                    guard result == "ok" else { throw InvoiceVectorLogo.refused(result) }
                    let checked = InvoiceVectorLogo.Checked(svg: try row.decode(column: "svg", as: String.self), width: try row.decode(column: "width", as: Double.self), height: try row.decode(column: "height", as: Double.self))
                    try await forget(id, tenant, on: s)
                    return checked
                }
                // The job ended without a verdict (for example a worker from before this card)
                guard let state = try row.decode(column: "state", as: String?.self), ["queued", "running"].contains(state) else { break }
                try await Task.sleep(for: .milliseconds(200))
            }
            throw HubError(.serviceUnavailable, "logo_check_unavailable", headers: ["Retry-After": "30"])
        } catch {
            try? await forget(id, tenant, on: s)
            throw error
        }
    }

    private static func forget(_ id: UUID, _ tenant: UUID, on s: any SQLDatabase) async throws {
        try await s.raw("DELETE FROM invoice_logo_checks WHERE tenant_id = \(bind: tenant) AND id = \(bind: id)").run()
    }
}
