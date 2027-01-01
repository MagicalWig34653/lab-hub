import Vapor
import Fluent
import SQLKit
import HubCore

// Card 3FC0EF22: articles for agents, with the rights of the page "Artikel". Pure adapters: `InvoiceMasterSpec` holds the rules.

extension InvoiceMCP {
    static let readItems = "invoice.items.read", writeItems = "invoice.items.write"
    static let itemScopes = [readItems, writeItems]

    private static let itemSpec = InvoiceMasterSpec.all.first { $0.segment == "items" }!
    private static let itemFields: Set<String> = ["sku", "name", "description", "unit", "unit_price", "price_includes_tax", "tax_rate", "active"]
    private static let itemProperties = """
        "name":{"type":"string","maxLength":200},"sku":{"type":"string","maxLength":60,"description":"Article number, unique in the company."},
        "description":{"type":"string","maxLength":2000,"description":"Printed below the name when the article is put into a document."},
        "unit":{"type":"string","maxLength":20,"description":"e.g. Stk., Std., Tag, pauschal, m, kg"},
        "unit_price":{"type":"string","description":"Decimal text, e.g. \\"19.90\\"."},
        "price_includes_tax":{"type":"boolean","default":false,"description":"true: unit_price is the gross price."},
        "tax_rate":{"type":"string","description":"Percent, e.g. \\"19\\"."},
        "active":{"type":"boolean","default":true,"description":"false: not offered while writing documents."}
        """
    private static let itemIDSchema = #"{"type":"object","additionalProperties":false,"required":["item_id"],"properties":{"item_id":{"type":"string","format":"uuid"}}}"#

    private static func itemBody(_ a: MCPArguments, excluding: Set<String> = []) throws -> [String: InvoiceJSON] {
        guard let body = try? JSONDecoder().decode([String: InvoiceJSON].self, from: try a.json(excluding: excluding)) else { throw InvoiceError.invalid("body") }
        return body
    }

    static let itemTools: [MCPTool] = [
        MCPTool(name: "invoice_list_items", title: "List articles",
                description: "Articles to put into documents, sorted by name unless sort says otherwise. Filtering and sorting run over all articles; total counts the matches. "
                    + "net_unit_price and gross_unit_price are the price without and with tax: a line of invoice_create_document takes net_unit_price. has_more is true if more articles match.",
                scope: readItems, permission: "invoice.master.read", readOnly: true, inputSchema: """
                {"type":"object","additionalProperties":false,"properties":{"query":{"type":"string","maxLength":200,"description":"Part of the name, article number or description."},
                "active":{"type":"boolean","description":"Only offered (true) or only hidden (false) articles."},
                "unit":{"type":"array","items":{"type":"string"}},"tax_rate":{"type":"array","items":{"type":"string"},"description":"Percent as decimal strings, e.g. 19."},
                "sort":{"type":"string","enum":["name","sku","unit","price","tax"]},"order":{"type":"string","enum":["asc","desc"]},
                "limit":{"type":"integer","minimum":1,"maximum":200,"default":50},"offset":{"type":"integer","minimum":0}}}
                """) { ctx, a in
            try a.only(["query", "active", "unit", "tax_rate", "sort", "order", "limit", "offset"])
            var filter = ItemFilter()
            filter.q = try a.string("query", max: 200, min: 0)
            filter.active = try a.bool("active")
            filter.units = try a.stringList("unit")
            filter.taxRates = try a.stringList("tax_rate")
            return Data(try await InvoiceTables.items(filter, page: try tablePage(a, defaultLimit: 50, maxLimit: 200), tenant: ctx.tenant, on: try sql(ctx.db)).utf8)
        },
        MCPTool(name: "invoice_get_item", title: "Get an article", description: "One article.", scope: readItems, permission: "invoice.master.read", readOnly: true,
                inputSchema: itemIDSchema) { ctx, a in
            try a.only(["item_id"])
            guard let row = try await InvoiceMasterSpec.fetch(itemSpec, tenant: ctx.tenant, id: try a.requiredUUID("item_id"), on: try sql(ctx.db)) else { throw InvoiceError.notFound }
            return Data(row.utf8)
        },
        MCPTool(name: "invoice_create_item", title: "Create an article", description: "Creates an article. Needs name, unit_price and tax_rate.",
                scope: writeItems, permission: "invoice.master.manage", readOnly: false, inputSchema: """
                {"type":"object","additionalProperties":false,"required":["name","unit_price","tax_rate"],"properties":{\(itemProperties)}}
                """) { ctx, a in
            try a.only(itemFields)
            let body = try itemBody(a)
            return Data(try await invoiceTransaction(ctx.db) { s in
                try await itemSpec.create(body, tenant: ctx.tenant, actor: ctx.user, requestID: ctx.requestID, on: s)
            }.utf8)
        },
        MCPTool(name: "invoice_update_item", title: "Change an article",
                description: "Changes only the given fields; an empty text clears sku, description or unit. Documents written before stay unchanged.",
                scope: writeItems, permission: "invoice.master.manage", readOnly: false, inputSchema: """
                {"type":"object","additionalProperties":false,"required":["item_id"],"properties":{"item_id":{"type":"string","format":"uuid"},\(itemProperties)}}
                """) { ctx, a in
            try a.only(itemFields.union(["item_id"]))
            let id = try a.requiredUUID("item_id"), body = try itemBody(a, excluding: ["item_id"])
            return Data(try await invoiceTransaction(ctx.db) { s in
                try await itemSpec.modify(id, body, tenant: ctx.tenant, actor: ctx.user, requestID: ctx.requestID, on: s)
            }.utf8)
        },
        MCPTool(name: "invoice_delete_item", title: "Delete an article",
                description: "Deletes an article for good; ask the person first. Documents keep their lines. An article a stored line still points to cannot be deleted: set active to false instead.",
                scope: writeItems, permission: "invoice.master.manage", readOnly: false, destructive: true, inputSchema: itemIDSchema) { ctx, a in
            try a.only(["item_id"])
            let id = try a.requiredUUID("item_id")
            try await invoiceTransaction(ctx.db) { s in try await itemSpec.remove(id, tenant: ctx.tenant, actor: ctx.user, requestID: ctx.requestID, on: s) }
            return try mcpResult(["result": "deleted"])
        }
    ]
}
