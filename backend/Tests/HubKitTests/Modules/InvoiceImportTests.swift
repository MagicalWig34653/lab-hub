import XCTVapor
import Crypto
@testable import HubCore

final class InvoiceImportTests: InvoiceTestBase {
    func manifest(_ example: String, tenant: String) throws -> [String: Any] {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../../../contracts/invoice-sync/v1/examples")
        let data = try Data(contentsOf: root.appendingPathComponent("tenant-\(example).json"))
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

    func testAKR4b2_CommitIsRepeatableAndTenantBound() async throws {
        let w = try await world()
        let second = try await call(app1, .POST, "api/v1/tenants", json: ["name": "Synthetic second tenant"], token: w.alice.token)
        let tenantB = try XCTUnwrap(second.json["id"] as? String)
        try await setModule(tenantB, true, by: w.alice)
        let tokenA = try await device(w.alice, tenant: w.tenantA)
        let tokenB = try await device(w.alice, tenant: tenantB)
        for (tenant, token, example, gross, counter) in [
            (w.tenantA, tokenA, "a", "226.10", Int64(47)), (tenantB, tokenB, "b", "107.01", Int64(42))
        ] {
            let path = base(tenant) + "/sync/runs"
            var body = try manifest(example, tenant: tenant)
            let documents = try XCTUnwrap(body["documents"] as? [[String: Any]])
            body["documents"] = documents.map { $0.merging(["attachments": []]) { _, new in new } }
            let run = try await call(app1, .POST, path, json: body, token: token)
            XCTAssertEqual(run.status, .created)
            let runID = try XCTUnwrap(run.json["run_id"] as? String)
            let checksum = try XCTUnwrap(run.json["manifest_sha256"] as? String)
            let commitPath = path + "/\(runID)/commit"
            let request = ["manifest_sha256": checksum]
            let a = try await call(app2, .POST, commitPath, json: request, token: token, headers: ["Idempotency-Key": "first"])
            let b = try await call(app1, .POST, commitPath, json: request, token: token, headers: ["Idempotency-Key": "retry"])
            XCTAssertEqual(a.status, .ok)
            XCTAssertEqual(b.status, .ok)
            XCTAssertEqual(a.json as NSDictionary, b.json as NSDictionary)
            let rows = items(try await call(app2, .GET, base(tenant) + "/documents?status=final", token: token))
            XCTAssertEqual(rows.count, 1)
            XCTAssertEqual(rows.first?["number"] as? String, "RE-2026-0042")
            XCTAssertEqual(rows.first?["gross_total"] as? String, gross)
            try await aEq(try await scalar("SELECT max(value) AS v FROM counters WHERE tenant_id = '\(tenant)'", as: Int64.self), counter)
        }
        let cross = try await call(app2, .POST, base(tenantB) + "/sync/runs", json: manifest("b", tenant: tenantB), token: tokenA)
        XCTAssertEqual(cross.status, .notFound)
    }
}
