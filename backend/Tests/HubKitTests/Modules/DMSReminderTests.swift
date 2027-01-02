import XCTVapor
import Fluent
import SQLKit
@testable import HubCore
@testable import HubKit
@testable import HubModuleDMS

// Card 46E0D83B: deadlines and reminders. A reminder belongs to a document (later also invoices and orders); "remind me later" moves only
// the reminder, never the deadline. Recognised deadlines are only suggestions, with the passage found and the calculation, until a person decides.
// All data is invented.
class DMSReminderTestBase: DMSTestBase {
    static let today = "2027-01-02"

    static let contract = """
    Mobilfunkvertrag
    zwischen Musterfunk GmbH und Robin Beispiel
    Vertragsnummer: MF-2025-17
    § 1 Leistung
    Der Anbieter stellt den Anschluss bereit.
    § 2 Laufzeit und Kündigung
    Vertragsbeginn: 01.05.2025
    Laufzeit: 24 Monate
    Kündigungsfrist: 4 Wochen zum Ende der Laufzeit
    Unterschrift Kunde
    """

    func reminders(_ tenant: String) -> String { "api/v1/tenants/\(tenant)/reminders" }

    func document(_ w: World, _ seed: String, title: String, text: String? = nil, tenant: String? = nil, by: TestSession? = nil) async throws -> String {
        let t = tenant ?? w.tenantA
        let r = try await upload(by ?? w.alice, t, pdf(seed), query: "title=\(title)")
        XCTAssertEqual(r.status, .created, "\(r.json)")
        let id = r.json["id"] as! String
        if let text {
            let database: any Database = app1.db(.psql)
            let docID = UUID(uuidString: id)!, tenantID = UUID(uuidString: t)!
            _ = try await DMSTexts.add(document: docID, tenant: tenantID, engine: "test", lang: "de", text: text, on: database)
            _ = try await DMSExtraction.run(document: docID, tenant: tenantID, text: text, rerun: true, on: database)
        }
        return id
    }

    func create(_ w: World, _ doc: String, kind: String = "cancellation", deadline: String? = "2027-04-02", remind: String? = "2027-03-19",
                title: String = "Mobilfunkvertrag kündigen", as s: TestSession? = nil, tenant: String? = nil) async throws -> Resp {
        var body: [String: Any] = ["record_type": "dms.document", "record_id": doc, "kind": kind, "title": title]
        if let deadline { body["deadline_on"] = deadline }
        if let remind { body["remind_on"] = remind }
        return try await call(app1, .POST, reminders(tenant ?? w.tenantA), json: body, token: (s ?? w.alice).token)
    }

    func list(_ w: World, _ query: String = "", as s: TestSession? = nil, via: Application? = nil) async throws -> [[String: Any]] {
        let r = try await call(via ?? app1, .GET, reminders(w.tenantA) + "?today=\(Self.today)" + query, token: (s ?? w.alice).token)
        XCTAssertEqual(r.status, .ok, "\(r.json)")
        return r.json["items"] as? [[String: Any]] ?? []
    }

    func patch(_ w: World, _ id: String, _ body: [String: Any], as s: TestSession? = nil) async throws -> Resp {
        try await call(app1, .PATCH, reminders(w.tenantA) + "/\(id)", json: body, token: (s ?? w.alice).token)
    }

    func remove(_ w: World, _ id: String, as s: TestSession? = nil) async throws -> Resp {
        try await call(app1, .DELETE, reminders(w.tenantA) + "/\(id)", token: (s ?? w.alice).token)
    }

    func suggestions(_ w: World, _ doc: String? = nil, today: String = DMSReminderTestBase.today) async throws -> [[String: Any]] {
        let only = doc.map { "&record_type=dms.document&record_id=\($0)" } ?? ""
        let r = try await call(app1, .GET, reminders(w.tenantA) + "/suggestions?today=\(today)" + only, token: w.alice.token)
        XCTAssertEqual(r.status, .ok, "\(r.json)")
        return r.json["items"] as? [[String: Any]] ?? []
    }

