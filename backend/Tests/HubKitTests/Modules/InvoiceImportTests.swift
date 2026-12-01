import XCTVapor
import Crypto
import SQLKit
import Fluent
@testable import HubModuleInvoice
@testable import HubCore

final class InvoiceImportTests: InvoiceTestBase, @unchecked Sendable {
    private var fixtures: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../Fixtures")
    }
    private var contract: URL {
        fixtures.appendingPathComponent("../../../contracts/invoice-sync/v1")
    }

    func manifest(_ example: String, tenant: String) throws -> [String: Any] {
        let data = try Data(contentsOf: contract.appendingPathComponent("examples/tenant-\(example).json"))
        var body = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        body["tenant_id"] = tenant.lowercased()
        return body
    }

    func device(_ user: TestSession, tenant: String) async throws -> String {
        let verifier = Data((0..<32).map { _ in UInt8.random(in: 0...255) }).base64URL
        let challenge = Data(SHA256.hash(data: Data(verifier.utf8))).base64URL
        let redirect = "org.example.invoice:/callback"
        let authorize = try await call(app1, .POST, "api/v1/auth/device-codes", json: [
            "module": "invoice", "tenant_id": tenant, "code_challenge": challenge, "code_challenge_method": "S256",
            "redirect_uri": redirect, "device_name": "Synthetic device", "state": "test"
        ], token: user.token)
        XCTAssertEqual(authorize.status, .created)
        let token = try await call(app2, .POST, "api/v1/auth/device-tokens", json: [
            "code": try XCTUnwrap(authorize.json["code"] as? String), "code_verifier": verifier, "redirect_uri": redirect
        ])
        XCTAssertEqual(token.status, .created)
        return try XCTUnwrap(token.json["token"] as? String)
    }

    func testAKR4b1_PreviewDoesNotWriteBusinessData() async throws {
        let w = try await world()
        let token = try await device(w.alice, tenant: w.tenantA)
        let path = base(w.tenantA) + "/sync/runs"
        let body = try manifest("a", tenant: w.tenantA)
        let response = try await call(app1, .POST, path, json: body, token: token)
        XCTAssertEqual(response.status, .created)
        XCTAssertEqual(response.json["new"] as? Int, 2)
        XCTAssertEqual(response.json["unchanged"] as? Int, 0)
        XCTAssertEqual(response.json["blocked"] as? Int, 0)
        XCTAssertEqual(response.json["can_commit"] as? Bool, false)
        for table in ["invoice_documents", "invoice_series", "counters", "files"] {
            try await aEq(try await count(table), 0, table)
        }
    }

    func testAKR4b1_ExpiredRunDropsStagingAndResumesSameSnapshot() async throws {
        let w = try await world()
        let tenant = w.tenantA
        let token = try await device(w.alice, tenant: tenant)
        let path = base(tenant) + "/sync/runs"
        let body = try manifest("a", tenant: tenant)
        let run = try await call(app1, .POST, path, json: body, token: token)
        let id = try XCTUnwrap(run.json["run_id"] as? String)
        let hash = try XCTUnwrap((run.json["missing_blobs"] as? [String])?.first)
        let bytes = try Data(contentsOf: contract.appendingPathComponent("examples/attachment.txt"))
        try await putBlob(app1, path: path + "/\(id)/blobs/\(hash)", bytes: bytes, token: token, status: .noContent)
        try await db.raw("""
            UPDATE invoice_sync_runs SET expires_at = now() - interval '1 second' WHERE id = \(bind: UUID(uuidString: id)!)
            """).run()
        try await aEq((try await call(app2, .GET, path + "/\(id)", token: token)).status, .gone)
        try await InvoiceImportRoutes.sweepExpired(on: db)
        try await aEq(try await count("invoice_sync_blobs"), 0)
        try await aEq(try await count("invoice_sync_runs", where: "manifest IS NOT NULL"), 0)
        let resumed = try await call(app2, .POST, path, json: body, token: token)
        XCTAssertEqual(resumed.json["run_id"] as? String, id)
        XCTAssertEqual(resumed.json["missing_blobs"] as? [String], [hash])
    }

    private func confirmation(_ run: Resp) throws -> [String: String] {
        ["manifest_sha256": try XCTUnwrap(run.json["manifest_sha256"] as? String),
         "report_sha256": try XCTUnwrap(run.json["report_sha256"] as? String)]
    }

    private func issues(_ response: Resp) -> [[String: Any]] {
        response.json["issues"] as? [[String: Any]] ?? []
    }

    private func changedSnapshot(_ body: [String: Any]) -> [String: Any] {
        body.merging(["snapshot_id": UUID().uuidString.lowercased()]) { _, new in new }
    }

    private func commit(_ app: Application, _ path: String, _ run: Resp, token: String, key: String) async throws -> Resp {
        let runID = try XCTUnwrap(run.json["run_id"] as? String)
        return try await call(app, .POST, path + "/\(runID)/commit", json: confirmation(run), token: token, headers: ["Idempotency-Key": key])
    }

    private func putBlob(_ app: Application, path: String, bytes: Data, token: String, status: HTTPStatus) async throws {
        let headers: HTTPHeaders = ["Authorization": "Bearer \(token)", "Content-Type": "application/octet-stream"]
        try await app.test(.PUT, path, headers: headers, body: ByteBuffer(data: bytes)) { response async throws in
            XCTAssertEqual(response.status, status, response.body.string)
        }
    }

    func testAKR4b2_CommitTwicePreservesOriginalPDFAndSumsAcrossTenants() async throws {
        let world = try await world()
        let tenantA = world.tenantA
        let second = try await call(app1, .POST, "api/v1/tenants", json: ["name": "Synthetic second tenant"], token: world.alice.token)
        let tenantB = try XCTUnwrap(second.json["id"] as? String)
        try await setModule(tenantB, true, by: world.alice)
        let tokenA = try await device(world.alice, tenant: tenantA)
        let tokenB = try await device(world.alice, tenant: tenantB)
        let pdf = try Data(contentsOf: fixtures.appendingPathComponent("paperless-synthetic/export/0000101.pdf"))
        let pdfHash = SHA256.hash(data: pdf).map { String(format: "%02x", $0) }.joined()

        let seriesB = try await series(World(alice: world.alice, tenantA: tenantB), format: "RE-{YYYY}-{N:4}", extra: ["name": "Beispielserie"])
        let seriesBID = try XCTUnwrap(seriesB.json["id"] as? String).lowercased()
        try await db.raw("""
            INSERT INTO counters (tenant_id, key, value) VALUES (\(bind: UUID(uuidString: tenantB)!), \(bind: "invoice:" + seriesBID + "-2026"), 60)
            """).run()

        var documentIDs: [String] = []
        for (tenant, token, example, gross, counter) in [
            (tenantA, tokenA, "a", "226.10", Int64(47)), (tenantB, tokenB, "b", "107.01", Int64(60))
        ] {
            let path = base(tenant) + "/sync/runs"
            var body = try manifest(example, tenant: tenant)
            var documents = try XCTUnwrap(body["documents"] as? [[String: Any]])
            documents[0]["attachments"] = [[
                "role": "final_pdf", "filename": "synthetic.pdf", "size_bytes": pdf.count, "media_type": "application/pdf", "sha256": pdfHash
            ]]
            body["documents"] = documents
            let run = try await call(app1, .POST, path, json: body, token: token)
            XCTAssertEqual(run.status, .created)
            XCTAssertEqual(run.json["missing_blobs"] as? [String], [pdfHash])
            XCTAssertEqual(run.json["can_commit"] as? Bool, false)
            let runID = try XCTUnwrap(run.json["run_id"] as? String)
            let premature = try await commit(app1, path, run, token: token, key: "blocked")
            XCTAssertEqual(premature.problemCode, "sync_blocked")
            let blobPath = path + "/\(runID)/blobs/\(pdfHash)"
            try await putBlob(app1, path: blobPath, bytes: Data(repeating: 0, count: pdf.count), token: token, status: .unprocessableEntity)
            try await putBlob(app2, path: blobPath, bytes: pdf, token: token, status: .noContent)
            try await putBlob(app1, path: blobPath, bytes: pdf, token: token, status: .noContent)
            try await aEq(try await count("files", where: "tenant_id = '\(tenant)'"), 0)
            let check = try await call(app1, .POST, path + "/\(runID)/check", token: token)
            XCTAssertEqual(check.json["can_commit"] as? Bool, true)
            if example == "b" {
                let mismatch = try XCTUnwrap(issues(check).first { $0["code"] as? String == "totals_mismatch" })
                XCTAssertEqual((mismatch["stored"] as? [String: Any])?["gross"] as? String, "107.01")
                XCTAssertEqual((mismatch["calculated"] as? [String: Any])?["gross"] as? String, "107.00")
            }
            let receipts = try await parallel(2) { index in
                try await self.commit(index == 0 ? self.app1 : self.app2, path, check, token: token, key: "commit-\(index)")
            }
            XCTAssertEqual(receipts.map(\.status), [.ok, .ok])
            XCTAssertEqual(receipts[0].json as NSDictionary, receipts[1].json as NSDictionary)
            let snapshot = try XCTUnwrap(body["snapshot_id"] as? String)
            let resumed = try await call(app2, .GET, base(tenant) + "/sync/snapshots/\(snapshot)", token: token)
            XCTAssertEqual(resumed.json as NSDictionary, receipts[0].json as NSDictionary)

            let rows = items(try await call(app2, .GET, base(tenant) + "/documents?status=final", token: token))
            XCTAssertEqual(rows.count, 1)
            let id = try XCTUnwrap(rows.first?["id"] as? String)
            documentIDs.append(id)
            let document = base(tenant) + "/documents/\(id)"
            XCTAssertEqual(rows.first?["number"] as? String, "RE-2026-0042")
            XCTAssertEqual(rows.first?["gross_total"] as? String, gross)
            for field in ["created_at", "updated_at", "finalized_at"] {
                let timestamp = try await scalar("""
                    SELECT to_char(\(field) AT TIME ZONE 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US"Z"') AS v
                    FROM invoice_documents WHERE id = '\(id)'
                    """, as: String.self)
                let source = try XCTUnwrap(documents[0][field] as? String)
                let withMicroseconds = source.contains(".") ? source : source.dropLast() + ".000000Z"
                XCTAssertEqual(timestamp, withMicroseconds)
            }
            try await aEq(try await scalar("SELECT max(value) AS v FROM counters WHERE tenant_id = '\(tenant)'", as: Int64.self), counter)
            try await aEq(try await count("invoice_sync_blobs", where: "tenant_id = '\(tenant)'"), 0)

            let headers: HTTPHeaders = ["Authorization": "Bearer \(token)"]
            try await app2.test(.GET, document + "/pdf", headers: headers) { response async throws in
                XCTAssertEqual(response.status, .ok)
                XCTAssertEqual(response.headers.first(name: .eTag), "\"\(pdfHash)\"")
                XCTAssertEqual(Data(buffer: response.body), pdf)
            }
            let render = try await call(app2, .POST, document + "/render", token: token)
            XCTAssertEqual(render.json["pdf_sha256"] as? String, pdfHash)
            try await aEq(try await count("invoice_render_jobs"), 0)

            let again = try await call(app2, .POST, path, json: changedSnapshot(body), token: token)
            XCTAssertEqual(again.json["unchanged"] as? Int, documents.count)
            XCTAssertEqual(again.json["missing_blobs"] as? [String], [])
            let unchanged = try await commit(app1, path, again, token: token, key: "different-snapshot")
            XCTAssertEqual(unchanged.json["imported"] as? Int, 0)
            let unchangedIDs = (unchanged.json["documents"] as? [[String: Any]])?.compactMap { $0["document_id"] as? String }
            XCTAssertTrue(unchangedIDs?.contains(id.lowercased()) == true)

            documents[0]["note"] = "Changed synthetic source"
            body["documents"] = documents
            let reused = try await call(app2, .POST, path, json: body, token: token)
            XCTAssertEqual(reused.problemCode, "sync_snapshot_changed")
            let conflict = try await call(app2, .POST, path, json: changedSnapshot(body), token: token)
            XCTAssertEqual(conflict.json["blocked"] as? Int, 1)
            XCTAssertTrue(issues(conflict).contains { $0["code"] as? String == "source_changed" })

            documents[0]["origin_ref"] = "legacy:" + UUID().uuidString.lowercased()
            body["documents"] = documents
            let duplicateNumber = try await call(app1, .POST, path, json: changedSnapshot(body), token: token)
            XCTAssertTrue(issues(duplicateNumber).contains { $0["code"] as? String == "number_conflict" })
            try await aEq((try await commit(app2, path, duplicateNumber, token: token, key: "number-conflict")).problemCode,
                         "sync_blocked")
        }
        XCTAssertEqual(Set(documentIDs).count, 2)
        let cross = try await call(app2, .POST, base(tenantB) + "/sync/runs", json: manifest("b", tenant: tenantB), token: tokenA)
        XCTAssertEqual(cross.status, .notFound)
        let foreignPDF = try await call(app2, .GET, base(tenantA) + "/documents/\(documentIDs[1])/pdf", token: tokenA)
        XCTAssertEqual(foreignPDF.status, .notFound)
        let foreignInvalidQuery = try await call(app2, .GET,
            base(tenantA) + "/documents/\(documentIDs[1])/pdf?disposition=unknown", token: tokenA)
        XCTAssertEqual(foreignInvalidQuery.status, .notFound)
    }

    func testAKR4b2_TransactionRollsBackWhenSecondDocumentFails() async throws {
        let world = try await world()
        let token = try await device(world.alice, tenant: world.tenantA)
        let path = base(world.tenantA) + "/sync/runs"
        var body = try manifest("a", tenant: world.tenantA)
        var documents = try XCTUnwrap(body["documents"] as? [[String: Any]])
        documents[0]["attachments"] = []
        documents[1]["note"] = "Synthetic rollback probe"
        body["documents"] = documents
        let run = try await call(app1, .POST, path, json: body, token: token)
        XCTAssertEqual(run.json["can_commit"] as? Bool, true)
        try await db.raw("""
            CREATE FUNCTION invoice_sync_test_fail() RETURNS trigger LANGUAGE plpgsql AS $$
            BEGIN
              IF NEW.note = 'Synthetic rollback probe' THEN
                IF NOT EXISTS (SELECT 1 FROM invoice_documents WHERE tenant_id = NEW.tenant_id AND status = 'final') THEN
                  RAISE EXCEPTION 'expected first insert inside transaction';
                END IF;
                RAISE EXCEPTION 'deliberate synthetic failure' USING ERRCODE = '23514';
              END IF;
              RETURN NEW;
            END $$;
            """).run()
        try await db.raw("""
            CREATE TRIGGER invoice_sync_test_fail BEFORE INSERT ON invoice_documents
              FOR EACH ROW EXECUTE FUNCTION invoice_sync_test_fail()
            """).run()
        let error = try await commit(app2, path, run, token: token, key: "recover")
        XCTAssertEqual(error.problemCode, "sync_recheck_required")
        for table in ["invoice_documents", "invoice_lines", "invoice_charges", "invoice_tax_totals", "invoice_series",
                      "invoice_document_types", "counters", "invoice_sync_documents", "invoice_sync_series"] {
            try await aEq(try await count(table), 0, table)
        }
        try await db.raw("DROP TRIGGER invoice_sync_test_fail ON invoice_documents").run()
        try await db.raw("DROP FUNCTION invoice_sync_test_fail()").run()
        let recovered = try await commit(app1, path, run, token: token, key: "recover")
        XCTAssertEqual(recovered.json["imported"] as? Int, 2)
    }

    /// AK-R4b-3 (review): a historic number the series format produces for a higher counter than the declared one raises the counter floor,
    /// so the hub never hands out that number again (otherwise every later finalize in the series fails on the unique number).
    func testAKR4b3_HistoricNumberAboveItsCounterRaisesTheFloor() async throws {
        let w = try await world()
        let tenant = w.tenantA
        let token = try await device(w.alice, tenant: tenant)
        var body = try manifest("b", tenant: tenant)
        var documents = try XCTUnwrap(body["documents"] as? [[String: Any]])
        documents[0]["number"] = "RE-2026-0050"  // counter_value stays 42, the series declares 42
        body["documents"] = documents
        let run = try await call(app1, .POST, base(tenant) + "/sync/runs", json: body, token: token)
        XCTAssertEqual(run.status, .created)
        let plan = try XCTUnwrap(run.json["counter_plan"] as? [[String: Any]])
        XCTAssertEqual(plan.count, 1)
        XCTAssertEqual(plan.first?["source_minimum"] as? String, "50")
        XCTAssertEqual(plan.first?["new_value"] as? String, "50")
    }

    func testAKR4b3_FinalizationCannotRaceAnImportedCounter() async throws {
        let w = try await world()
        let tenant = w.tenantA
        let token = try await device(w.alice, tenant: tenant)
        let path = base(tenant)
        let runs = path + "/sync/runs"
        let series = try await series(w, format: "RE-{YYYY}-{N:4}", extra: ["name": "Beispielserie"])
        let seriesID = try XCTUnwrap(series.json["id"] as? String)
        let type = try await call(app1, .POST, path + "/document-types", json: [
            "code": "invoice", "name": "Synthetic invoice", "kind": "invoice", "default_series_id": seriesID
        ], token: w.alice.token)
        let settings = try await call(app1, .PUT, path + "/settings", json: [
            "sender_name": "Synthetic business", "city": "Synthetic city", "currency": "EUR"
        ], token: w.alice.token)
        XCTAssertEqual(settings.status, .ok)
        let contact = try await call(app1, .POST, "api/v1/tenants/\(tenant)/contacts", json: [
            "kind": "organization", "display_name": "Synthetic contact"
        ], token: w.alice.token)
        let draft = try await call(app1, .POST, path + "/documents", json: [
            "document_type_id": try XCTUnwrap(type.json["id"] as? String), "contact_id": try XCTUnwrap(contact.json["id"] as? String),
            "issue_date": "2026-03-05", "lines": [["kind": "item", "description": "Synthetic item", "quantity": "1", "unit_price": "10", "tax_rate": "19"]]
        ], token: w.alice.token)
        let draftID = try XCTUnwrap(draft.json["id"] as? String)
        let run = try await call(app1, .POST, runs, json: manifest("b", tenant: tenant), token: token)
        let runID = try XCTUnwrap(run.json["run_id"] as? String)
        let finalizePath = path + "/documents/\(draftID)/finalize"
        let outcomes = try await parallel(2) { index in
            if index == 0 { return try await self.commit(self.app2, runs, run, token: token, key: "race") }
            return try await self.call(self.app1, .POST, finalizePath, json: [:] as [String: String], token: token)
        }
        let finalized = try XCTUnwrap(outcomes.first { $0.json["number"] != nil })
        XCTAssertEqual(finalized.status, .ok)
        if let stale = outcomes.first(where: { $0.status != .ok }) {
            XCTAssertEqual(stale.problemCode, "sync_recheck_required")
            XCTAssertEqual(finalized.json["number"] as? String, "RE-2026-0001")
            let refreshed = try await call(app1, .POST, runs + "/\(runID)/check", token: token)
            let accepted = try await commit(app2, runs, refreshed, token: token, key: "race")
            XCTAssertEqual(accepted.status, .ok)
            try await aEq(try await scalar("SELECT max(value) AS v FROM counters", as: Int64.self), 42)
        } else {
            XCTAssertEqual(finalized.json["number"] as? String, "RE-2026-0043")
            try await aEq(try await scalar("SELECT max(value) AS v FROM counters", as: Int64.self), 43)
        }
        try await aEq(try await count("invoice_documents", where: "status = 'final'"), 2)
        try await aEq(try await count("invoice_documents", where: "number = 'RE-2026-0042'"), 1)
    }

    func testAKR4b3_MemberSessionAndForeignRunAreRejected() async throws {
        let world = try await world()
        let tenant = world.tenantA
        let member = try await addUser("member", handle: "member", tenant: tenant, by: world.alice)
        let ownerToken = try await device(world.alice, tenant: tenant)
        let memberToken = try await device(member, tenant: tenant)
        let root = base(tenant) + "/sync"
        let versions = try await call(app2, .GET, root + "/versions", token: ownerToken)
        XCTAssertEqual(versions.json["protocols"] as? [String], ["invoice-sync/v1"])
        let run = try await call(app1, .POST, root + "/runs", json: manifest("a", tenant: tenant), token: ownerToken)
        let runID = try XCTUnwrap(run.json["run_id"] as? String)
        let second = try await call(app1, .POST, "api/v1/tenants", json: ["name": "Synthetic other tenant"], token: world.alice.token)
        let otherTenant = try XCTUnwrap(second.json["id"] as? String)
        try await setModule(otherTenant, true, by: world.alice)
        let otherToken = try await device(world.alice, tenant: otherTenant)
        let otherRun = try await call(app2, .GET, base(otherTenant) + "/sync/runs/\(runID)", token: otherToken)
        XCTAssertEqual(otherRun.status, .notFound)
        let paths: [(HTTPMethod, String)] = [
            (.GET, "/versions"), (.POST, "/runs"), (.GET, "/runs/\(runID)"), (.GET, "/snapshots/\(UUID())"),
            (.POST, "/runs/\(runID)/check"), (.PUT, "/runs/\(runID)/blobs/" + String(repeating: "a", count: 64)),
            (.POST, "/runs/\(runID)/commit")
        ]
        for (method, path) in paths {
            try await aEq((try await call(app2, method, root + path, token: memberToken)).status, .forbidden)
            try await aEq((try await call(app2, method, root + path, token: world.alice.token)).problemCode, "sync_device_required")
        }
        let revoke = try await call(app1, .DELETE, "api/v1/auth/device-tokens/current", token: ownerToken)
        XCTAssertEqual(revoke.status, .noContent)
        try await aEq((try await call(app2, .GET, root + "/runs/\(runID)", token: ownerToken)).status, .unauthorized)
    }

    func testAKR4b1_EmbeddedSchemaMatchesPublicContract() throws {
        let schema = try String(contentsOf: contract.appendingPathComponent("manifest.schema.json"), encoding: .utf8)
        XCTAssertEqual(InvoiceImportSchema.source + "\n", schema)
    }
}
