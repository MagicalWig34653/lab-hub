import XCTVapor
import Fluent
import SQLKit
@testable import HubCore
@testable import HubKit
@testable import HubModuleDMS

/// Card C7552498: "Art" (detected) and "Dokumenttyp" (own list) are one field. Invented data only.
/// AK-KI-1 migration of existing data with contradictions  AK-KI-2 effective kind  AK-KI-3 both names  AK-KI-4 acknowledge
final class DMSKindsTests: DMSRulesTestBase, @unchecked Sendable {

    // MARK: Helpers

    private func newType(_ w: World, _ name: String, _ extra: [String: Any] = [:], route: String = "types") async throws -> String {
        var body: [String: Any] = ["name": name]
        body.merge(extra) { $1 }
        let r = try await call(app1, .POST, api(w) + "/\(route)", json: body, token: w.alice.token)
        XCTAssertEqual(r.status, .created, "\(r.json)")
        return r.json["id"] as? String ?? UUID().uuidString
    }
    private func document(_ w: World, _ seed: String, type: String? = nil, detected: String? = nil, certain: Bool = true) async throws -> String {
        var query = "title=\(seed)"
        if let type { query += "&document_type_id=\(type)" }
        let id = try await newDoc(w.alice, w.tenantA, seed: seed, query: query)["id"] as? String ?? ""
        if let detected { try await detect(w, id, detected, certain: certain) }
        return id
    }
    private func detect(_ w: World, _ id: String, _ kind: String, certain: Bool) async throws {
        try await db.raw("""
            INSERT INTO dms_extractions (document_id, tenant_id, extractor_version, text_sha256, kind, kind_score, kind_certain, kind_reasons, scores, facts)
            VALUES (\(bind: id)::uuid, \(bind: w.tenantA)::uuid, 1, repeat('a', 64), \(bind: kind), 0.9, \(bind: certain), '[]', '[]', '[]')
            """).run()
    }
    private func titles(_ w: World, _ query: String) async throws -> [String] {
        let r = try await call(app2, .GET, api(w) + "/documents?\(query)", token: w.alice.token)
        XCTAssertEqual(r.status, .ok, "\(query) \(r.json)")
        return items(r).compactMap { $0["title"] as? String }.sorted()
    }
    private func countsAs(_ id: String) async throws -> String {
        try await scalar("SELECT COALESCE(counts_as, '-') AS v FROM dms_document_types WHERE id = '\(id)'", as: String.self)
    }
    private static let state = """
        SELECT (SELECT string_agg(id::text || name || COALESCE(code, '') || COALESCE(default_retention_years::text, ''), ',' ORDER BY id) FROM dms_document_types)
          || (SELECT string_agg(id::text || COALESCE(document_type_id::text, '-'), ',' ORDER BY id) FROM dms_documents)
          || (SELECT string_agg(document_id::text || kind, ',' ORDER BY document_id) FROM dms_extractions) AS v
        """

    // MARK: AK-KI-1 migration