    func decide(_ w: World, _ doc: String, _ key: String, _ decision: String, remind: String? = nil, today: String = DMSReminderTestBase.today) async throws -> Resp {
        var body: [String: Any] = ["record_type": "dms.document", "record_id": doc, "key": key, "decision": decision]
        if let remind { body["remind_on"] = remind }
        return try await call(app1, .POST, reminders(w.tenantA) + "/suggestions/decide?today=\(today)", json: body, token: w.alice.token)
    }

    func steps(_ suggestion: [String: Any]) -> [String] {
        let evidence = suggestion["evidence"] as? [String: Any] ?? [:]
        return (evidence["steps"] as? [[String: Any]] ?? []).map { "\($0["label"] as? String ?? ""): \($0["value"] as? String ?? "")" }
    }

    func secondTenant(_ w: World) async throws -> (String, TestSession) {
        let b = (try await call(app1, .POST, "api/v1/tenants", json: ["name": "Zweiter Mandant"], token: w.alice.token)).json["id"] as! String
        let carol = try await addUser("owner", handle: "carol", tenant: b, by: w.alice)
        try await setModule(b, true, by: carol)
        return (b, carol)
    }
}

final class DMSReminderTests: DMSReminderTestBase {

    func testPostponingMovesOnlyTheReminder() async throws {
        let w = try await world()
        let doc = try await document(w, "r-1", title: "Mobilfunkvertrag")
        let made = try await create(w, doc)
        XCTAssertEqual(made.status, .created, "\(made.json)")
        let id = try XCTUnwrap(made.json["id"] as? String)

        let moved = try await patch(w, id, ["remind_on": "2027-03-26"])
        XCTAssertEqual(moved.status, .ok, "\(moved.json)")
        // read from the second instance: nothing is held in memory
        let items = try await list(w, via: app2)
        XCTAssertEqual(items.count, 1)
        XCTAssertEqual(items.first?["deadline_on"] as? String, "2027-04-02", "the deadline never moves")
        XCTAssertEqual(items.first?["remind_on"] as? String, "2027-03-26")
        XCTAssertEqual(items.first?["date"] as? String, "2027-04-02", "the list is ordered by the deadline")
        XCTAssertEqual(items.first?["group"] as? String, "later")
        XCTAssertEqual(items.first?["record_title"] as? String, "Mobilfunkvertrag")

        // there is no way to change the deadline by an update, and it is not silently ignored
        let sneaky = try await patch(w, id, ["deadline_on": "2027-05-01"])
        XCTAssertEqual(sneaky.status, .unprocessableEntity, "\(sneaky.json)")
        try await aEq((try await list(w)).first?["deadline_on"] as? String, "2027-04-02")

        // a stale revision changes nothing
        let stale = try await patch(w, id, ["remind_on": "2027-03-27", "rev": 1])
        XCTAssertEqual(stale.status, .preconditionFailed, "\(stale.json)")

        // done leaves the open list and can be undone
        try await aEq((try await patch(w, id, ["done": true])).status, .ok)
        try await aEq(try await list(w).count, 0)
        try await aEq(try await list(w, "&done=true").count, 1)
        try await aEq((try await patch(w, id, ["done": false])).status, .ok)
        try await aEq(try await list(w).count, 1)

        try await aEq((try await remove(w, id)).status, .noContent)
        try await aEq(try await list(w).count, 0)
    }

