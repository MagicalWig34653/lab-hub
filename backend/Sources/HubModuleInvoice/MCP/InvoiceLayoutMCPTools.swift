import Foundation
import HubCore
import SQLKit

// MCP tools for invoice layouts: thin adapters over `InvoiceLayoutService`, one tool per function of the settings page. Reading needs the scope
// `invoice.layouts.read`, changing `invoice.layouts.write`; the role of the token's owner is checked as for the routes. Changes take effect at once.

enum InvoiceLayoutMCP {
    static let readScope = "invoice.layouts.read", writeScope = "invoice.layouts.write"
    static let scopes = [readScope, writeScope]

    private static let layoutID = #""layout_id":{"type":"string","format":"uuid"}"#
    private static let layoutOrStandard = #""layout_id":{"type":"string","description":"Id of a layout, or \"standard\" for the built-in layout."}"#

    private static let kindProperty = #""document_kind":{"type":"string","enum":["quote","order_confirmation","delivery_note","invoice","credit_note"]}"#

    private static func binary(_ a: MCPArguments, _ key: String, maxBytes: Int) throws -> Data? {
        guard let text = try a.string(key, max: MCP.maxBodyBytes) else { return nil }
        guard let data = Data(base64Encoded: text) else { throw InvoiceError.invalid(key) }
        guard data.count <= maxBytes else { throw InvoiceError.invalid(key, "too_large") }
        return data
    }