    func testAKKI1_migrationKeepsEveryKindAndAssignmentAndFlagsContradictions() async throws {
        let w = try await world()
        // The stock of a company before the update: own types, documents with and without a type.
        var types: [String: String] = [:]
        for name in ["Rechnungen", "Mietvertrag Garage", "Lohnabrechnung", "Leer"] {
            let r = try await call(app1, .POST, api(w) + "/types", json: ["name": name], token: w.alice.token)
            XCTAssertEqual(r.status, .created, "\(r.json)")
            types[name] = r.json["id"] as? String
        }
        let t = { types[$0]! }
        _ = try await document(w, "agree", type: t("Rechnungen"), detected: "invoice")
        _ = try await document(w, "clash", type: t("Rechnungen"), detected: "contract")
        _ = try await document(w, "guess", type: t("Rechnungen"), detected: "letter", certain: false)
        _ = try await document(w, "garage1", type: t("Mietvertrag Garage"), detected: "contract")
        _ = try await document(w, "garage2", type: t("Mietvertrag Garage"), detected: "contract")
        _ = try await document(w, "garage3", type: t("Mietvertrag Garage"), detected: "letter")
        _ = try await document(w, "pay", type: t("Lohnabrechnung"), detected: "other")
        _ = try await document(w, "notype", detected: "reminder")
        // A filed credit note lies with the outgoing invoices and stays a credit note.
        let credit = try await document(w, "credit", type: t("Rechnungen"), detected: "credit_note")
        let before = try await scalar(Self.state, as: String.self)

        // Back to the schema before the update, then the migration runs on this stock.
        try await CreateDMSKinds().revert(on: app1.db(.psql))
        try await CreateDMSKinds().prepare(on: app1.db(.psql))

        try await aEq(try await scalar(Self.state, as: String.self), before, "no kind, no assignment and no old value is lost")
        try await aEq(try await countsAs(t("Rechnungen")), "invoice", "by its name")
        try await aEq(try await countsAs(t("Mietvertrag Garage")), "contract", "most of its documents")
        try await aEq(try await countsAs(t("Lohnabrechnung")), "other")
        try await aEq(try await countsAs(t("Leer")), "other")
        // The chosen kind wins; the certain contradictions are counted and listed.
        try await aEq(try await titles(w, "kind_conflict=true"), ["clash", "garage3"])
        var r = try await call(app2, .GET, api(w) + "/kind-conflicts", token: w.alice.token)
        XCTAssertEqual(r.status, .ok, "\(r.json)")
        XCTAssertEqual(r.json["count"] as? Int, 2)
        // Filters follow the chosen kind, the detected one only counts without a choice.
        try await aEq(try await titles(w, "kind=invoice"), ["agree", "clash", "guess"])
        try await aEq(try await titles(w, "kind=contract"), ["garage1", "garage2", "garage3"])
        try await aEq(try await titles(w, "kind=reminder"), ["notype"])

        // An own kind that counts as the detected one no longer contradicts it.
        r = try await call(app1, .PATCH, api(w) + "/types/\(t("Mietvertrag Garage"))", json: ["counts_as": "letter"], token: w.alice.token)
        XCTAssertEqual(r.status, .ok, "\(r.json)")
        try await aEq(try await titles(w, "kind_conflict=true"), ["clash"])

        try await aEq(try await titles(w, "kind=credit_note"), ["credit"])
        let shown = try await call(app2, .GET, api(w) + "/documents/\(credit)", token: w.alice.token)
        XCTAssertEqual(shown.json["kind"] as? String, "credit_note", "the answer names the same kind the filter uses")
        // The overview takes its rows from the search; they say the same.
        let found = try await call(app2, .GET, api(w) + "/search?kind=credit_note", token: w.alice.token)
        XCTAssertEqual(items(found).first?["kind"] as? String, "credit_note", "\(found.json)")
        let flagged = try await call(app2, .GET, api(w) + "/search?kind_conflict=true", token: w.alice.token)
        XCTAssertEqual(items(flagged).filter { $0["kind_conflict"] is String }.count, 1, "only clash is left after the change above: \(flagged.json)")

        // Acknowledging ends the notice, nothing else changes.
        r = try await call(app1, .DELETE, api(w) + "/kind-conflicts", token: w.alice.token)
        XCTAssertEqual(r.status, .noContent, "\(r.json)")
        try await aEq(try await titles(w, "kind_conflict=true"), [])
        try await aEq(try await scalar(Self.state, as: String.self), before)
    }

    func testAKKI1_revertKeepsTypesAndAssignmentsAndTheOldVersionCanStillWrite() async throws {
        let w = try await world()
        let type = try await newType(w, "Lohnabrechnung", ["counts_as": "other"])
        _ = try await document(w, "pay", type: type, detected: "invoice")
        let before = try await scalar(Self.state, as: String.self)
        // After `update.sh --rollback` the old version runs on the new schema: it inserts types without the new column.
        try await db.raw("INSERT INTO dms_document_types (tenant_id, name) VALUES (\(bind: w.tenantA)::uuid, 'Quittung')").run()
        try await aEq(try await scalar("SELECT counts_as AS v FROM dms_document_types WHERE name = 'Quittung'", as: String.self), "receipt")
        try await db.raw("DELETE FROM dms_document_types WHERE name = 'Quittung'").run()
        try await CreateDMSKinds().revert(on: app1.db(.psql))
        try await aEq(try await scalar(Self.state, as: String.self), before)
        try await CreateDMSKinds().prepare(on: app1.db(.psql))
        try await aEq(try await scalar(Self.state, as: String.self), before)
    }