    func testPlainRemindersAndGroups() async throws {
        let w = try await world()
        let doc = try await document(w, "r-2", title: "Reisepass")
        try await aEq((try await create(w, doc, kind: "reminder", deadline: "2027-02-01", remind: "2027-01-10")).status, .unprocessableEntity)
        try await aEq((try await create(w, doc, kind: "reminder", deadline: nil, remind: nil)).status, .unprocessableEntity)
        try await aEq((try await create(w, doc, kind: "payment", deadline: nil, remind: "2027-01-10")).status, .unprocessableEntity)
        try await aEq((try await create(w, doc, kind: "reminder", deadline: nil, remind: "2027-02-30")).status, .unprocessableEntity)
        try await aEq((try await create(w, doc, title: "  ")).status, .unprocessableEntity)

        try await aEq((try await create(w, doc, kind: "reminder", deadline: nil, remind: "2027-02-10", title: "Später dran")).status, .created)
        try await aEq((try await create(w, doc, kind: "payment", deadline: "2026-12-28", remind: nil, title: "Rechnung zahlen")).status, .created)
        try await aEq((try await create(w, doc, kind: "reminder", deadline: nil, remind: "2027-01-04", title: "Nachfragen")).status, .created)
        let items = try await list(w)
        XCTAssertEqual(items.compactMap { $0["title"] as? String }, ["Rechnung zahlen", "Nachfragen", "Später dran"])
        XCTAssertEqual(items.compactMap { $0["group"] as? String }, ["overdue", "soon", "later"])
        XCTAssertEqual(items.first?["remind_on"] as? String, "2026-12-28", "without a reminder date the deadline day is used")
        XCTAssertTrue(items[1]["deadline_on"] is NSNull || items[1]["deadline_on"] == nil)
    }

    func testRecognisedCancellationIsOnlyASuggestionWithPassageAndCalculation() async throws {
        let w = try await world()
        let doc = try await document(w, "r-3", title: "Mobilfunkvertrag", text: Self.contract)
        var found = try await suggestions(w, doc)
        XCTAssertEqual(found.count, 1, "\(found)")
        let s = try XCTUnwrap(found.first)
        XCTAssertEqual(s["kind"] as? String, "cancellation")
        XCTAssertEqual(s["deadline_on"] as? String, "2027-04-02")
        XCTAssertEqual(s["remind_on"] as? String, "2027-03-19")
        XCTAssertEqual(s["source"] as? String, "document")
        let evidence = try XCTUnwrap(s["evidence"] as? [String: Any])
        XCTAssertTrue((evidence["excerpt"] as? String ?? "").contains("4 Wochen"), "\(evidence)")
        XCTAssertEqual(steps(s), ["Beginn: 01.05.2025", "Laufzeit: 24 Monate, endet am 30.04.2027", "Kündigungsfrist: 4 Wochen vor dem Ende", "Letzter Tag: 02.04.2027"])
        try await aEq(try await list(w).count, 0, "nothing is taken over by itself")
        try await aEq(try await suggestions(w).count, 1, "also in the overview of the tenant")

        let key = try XCTUnwrap(s["key"] as? String)
        let taken = try await decide(w, doc, key, "accept", remind: "2027-03-05")
        XCTAssertEqual(taken.status, .created, "\(taken.json)")
        XCTAssertEqual(taken.json["deadline_on"] as? String, "2027-04-02")
        XCTAssertEqual(taken.json["remind_on"] as? String, "2027-03-05")
        XCTAssertNotNil((taken.json["evidence"] as? [String: Any])?["steps"], "the calculation stays with the reminder")
        try await aEq(try await suggestions(w, doc).count, 0)
        try await aEq((try await decide(w, doc, key, "accept")).status, .notFound, "decided once")

        // undo: deleting the reminder brings the suggestion back
        try await aEq((try await remove(w, try XCTUnwrap(taken.json["id"] as? String))).status, .noContent)
        try await aEq(try await suggestions(w, doc).count, 1)

        let dropped = try await decide(w, doc, key, "dismiss")
        XCTAssertEqual(dropped.status, .ok, "\(dropped.json)")
        try await aEq(try await suggestions(w, doc).count, 0)
        try await aEq(try await list(w).count, 0)
        try await aEq((try await remove(w, try XCTUnwrap(dropped.json["id"] as? String))).status, .noContent)
        found = try await suggestions(w, doc)
        XCTAssertEqual(found.count, 1)
        try await aEq((try await decide(w, doc, "cancellation:2030-01-01", "accept")).status, .notFound, "only what was really found")
    }

