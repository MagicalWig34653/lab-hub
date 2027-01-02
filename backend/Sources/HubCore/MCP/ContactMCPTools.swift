import Foundation
import SQLKit
import Vapor

// Card 19349F2B: contacts (the senders of documents) over MCP: find, add, rename and merge doubles. The same services and rights as the routes;
// there is no deleting.

private struct ContactItem: Encodable { let id: UUID, name: String, kind: String }
private struct ContactList: Encodable { let items: [ContactItem], next_cursor: String? }
private struct ContactAdded: Encodable { let id: UUID, name: String, kind: String, possible_duplicates: [ContactItem]? }

func contactMCPTools() -> [MCPTool] {
    let read = TenantScope.contactRead, write = TenantScope.contactWrite
    let name = #""name":{"type":"string","minLength":1,"maxLength":200}"#
    let id = { (key: String) in "\"\(key)\":{\"type\":\"string\",\"format\":\"uuid\"}" }
    func schema(_ properties: String, required: [String] = []) -> String {
        let list = required.map { "\"\($0)\"" }.joined(separator: ",")
        return "{\"type\":\"object\",\"properties\":{\(properties)},\"required\":[\(list)],\"additionalProperties\":false}"
    }
    return [
        MCPTool(name: "contact_list", title: "List contacts",
                description: "Names and ids of contacts, sorted by name. The query searches names, former names, VAT ids and e-mail addresses.",
                scope: read, permission: read, readOnly: true,
                inputSchema: schema(#""query":{"type":"string","maxLength":200},"cursor":{"type":"string","description":"next_cursor of the previous page."}"#)) { ctx, a in
            try a.only(["query", "cursor"])
            let cursor = try a.string("cursor", max: 400).map { try PageCursor.decode($0) }
            let page = try await ContactService.list(tenant: ctx.tenant, page: HubPageRequest(limit: 50, cursor: cursor), q: try a.string("query", max: 200, min: 0),
                                                     role: nil, kind: nil, sort: .name, on: ctx.db)
            return try mcpResult(ContactList(items: page.items.map { ContactItem(id: $0.id, name: $0.display_name, kind: $0.kind) }, next_cursor: page.next_cursor))
        },
        MCPTool(name: "contact_create", title: "Add a contact",
                description: "Adds a contact that can be chosen as the sender of a document. Look it up with contact_list first.",
                scope: write, permission: "contact.contact.create", readOnly: false,
                inputSchema: schema(name + #","kind":{"type":"string","enum":["organization","person"],"default":"organization"}"#, required: ["name"])) { ctx, a in
            try a.only(["name", "kind"])
            let body = ContactBody(kind: try a.string("kind", max: 20) ?? "organization", display_name: try a.requiredString("name", max: 200), is_correspondent: true)
            let out = try await ContactService.create(tenant: ctx.tenant, actor: ctx.user, fields: try ContactFields(body, creating: true), requestID: ctx.requestID, on: ctx.db)
            return try mcpResult(ContactAdded(id: out.id, name: out.display_name, kind: out.kind,
                                              possible_duplicates: out.duplicates?.map { ContactItem(id: $0.id, name: $0.display_name, kind: out.kind) }))
        },
        MCPTool(name: "contact_rename", title: "Rename a contact",
                description: "Changes the name shown for a contact, on all its documents. Change only what the person asked for.",
                scope: write, permission: write, readOnly: false, inputSchema: schema(id("contact_id") + "," + name, required: ["contact_id", "name"])) { ctx, a in
            try a.only(["contact_id", "name"])
            let body = ContactBody(display_name: try a.requiredString("name", max: 200))
            let out = try await ContactService.update(try a.requiredUUID("contact_id"), tenant: ctx.tenant, actor: ctx.user,
                                                      fields: try ContactFields(body, creating: false), requestID: ctx.requestID, on: ctx.db)
            return try mcpResult(ContactItem(id: out.id, name: out.display_name, kind: out.kind))
        },
        MCPTool(name: "contact_merge", title: "Merge two contacts",
                description: "Merges the double contact source_id into target_id: documents and other links move to the target, which keeps its name. "
                    + "This cannot be undone. Ask the person you work for first and send confirmed=true only after that.",
                scope: write, permission: "contact.contact.merge", readOnly: false, destructive: true,
                inputSchema: schema(id("source_id") + "," + id("target_id") + #","confirmed":{"type":"boolean"}"#, required: ["source_id", "target_id", "confirmed"])) { ctx, a in
            try a.only(["source_id", "target_id", "confirmed"])
            guard try a.bool("confirmed") == true else { throw HubError.invalid("confirmed", "required") }
            return try mcpResult(try await ContactService.merge(source: try a.requiredUUID("source_id"), into: try a.requiredUUID("target_id"),
                                                                tenant: ctx.tenant, actor: ctx.user, requestID: ctx.requestID, on: ctx.db))
        }
    ]
}