    // MARK: AK-KI-2, AK-KI-4 one field

    func testAKKI2_builtInKindIsCreatedOnFirstUseAndTakesOverAnOwnOne() async throws {
        let w = try await world(), t = w.alice.token
        func builtIn(_ kind: String) async throws -> String? {
            let r = try await call(app1, .POST, api(w) + "/kinds/builtin/\(kind)", token: t)
            XCTAssertEqual(r.status, .ok, "\(r.json)")
            return r.json["id"] as? String
        }
        let own = try await newType(w, "Quittung")
        try await aEq(try await builtIn("receipt"), own, "the own kind of the same name is the built-in one")
        let contract = try await builtIn("contract")
        try await aEq(try await builtIn("contract"), contract, "only once")
        try await aEq(try await countsAs(contract!), "contract")
        let unknown = try await call(app1, .POST, api(w) + "/kinds/builtin/nonsense", token: t)
        XCTAssertEqual(unknown.status, .unprocessableEntity)
        let doc = try await document(w, "d", detected: "letter")
        var r = try await call(app1, .PATCH, api(w) + "/documents/\(doc)", json: ["kind_id": contract!], token: t)
        XCTAssertEqual(r.status, .ok, "\(r.json)")
        XCTAssertEqual(r.json["kind"] as? String, "contract")
        try await aEq(try await titles(w, "kind=contract"), ["d"])
        try await aEq(try await titles(w, "kind=letter"), [])
        r = try await call(app1, .PATCH, api(w) + "/documents/\(doc)", json: ["kind_id": NSNull()], token: t)
        XCTAssertEqual(r.json["kind"] as? String, "letter", "without a choice the detected kind shows")
        XCTAssertNil(r.json["kind_id"] as? String)
    }

    // MARK: AK-KI-3 both names

    func testAKKI3_apiTakesAndReturnsBothNames() async throws {
        let w = try await world(), t = w.alice.token
        let a = try await newType(w, "Angebot", ["counts_as": "other"], route: "kinds")
        let b = try await newType(w, "Police", ["counts_as": "insurance"])
        for route in ["types", "kinds"] {
            let r = try await call(app2, .GET, api(w) + "/\(route)", token: t)
            XCTAssertEqual(items(r).compactMap { $0["name"] as? String }, ["Angebot", "Police"], route)
        }
        let uploaded = try await newDoc(w.alice, w.tenantA, seed: "up", query: "title=up&kind_id=\(a)")
        XCTAssertEqual(uploaded["kind_id"] as? String, a)
        XCTAssertEqual(uploaded["document_type_id"] as? String, a)
        let id = uploaded["id"] as! String
        for name in ["kind_id", "document_type_id"] {
            try await aEq(try await titles(w, "\(name)=\(a)"), ["up"])
            let r = try await call(app1, .PATCH, api(w) + "/documents/\(id)", json: [name: a], token: t)
            XCTAssertEqual(r.status, .ok, "\(name) \(r.json)")
        }
        var r = try await call(app1, .PATCH, api(w) + "/documents/\(id)", json: ["kind_id": a, "document_type_id": b], token: t)
        XCTAssertEqual(r.status, .unprocessableEntity, "two different values: nothing wins silently")
        let rev = try await docJSON(w, id)["rev"] as! Int
        r = try await call(app1, .POST, api(w) + "/documents/bulk", json: ["documents": [["id": id, "rev": rev]], "kind_id": b], token: t)
        XCTAssertEqual(r.json["updated"] as? Int, 1, "\(r.json)")
        let now = try await docJSON(w, id)
        XCTAssertEqual(now["kind_id"] as? String, b)
        XCTAssertEqual(now["kind"] as? String, "insurance")
        let rule = try await makeRule(w, name: "R", conditions: [["type": "text_contains", "value": "x"]], actions: ["kind_id": b])
        r = try await call(app1, .GET, api(w) + "/rules/\(rule)", token: t)
        XCTAssertEqual((r.json["actions"] as? [String: Any])?["document_type_id"] as? String, b, "\(r.json)")
    }
}