    func testARenewingContractBringsTheNextDeadlineAndNothingIsGuessed() async throws {
        let w = try await world()
        let renewing = try await document(w, "r-4", title: "Wartungsvertrag",
            text: Self.contract + "\nDer Vertrag verlängert sich jeweils um 12 Monate, wenn er nicht gekündigt wird.\n")
        let next = try await suggestions(w, renewing, today: "2027-04-10")
        XCTAssertEqual(next.first?["deadline_on"] as? String, "2028-04-02", "\(next)")
        XCTAssertTrue(steps(next.first ?? [:]).contains("Verlängerung: um 12 Monate bis 30.04.2028"), "\(next)")

        let unknown = try await document(w, "r-5", title: "Pachtvertrag", text: Self.contract + "\nDer Vertrag verlängert sich automatisch.\n")
        try await aEq(try await suggestions(w, unknown, today: "2027-04-10").count, 0, "no length of the renewal, no next date")
        let fixed = try await document(w, "r-6", title: "Leihvertrag", text: Self.contract)
        try await aEq(try await suggestions(w, fixed, today: "2027-04-10").count, 0, "ended")
        let noNotice = try await document(w, "r-7", title: "Rahmenvertrag",
            text: Self.contract.replacingOccurrences(of: "Kündigungsfrist: 4 Wochen zum Ende der Laufzeit\n", with: ""))
        try await aEq(try await suggestions(w, noNotice).count, 0, "no notice period, no last day")
    }

    func testObjectionAndPaymentSuggestions() async throws {
        let w = try await world()
        let notice = try await document(w, "r-8", title: "Abfallbescheid",
            text: "Stadt Beispielhausen\nBescheid vom 05.01.2027\nGebührenbescheid über Abfallgebühren\nEinspruchsfrist bis 08.02.2027\n")
        let bill = try await document(w, "r-9", title: "Stromrechnung",
            text: "Rechnung Nr. 7\nStadtwerke Muster GmbH\nRechnungsdatum 02.01.2027\nGesamtbetrag 91,20 €\nFällig am 13.01.2027\n")
        let objection = try await suggestions(w, notice)
        XCTAssertEqual(objection.map { "\($0["kind"] as? String ?? "") \($0["deadline_on"] as? String ?? "")" }, ["objection 2027-02-08"])
        let payment = try await suggestions(w, bill)
        XCTAssertEqual(payment.map { "\($0["kind"] as? String ?? "") \($0["deadline_on"] as? String ?? "")" }, ["payment 2027-01-13"])
        XCTAssertEqual(payment.first?["remind_on"] as? String, "2027-01-02", "never a reminder day in the past")
        try await aEq(try await suggestions(w, bill, today: "2027-01-14").count, 0, "a deadline that is over is not suggested")
        try await aEq(try await suggestions(w).count, 2)
    }

    func testAnotherTenantSeesAndChangesNothing() async throws {
        let w = try await world()
        let (tb, carol) = try await secondTenant(w)
        let doc = try await document(w, "r-10", title: "Mobilfunkvertrag", text: Self.contract)
        let made = try await create(w, doc)
        let id = try XCTUnwrap(made.json["id"] as? String)

        let foreign = try await call(app1, .GET, reminders(w.tenantA), token: carol.token)
        XCTAssertEqual(foreign.status, .notFound)
        let own = try await call(app1, .GET, reminders(tb), token: carol.token)
        XCTAssertEqual((own.json["items"] as? [Any])?.count, 0, "\(own.json)")
        let ownSuggestions = try await call(app1, .GET, reminders(tb) + "/suggestions?today=\(Self.today)", token: carol.token)
        XCTAssertEqual((ownSuggestions.json["items"] as? [Any])?.count, 0, "\(ownSuggestions.json)")
        // the id of tenant A used inside tenant B
        try await aEq((try await call(app1, .PATCH, reminders(tb) + "/\(id)", json: ["remind_on": "2027-01-09"], token: carol.token)).status, .notFound)
        try await aEq((try await call(app1, .DELETE, reminders(tb) + "/\(id)", token: carol.token)).status, .notFound)
        try await aEq((try await create(w, doc, as: carol, tenant: tb)).status, .notFound, "a document of A")
        let probe = try await call(app1, .GET, reminders(tb) + "/suggestions?record_type=dms.document&record_id=\(doc)", token: carol.token)
        XCTAssertEqual(probe.status, .notFound)
        try await aEq(try await list(w).first?["remind_on"] as? String, "2027-03-19")
        try await aEq((try await call(app1, .GET, reminders(w.tenantA) + "?record_type=invoice.document&record_id=\(doc)", token: w.alice.token)).status, .unprocessableEntity,
                      "unknown kind of record")
    }

