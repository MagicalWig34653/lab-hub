import Foundation
import HubCore

// Card 46E0D83B: reminders over MCP. Same service and rights as the routes, limited to documents. `dms.read` reads, `dms.suggest` only proposes
// (a person takes it over), `dms.write` sets and postpones like a person. The deadline of a reminder cannot be changed.

private struct MCPReminderResult: Encodable { let reminders: [ReminderItem], suggestions: [ReminderSuggestion], has_more: Bool }

extension DMSMCP {
    static let reminderTools: [MCPTool] = {
        let sources = [DMSDeadlines.source]
        let fields = """
            "document_id":{"type":"string","format":"uuid"},"kind":{"type":"string","enum":["reminder","payment","cancellation","objection","deadline"]},
            "title":{"type":"string","minLength":1,"maxLength":300},"deadline_on":{"type":"string","description":"The fixed deadline, YYYY-MM-DD; not for kind reminder, required for all others."},
            "remind_on":{"type":"string","description":"Day to be reminded, YYYY-MM-DD; required for kind reminder, otherwise the deadline day."}
            """
        let draft = { @Sendable (a: MCPArguments) throws -> ReminderDraft in
            ReminderDraft(recordType: DMSDeadlines.recordType, recordID: try a.requiredUUID("document_id"), kind: try a.requiredString("kind", max: 20),
                          title: try a.requiredString("title", max: 300), deadline: try a.string("deadline_on", max: 10), remind: try a.string("remind_on", max: 10))
        }
        let actor = { @Sendable (ctx: MCPContext) in ReminderActor(tenant: ctx.tenant, user: ctx.user, requestID: ctx.requestID) }
        return [
            MCPTool(name: "dms_list_reminders", title: "List reminders and deadlines",
                    description: "Open reminders of documents by date, and suggestions nobody has decided on (recognised deadlines with the passage found and the calculation, "
                        + "and proposals). Suggestions are not deadlines yet; a person takes them over in LAB hub.",
                    scope: readScope, permission: "dms.document.read", readOnly: true, inputSchema: """
                    {"type":"object","additionalProperties":false,"properties":{"document_id":{"type":"string","format":"uuid"},
                    "done":{"type":"boolean","default":false,"description":"List the ticked off ones instead."},"today":{"type":"string","description":"YYYY-MM-DD, default today."}}}
                    """) { ctx, a in
                try a.only(["document_id", "done", "today"])
                let document = try a.uuid("document_id"), today = try a.string("today", max: 10)
                let type = document == nil ? nil : DMSDeadlines.recordType
                let open = try await Reminders.list(tenant: ctx.tenant, sources: sources, recordType: type, recordID: document,
                                                    done: try a.bool("done") ?? false, today: today, on: ctx.db)
                let proposed = try await Reminders.suggestions(tenant: ctx.tenant, sources: sources, recordType: type, recordID: document, today: today, on: ctx.db)
                return try mcpResult(MCPReminderResult(reminders: open.items, suggestions: proposed.items, has_more: open.has_more || proposed.has_more))
            },
            MCPTool(name: "dms_suggest_reminder", title: "Propose a reminder",
                    description: "Proposes a reminder or deadline for a document. It changes nothing until a person takes it over in LAB hub; say in reason where you found it.",
                    scope: suggestScope, permission: "dms.document.update", readOnly: false, proposesOnly: true, inputSchema: """
                    {"type":"object","additionalProperties":false,"required":["document_id","kind","title","reason"],"properties":{\(fields),
                    "reason":{"type":"string","minLength":1,"maxLength":500,"description":"Shown to the person, in their language."}}}
                    """) { ctx, a in
                try a.only(["document_id", "kind", "title", "deadline_on", "remind_on", "reason"])
                return try mcpResult(try await Reminders.propose(try draft(a), reason: try a.requiredString("reason", max: 500), source: DMSDeadlines.source,
                                                                 actor: actor(ctx), on: ctx.db))
            },
            MCPTool(name: "dms_set_reminder", title: "Set a reminder",
                    description: "Sets a reminder or deadline on a document, at once and without confirmation. Set only what the person asked for; use dms_suggest_reminder for your own findings.",
                    scope: writeScope, permission: "dms.document.update", readOnly: false, inputSchema: """
                    {"type":"object","additionalProperties":false,"required":["document_id","kind","title"],"properties":{\(fields)}}
                    """) { ctx, a in
                try a.only(["document_id", "kind", "title", "deadline_on", "remind_on"])
                return try mcpResult(try await Reminders.create(try draft(a), source: DMSDeadlines.source, actor: actor(ctx), on: ctx.db))
            },
            MCPTool(name: "dms_update_reminder", title: "Postpone or tick off a reminder",
                    description: "Reminds on another day and/or ticks a reminder off. The deadline itself never moves.",
                    scope: writeScope, permission: "dms.document.update", readOnly: false, inputSchema: """
                    {"type":"object","additionalProperties":false,"required":["reminder_id"],"properties":{"reminder_id":{"type":"string","format":"uuid"},
                    "remind_on":{"type":"string","description":"YYYY-MM-DD."},"done":{"type":"boolean"},"rev":{"type":"integer","minimum":1}}}
                    """) { ctx, a in
                try a.only(["reminder_id", "remind_on", "done", "rev"])
                return try mcpResult(try await Reminders.update(try a.requiredUUID("reminder_id"), remind: try a.string("remind_on", max: 10), done: try a.bool("done"),
                                                                rev: try a.int("rev", in: 1...Int(Int32.max)), sources: sources, mayWrite: { _ in true },
                                                                actor: actor(ctx), on: ctx.db))
            }
        ]
    }()
}