    static func tools(_ service: InvoiceLayoutService) -> [MCPTool] {
        @Sendable func caller(_ c: MCPContext) -> InvoiceLayoutService.Caller { .init(tenant: c.tenant, user: c.user, requestID: c.requestID, db: c.db) }

        func tool(_ name: String, _ title: String, _ description: String, reads: Bool = false, permission: String? = nil, destructive: Bool = false, required: [String] = [], properties: [String] = [],
                  _ keys: Set<String>, run: @escaping @Sendable (InvoiceLayoutService.Caller, MCPArguments) async throws -> String) -> MCPTool {
            MCPTool(name: name, title: title, description: description, scope: reads ? readScope : writeScope, permission: permission ?? (reads ? "invoice.master.read" : "invoice.master.manage"),
                    readOnly: reads, destructive: destructive,
                    inputSchema: "{\"type\":\"object\",\"additionalProperties\":false,\"required\":[\(required.map { "\"\($0)\"" }.joined(separator: ","))],\"properties\":{\(properties.joined(separator: ","))}}") { context, a in
                try a.only(keys)
                return Data(try await run(caller(context), a).utf8)
            }
        }

        return [
            tool("invoice_list_layouts", "List invoice layouts",
                 "All invoice layouts of the tenant, which document kind and number series use which one (assignments), and the fonts it uploaded. "
                    + "A layout whose params name a document_kind prints that kind only. is_default marks the layout used for new invoices; without one the standard layout is used. "
                    + "standard is the built-in layout with the logo of the tenant (logo_sha256). "
                    + "For imported layouts params names the logo, the fonts by area (letterhead or document) and warnings about parts that cannot be printed.", reads: true, []) { c, _ in
                let s = try sql(c.db)
                let layouts = try await InvoiceLayouts.list(tenant: c.tenant, on: s), fonts = try await service.listFonts(c), standard = try await InvoiceLayouts.standard(tenant: c.tenant, on: s)
                // Lists are finished JSON objects with `items`
                let assignments = try await InvoiceLayouts.assignments(tenant: c.tenant, on: s)
                return "{\"standard\":\(standard),\"items\":\(try items(layouts)),\"assignments\":\(try items(assignments)),\"fonts\":\(try items(fonts))}"
            },
            tool("invoice_import_layout", "Import an invoice layout", "Adds a layout from the content of a .taxlayout file. It is not used until it is set as default. A name already taken gets a number.",
                 required: ["file"], properties: [#""file":{"type":"string","description":"The whole .taxlayout file as text (JSON)."}"#], ["file"]) { c, a in
                guard let file = try a.string("file", max: MCP.maxBodyBytes) else { throw InvoiceError.invalid("file", "required") }
                return try await service.importFile(Data(file.utf8), c)
            },
            tool("invoice_update_layout", "Change an invoice layout",
                 "Renames a layout, puts in or removes the logo, or chooses fonts. Finished invoices keep the look they had. For the built-in layout (layout_id \"standard\") only the logo can be changed, fonts only for imported layouts.",
                 required: ["layout_id"], properties: [layoutOrStandard, #""name":{"type":"string","maxLength":100}"#,
                    #""logo_base64":{"type":"string","description":"SVG or PDF with one page is best: it stays sharp at every size. Text in it must be converted to paths; no scripts, links, pictures or filters inside. PNG or JPEG in RGB (not CMYK) work too, at most 6000 x 6000 pixels. At most 4 MB (SVG 2 MB)."},"logo_content_type":{"type":"string","enum":["image/svg+xml","application/pdf","image/png","image/jpeg"]},"remove_logo":{"type":"boolean"}"#,
                    #""fonts":{"type":"array","maxItems":100,"items":{"type":"object","additionalProperties":false,"required":["area","name"],"properties":{"area":{"type":"string","enum":["letterhead","document"]},"name":{"type":"string","description":"Font name from params.fonts."},"sha256":{"type":"string","description":"An uploaded font; leave out for the free substitute."}}}}"#],
                 ["layout_id", "name", "logo_base64", "logo_content_type", "remove_logo", "fonts"]) { c, a in
                let standard = try a.string("layout_id", max: 36) == "standard"
                let id = standard ? nil : try a.requiredUUID("layout_id")
                var name: String?
                if let raw = try a.string("name", max: 200) {
                    guard let clean = InvoiceLayouts.cleanName(raw) else { throw InvoiceError.invalid("name") }
                    name = clean
                }
                let picture = try binary(a, "logo_base64", maxBytes: InvoiceLogo.maxBytes), remove = try a.bool("remove_logo") ?? false
                guard picture == nil || !remove else { throw InvoiceError.invalid("remove_logo") }
                let fonts = try a.objects("fonts", maxCount: 100)?.map { o -> InvoiceLayoutService.FontChange in
                    guard Set(o.keys).isSubset(of: ["area", "name", "sha256"]), let area = (o["area"] as? String).flatMap(InvoicePositionalLayout.FontArea.init), let font = o["name"] as? String,
                          o["sha256"] == nil || o["sha256"] is String else { throw InvoiceError.invalid("fonts") }
                    return .init(use: .init(area: area, name: font), sha256: o["sha256"] as? String)
                } ?? []
                guard name != nil || picture != nil || remove || !fonts.isEmpty else { throw InvoiceError.invalid("layout_id", "nothing_to_change") }
                if standard, name != nil { throw InvoiceError.invalid("name", "standard_layout") }
                if standard, !fonts.isEmpty { throw InvoiceError.invalid("fonts", "standard_layout") }
                var logo = remove ? InvoiceLayoutService.Change<String>.set(nil) : .keep
                if let picture {
                    guard let type = try a.string("logo_content_type", max: 20), InvoiceLogo.types.contains(type) else { throw InvoiceError.invalid("logo_content_type") }
                    _ = try await service.uploadPicture(picture, contentType: type, c)
                    logo = .set(InvoiceValidation.sha256([picture]))
                }
                guard let id else {
                    guard case .set(let sha) = logo else { throw InvoiceError.invalid("layout_id", "nothing_to_change") }
                    return try await service.setStandardLogo(sha, c)
                }
                return try await service.update(id, name: name, logo: logo, fonts: fonts, c)
            },
            tool("invoice_preview_layout", "Preview an invoice layout",
                 "Starts a sample invoice with invented data in this layout. Fetch it with invoice_get_layout_preview after a few seconds; it is kept for 15 minutes.",
                 reads: true, required: ["layout_id"], properties: [layoutOrStandard], ["layout_id"]) { c, a in
                if try a.string("layout_id", max: 36) == "standard" { return try await service.previewStandard(c) }
                return try await service.preview(try a.requiredUUID("layout_id"), c)
            },
            tool("invoice_get_layout_preview", "Get the preview of an invoice layout", "status is pending, failed or done; done comes with the PDF (pdf_base64).", reads: true, permission: "invoice.document.read",
                 required: ["preview_id"], properties: [#""preview_id":{"type":"string","format":"uuid"}"#], ["preview_id"]) { c, a in
                do {
                    let (pdf, _) = try await InvoicePreviewJob.loadPDF(try a.requiredUUID("preview_id"), tenant: c.tenant, report: false, on: try sql(c.db))
                    return "{\"status\":\"done\",\"pdf_base64\":\"\(pdf.base64EncodedString())\"}"
                } catch let e as HubError where e.code == "render_pending" { return #"{"status":"pending"}"#
                } catch let e as HubError where e.code == "render_failed" { return #"{"status":"failed"}"# }
            },
            tool("invoice_set_default_layout", "Choose the layout for new documents", "New documents of document_kind (default invoice) use this layout from now on. A layout made for another kind is refused. "
                     + "A layout chosen in the app for one number series stays in force for that series.",
                 required: ["layout_id"], properties: [layoutOrStandard, kindProperty], ["layout_id", "document_kind"]) { c, a in
                try await service.setDefault(try a.string("layout_id", max: 36) == "standard" ? nil : try a.requiredUUID("layout_id"), kind: try a.string("document_kind", max: 40) ?? "invoice", c)
            },
            tool("invoice_duplicate_layout", "Duplicate a layout for a document kind",
                 "Copies a layout for documents of one kind and rewrites its title. Texts and columns that do not fit the kind are hidden and named in adjustments "
                     + "(a delivery note shows no prices, a quote asks for no payment). The copy is not used until it is set with invoice_set_default_layout.",
                 required: ["layout_id", "document_kind"], properties: [layoutID, kindProperty, #""name":{"type":"string","maxLength":100}"#], ["layout_id", "document_kind", "name"]) { c, a in
                var name: String?
                if let raw = try a.string("name", max: 200) {
                    guard let clean = InvoiceLayouts.cleanName(raw) else { throw InvoiceError.invalid("name") }
                    name = clean
                }
                return try await service.duplicate(try a.requiredUUID("layout_id"), kind: try a.requiredString("document_kind", max: 40), name: name, c)
            },
            tool("invoice_export_layout", "Export an invoice layout", "The imported layout as the text of a .taxlayout file.", reads: true, required: ["layout_id"], properties: [layoutID], ["layout_id"]) { c, a in
                let (name, file) = try await service.export(try a.requiredUUID("layout_id"), c)
                return String(decoding: try JSONEncoder().encode(["name": name, "file": String(decoding: file, as: UTF8.self)]), as: UTF8.self)
            },
            tool("invoice_delete_layout", "Delete an invoice layout", "Removes the layout for good. If it was the default, new invoices use the standard layout. Finished invoices keep their look.", destructive: true,
                 required: ["layout_id"], properties: [layoutID], ["layout_id"]) { c, a in
                try await service.delete(try a.requiredUUID("layout_id"), c)
                return #"{"deleted":true}"#
            },
            tool("invoice_add_layout_font", "Upload a font for invoice layouts",
                 "Adds a font file of the tenant (TTF or OTF, at most 5 MB). Its licence must allow storing it on a server and embedding it in PDFs; files from Adobe Fonts do not.",
                 required: ["font_base64"], properties: [#""font_base64":{"type":"string"}"#], ["font_base64"]) { c, a in
                guard let font = try binary(a, "font_base64", maxBytes: InvoiceLayoutFont.maxBytes) else { throw InvoiceError.invalid("font_base64", "required") }
                return try await service.uploadFont(font, c)
            },
            tool("invoice_delete_layout_font", "Delete an uploaded font", "Removes the font file for good. Refused while a layout uses it.", destructive: true,
                 required: ["sha256"], properties: [#""sha256":{"type":"string"}"#], ["sha256"]) { c, a in
                try await service.deleteFont(try a.requiredString("sha256", max: 64), c)
                return #"{"deleted":true}"#
            }
        ]
    }

    private static func items(_ json: String) throws -> String {
        let object = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any]
        return String(decoding: try JSONSerialization.data(withJSONObject: object?["items"] ?? [Any](), options: [.withoutEscapingSlashes]), as: UTF8.self)
    }
}