    func testRightsAndModuleSwitch() async throws {
        let w = try await world()
        let doc = try await document(w, "r-11", title: "Mobilfunkvertrag", text: Self.contract)
        let made = try await create(w, doc)
        let id = try XCTUnwrap(made.json["id"] as? String)
        let advisor = try await addUser("tax_advisor", handle: "berater", tenant: w.tenantA, by: w.alice)
        let viewer = try await addUser("customer_viewer", handle: "kunde", tenant: w.tenantA, by: w.alice)

        try await aEq(try await list(w, as: advisor).count, 1)
        try await aEq((try await create(w, doc, as: advisor)).status, .forbidden)
        try await aEq((try await patch(w, id, ["remind_on": "2027-01-09"], as: advisor)).status, .forbidden)
        try await aEq((try await remove(w, id, as: advisor)).status, .forbidden)
        try await aEq((try await call(app1, .GET, reminders(w.tenantA), token: viewer.token)).status, .forbidden)
        try await aEq((try await call(app1, .GET, reminders(w.tenantA), token: "nonsense")).status, .unauthorized)

        try await setModule(w.tenantA, false, by: w.alice)
        try await aEq(try await list(w).count, 0, "documents of a switched off module do not show")
        try await aEq(try await suggestions(w).count, 0)
        try await aEq((try await create(w, doc)).status, .notFound)
        try await setModule(w.tenantA, true, by: w.alice)
        try await aEq(try await list(w).count, 1)
    }

    func testTrashedDocumentsHideAndPurgeRemoves() async throws {
        let w = try await world()
        let doc = try await document(w, "r-12", title: "Alter Vertrag", text: Self.contract)
        try await aEq((try await create(w, doc)).status, .created)
        let trashed = try await call(app1, .POST, base(w.tenantA) + "/documents/\(doc)/trash", json: ["reason": "Test"], token: w.alice.token)
        XCTAssertEqual(trashed.status, .ok, "\(trashed.json)")
        try await aEq(try await list(w).count, 0)
        try await aEq(try await suggestions(w).count, 0)
        let purged = try await raw(app1, .POST, base(w.tenantA) + "/documents/\(doc)/purge", token: w.alice.token)
        XCTAssertLessThan(purged.status.code, 300, "\(purged.json)")
        try await aEq(try await count("reminders"), 0, "nothing of a purged document stays")
    }
}

final class DMSReminderMCPTests: DMSReminderTestBase {

    func token(_ w: World, _ scopes: [String]) async throws -> String {
        let r = try await call(app1, .POST, "api/v1/auth/api-tokens", json: ["name": "MCP Test", "scopes": scopes, "tenant_id": w.tenantA], token: w.alice.token)
        XCTAssertEqual(r.status, .created, "\(r.json)")
        return r.json["token"] as? String ?? ""
    }

    func tool(_ token: String, _ name: String, _ arguments: [String: Any] = [:]) async throws -> (error: Bool, value: [String: Any]) {
        let r = try await call(app1, .POST, "mcp", json: ["jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": ["name": name, "arguments": arguments]], token: token)
        XCTAssertEqual(r.status, .ok, "\(r.json)")
        let result = r.json["result"] as? [String: Any] ?? [:]
        return (result["isError"] as? Bool ?? true, result["structuredContent"] as? [String: Any] ?? [:])
    }

