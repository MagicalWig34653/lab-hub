import Fluent
import Foundation
import HubCore

/// Folders and automatic folders for AI clients (card 62A39513): the same services as the web routes.
/// They sort, they do not file: putting a document into a folder stays a proposal (`dms_suggest`, `dms_suggest_many`).
extension DMSMCP {
    static let folderScope = "dms.folders.write"

    private static func fields(_ a: MCPArguments, excluding: Set<String> = []) throws -> [String: DMSJSON] {
        try JSONDecoder().decode([String: DMSJSON].self, from: a.json(excluding: excluding))
    }

    static let folderTools: [MCPTool] = [
        MCPTool(name: "dms_create_folder", title: "Create folder",
                description: "Creates a folder, below parent_id or at the top. Takes effect at once. Ids come from dms_list_folders.",
                scope: folderScope, permission: "dms.folder.manage", readOnly: false, inputSchema: """
                {"type":"object","additionalProperties":false,"required":["name"],"properties":{
                "name":{"type":"string","minLength":1,"maxLength":100},"parent_id":{"type":["string","null"],"format":"uuid"}}}
                """) { ctx, a in
            try a.only(["name", "parent_id"])
            return try mcpResult(try await DMSFolders.create(try fields(a), tenant: ctx.tenant, actor: ctx.user, requestID: ctx.requestID, on: ctx.db))
        },
        MCPTool(name: "dms_update_folder", title: "Rename or move folder",
                description: "Renames a folder or moves it below another one (parent_id null: to the top). What is not sent stays.",
                scope: folderScope, permission: "dms.folder.manage", readOnly: false, inputSchema: """
                {"type":"object","additionalProperties":false,"required":["folder_id"],"properties":{
                "folder_id":{"type":"string","format":"uuid"},"name":{"type":"string","minLength":1,"maxLength":100},"parent_id":{"type":["string","null"],"format":"uuid"}}}
                """) { ctx, a in
            try a.only(["folder_id", "name", "parent_id"])
            return try mcpResult(try await DMSFolders.update(try a.requiredUUID("folder_id"), try fields(a, excluding: ["folder_id"]), tenant: ctx.tenant, actor: ctx.user,
                                                             requestID: ctx.requestID, on: ctx.db))
        },
        MCPTool(name: "dms_delete_folder", title: "Delete folder",
                description: "Deletes a folder and the folders below it; their documents go back to the inbox, no document is deleted. "
                    + "expected_documents must be documents_total of this folder from dms_list_folders, otherwise nothing happens.",
                scope: folderScope, permission: "dms.folder.manage", readOnly: false, destructive: true, inputSchema: """
                {"type":"object","additionalProperties":false,"required":["folder_id","expected_documents"],"properties":{
                "folder_id":{"type":"string","format":"uuid"},"expected_documents":{"type":"integer","minimum":0}}}
                """) { ctx, a in
            try a.only(["folder_id", "expected_documents"])
            guard let expected = try a.int("expected_documents", in: 0...1_000_000) else { throw DMSError.invalid("expected_documents", "required") }
            return try mcpResult(try await DMSFolders.delete(try a.requiredUUID("folder_id"), expected: expected, tenant: ctx.tenant, actor: ctx.user,
                                                             requestID: ctx.requestID, on: ctx.db))
        },
        MCPTool(name: "dms_save_auto_folder", title: "Create or change automatic folder",
                description: "An automatic folder is a saved filter of your user (keys as in dms_list_documents), optionally with subfolders by group_by (year, month, correspondent, kind). "
                    + "Without auto_folder_id it is created (name and filter required); with it, what is not sent stays.",
                scope: folderScope, permission: "dms.document.read", readOnly: false, inputSchema: """
                {"type":"object","additionalProperties":false,"properties":{
                "auto_folder_id":{"type":"string","format":"uuid"},"name":{"type":"string","minLength":1,"maxLength":100},
                "filter":{"type":"object","additionalProperties":{"type":"string"},"maxProperties":24},"group_by":{"type":["string","null"]}}}
                """) { ctx, a in
            try a.only(["auto_folder_id", "name", "filter", "group_by"])
            let body = try fields(a, excluding: ["auto_folder_id"])
            if let id = try a.uuid("auto_folder_id") {
                return try mcpResult(try await DMSAutoFolders.update(id, body, tenant: ctx.tenant, user: ctx.user, requestID: ctx.requestID, on: ctx.db))
            }
            let view = try await DMSSavedViews.create(body, grouped: true, tenant: ctx.tenant, user: ctx.user, requestID: ctx.requestID, on: ctx.db)
            return try mcpResult(try await DMSAutoFolders.load(view.id, tenant: ctx.tenant, user: ctx.user, on: try sql(ctx.db)))
        },
        MCPTool(name: "dms_delete_auto_folder", title: "Delete automatic folder",
                description: "Removes one of your user's saved filters. No document changes.",
                scope: folderScope, permission: "dms.document.read", readOnly: false, destructive: true, inputSchema: """
                {"type":"object","additionalProperties":false,"required":["auto_folder_id"],"properties":{"auto_folder_id":{"type":"string","format":"uuid"}}}
                """) { ctx, a in
            try a.only(["auto_folder_id"])
            let id = try a.requiredUUID("auto_folder_id")
            try await DMSSavedViews.delete(id, tenant: ctx.tenant, user: ctx.user, requestID: ctx.requestID, on: ctx.db)
            return try mcpResult(["deleted": id.uuidString])
        },
    ]
}