    func code(_ r: (error: Bool, value: [String: Any])) -> String? { (r.value["error"] as? [String: Any])?["code"] as? String }

    func testAnAgentSetsADeadlineAndPostponesOnlyTheReminder() async throws {
        let w = try await world()
        let doc = try await document(w, "m-1", title: "Mobilfunkvertrag")
        let agent = try await token(w, ["dms.read", "dms.write"])
        let made = try await tool(agent, "dms_set_reminder", ["document_id": doc, "kind": "cancellation", "title": "Mobilfunkvertrag kündigen",
                                                            "deadline_on": "2027-04-02", "remind_on": "2027-03-19"])
        XCTAssertFalse(made.error, "\(made.value)")
        let id = try XCTUnwrap(made.value["id"] as? String)
        let moved = try await tool(agent, "dms_update_reminder", ["reminder_id": id, "remind_on": "2027-03-26"])
        XCTAssertFalse(moved.error, "\(moved.value)")
        let listed = try await tool(agent, "dms_list_reminders", ["today": Self.today])
        let item = (listed.value["reminders"] as? [[String: Any]])?.first
        XCTAssertEqual(item?["deadline_on"] as? String, "2027-04-02", "\(listed.value)")
        XCTAssertEqual(item?["remind_on"] as? String, "2027-03-26")
        let sneaky = try await tool(agent, "dms_update_reminder", ["reminder_id": id, "deadline_on": "2027-06-01"])
        XCTAssertTrue(sneaky.error, "\(sneaky.value)")
        try await aEq((try await list(w)).first?["deadline_on"] as? String, "2027-04-02")

        let reader = try await token(w, ["dms.read"])
        try await aEq(code(try await tool(reader, "dms_update_reminder", ["reminder_id": id, "done": true])), "insufficient_scope")
    }

    func testAnAgentCanOnlyProposeWithTheSuggestScope() async throws {
        let w = try await world()
        let doc = try await document(w, "m-2", title: "Angebot 118")
        let agent = try await token(w, ["dms.read", "dms.suggest"])
        let args: [String: Any] = ["document_id": doc, "kind": "reminder", "title": "Nachfragen", "remind_on": "2027-01-09", "reason": "Das Angebot gilt nur bis Mitte Januar."]
        let proposed = try await tool(agent, "dms_suggest_reminder", args)
        XCTAssertFalse(proposed.error, "\(proposed.value)")
        let again = try await tool(agent, "dms_suggest_reminder", args)
        XCTAssertEqual(again.value["key"] as? String, proposed.value["key"] as? String, "the same proposal is kept once")
        try await aEq(try await list(w).count, 0)
        let open = try await suggestions(w, doc)
        XCTAssertEqual(open.count, 1, "\(open)")
        XCTAssertEqual(open.first?["source"] as? String, "ai")
        XCTAssertEqual(steps(open.first ?? [:]), ["Begründung: Das Angebot gilt nur bis Mitte Januar."])
        let listed = try await tool(agent, "dms_list_reminders", ["document_id": doc, "today": Self.today])
        XCTAssertEqual((listed.value["suggestions"] as? [Any])?.count, 1, "\(listed.value)")
        try await aEq(code(try await tool(agent, "dms_set_reminder", ["document_id": doc, "kind": "reminder", "title": "x", "remind_on": "2027-01-09"])), "insufficient_scope")

        let key = try XCTUnwrap(open.first?["key"] as? String)
        let taken = try await decide(w, doc, key, "accept")
        XCTAssertEqual(taken.status, .created, "\(taken.json)")
        try await aEq(try await list(w).first?["remind_on"] as? String, "2027-01-09")
        try await aEq(try await suggestions(w, doc).count, 0)
    }
}
