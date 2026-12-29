import XCTVapor
import SQLKit
import NIOCore
@testable import HubCore
@testable import HubModuleDMS

// Karte 72787880: the S3 store against a real S3 server (`scripts/test-s3-server.sh`), synthetic data only.

enum TestS3 {
    static let environment: [String: String]? = {
        let e = ProcessInfo.processInfo.environment
        guard let endpoint = e["LH_TEST_S3_ENDPOINT"], !endpoint.isEmpty else { return nil }
        var out = ["OBJECT_STORE": "s3", "S3_ENDPOINT": endpoint]
        for name in ["S3_REGION", "S3_BUCKET", "S3_ACCESS_KEY", "S3_SECRET_KEY"] { out[name] = e["LH_TEST_" + name] }
        return out
    }()

    static func config() throws -> ObjectStoreConfig {
        guard let environment else { throw XCTSkip("Kein S3-Testserver (LH_TEST_S3_ENDPOINT, scripts/test-s3-server.sh)") }
        return try ObjectStoreConfig.fromEnvironment(environment)
    }

    static func store() throws -> S3ObjectStore { S3ObjectStore(try XCTUnwrap(try config().s3)) }
}

final class S3ObjectStoreTests: XCTestCase {
    private func contract() throws -> ObjectStoreContract {
        let store = try TestS3.store()
        // counts everything below the tenant prefix, so leftover staging parts would show up
        var c = ObjectStoreContract(store: store, physicalCount: { tenant in try await store.list(prefix: tenant.uuidString.lowercased() + "/").count })
        c.streamMiB = 64   // several multipart parts
        return c
    }

    func testPutGetExistsDelete() async throws { try await contract().putGetExistsDelete() }
    func testEmptyObject() async throws { try await contract().emptyObjectAndComputedHash() }
    func testWrongHashFailsAndStoresNothing() async throws { try await contract().wrongHashFailsAndStoresNothing() }
    func testDedup() async throws { try await contract().dedup() }
    func testConcurrentTwoInstances() async throws { try await contract().concurrentIdenticalPuts(second: try TestS3.store()) }
    func testMultipartStreamingBoundedMemory() async throws { try await contract().streamingLargeObjectBoundedMemory() }

    func testWrongHashOfMultipartUploadLeavesNothing() async throws {
        let store = try TestS3.store(), t = UUID()
        do { _ = try await store.put(tenant: t, stream: syntheticStream(mib: 20), expectedSHA256: String(repeating: "0", count: 64)); XCTFail("expected hashMismatch") }
        catch { XCTAssertEqual(error as? ObjectStoreError, .hashMismatch) }
        let left = try await store.list(prefix: t.uuidString.lowercased() + "/")
        XCTAssertEqual(left.map(\.key), [])
    }

    func testWrongSecretIsAnErrorNotAMissingObject() async throws {
        var s3 = try XCTUnwrap(try TestS3.config().s3)
        s3.secretKey = String(repeating: "9", count: 64)
        let store = S3ObjectStore(s3)
        do { _ = try await store.exists(try ObjectKey(tenantID: UUID(), sha256: sha256Hex([1]))); XCTFail("expected an error") }
        catch let ObjectStoreError.io(detail) { XCTAssertFalse(detail.contains(s3.secretKey)) }
    }
}

/// End to end through the HTTP API: documents stored before the switch stay readable, new ones go to S3, the orphan sweep knows both.
final class DMSS3StoreTests: DMSTestBase, @unchecked Sendable {
    private var useS3 = false
    override var testModules: [any HubModule] {
        [useS3 ? DMSModule(maxUploadBytes: Self.uploadLimit, environment: TestS3.environment ?? [:])
               : DMSModule(objectStore: ObjectStoreConfig(kind: .db), maxUploadBytes: Self.uploadLimit)]
    }

    func testExistingDocumentStaysReadableAndNewUploadGoesToS3() async throws {
        let s3 = try TestS3.store()
        let w = try await world()
        let old = pdf("before-switch-\(UUID().uuidString)", padding: 70_000)
        let first = try await upload(w.alice, w.tenantA, old, query: "filename=alt.pdf")
        XCTAssertEqual(first.status, .created, "\(first.json)")

        useS3 = true
        let switched = try await makeApp()
        do {
            let fresh = pdf("after-switch-\(UUID().uuidString)", padding: 70_000)
            let second = try await upload(w.alice, w.tenantA, fresh, query: "filename=neu.pdf", via: switched)
            XCTAssertEqual(second.status, .created, "\(second.json)")
            for (response, data) in [(first, old), (second, fresh)] {
                let d = try await raw(switched, .GET, base(w.tenantA) + "/documents/\(response.json["id"] as! String)/file", token: w.alice.token)
                XCTAssertEqual(d.status, .ok)
                XCTAssertEqual(d.body, data)
            }
            try await aEq(try await scalar("SELECT backend AS v FROM files WHERE sha256 = '\(hex(fresh))'", as: String.self), "s3")
            let tenant = try XCTUnwrap(UUID(uuidString: w.tenantA))
            try await aTrue(try await s3.exists(try ObjectKey(tenantID: tenant, sha256: hex(fresh))))
            try await aEq(try await s3.list(prefix: tenant.uuidString.lowercased() + "/").count, 1)
        } catch { try await switched.asyncShutdown(); throw error }
        try await switched.asyncShutdown()
    }

    /// Upload, view and delete for good: with S3 the document's bytes leave the bucket when it is purged.
    func testUploadViewDeleteInBucket() async throws {
        let s3 = try TestS3.store()
        let w = try await world()
        let tenant = try XCTUnwrap(UUID(uuidString: w.tenantA))
        useS3 = true
        let app = try await makeApp()
        do {
            let data = pdf("delete-\(UUID().uuidString)", padding: 70_000)
            let key = try ObjectKey(tenantID: tenant, sha256: hex(data))
            let created = try await upload(w.alice, w.tenantA, data, query: "filename=weg.pdf", via: app)
            XCTAssertEqual(created.status, .created, "\(created.json)")
            let id = try XCTUnwrap(created.json["id"] as? String)
            let document = base(w.tenantA) + "/documents/\(id)"
            let viewed = try await raw(app, .GET, document + "/file", token: w.alice.token)
            XCTAssertEqual(viewed.body, data)
            try await aTrue(try await s3.exists(key))

            try await db.raw("UPDATE dms_documents SET doc_date = '2001-02-03' WHERE id = \(bind: UUID(uuidString: id)!)").run() // retention period over
            let trashed = try await call(app, .POST, document + "/trash", json: ["reason": "test"], token: w.alice.token)
            XCTAssertEqual(trashed.status, .ok, "\(trashed.json)")
            try await aTrue(try await s3.exists(key))   // the trash keeps the bytes
            let purged = try await raw(app, .POST, document + "/purge", token: w.alice.token)
            XCTAssertEqual(purged.status, .ok, "\(purged.json)")
            XCTAssertEqual(purged.json["blobs_removed"] as? Int, 1)
            try await aTrue(try await !s3.exists(key))
            let gone = try await raw(app, .GET, document + "/file", token: w.alice.token)
            XCTAssertEqual(gone.status, .notFound)
        } catch { try await app.asyncShutdown(); throw error }
        try await app.asyncShutdown()
    }

    /// Retention deletes and the orphan sweep reach the earlier store as well as the bucket.
    func testDeleteAndSweepReachBothStores() async throws {
        let config = try TestS3.config()
        _ = try await world()
        let tenant = UUID(), bytes = Array("synthetic orphan \(UUID().uuidString)".utf8)
        let old = PostgresObjectStore(db)
        let layered = try config.makeStore(db: db)
        let stored = try await old.put(tenant: tenant, stream: streamOf(bytes), expectedSHA256: nil)
        try await aEq(try await collect(try await layered.get(stored.key)), bytes)
        _ = try await layered.put(tenant: tenant, stream: streamOf(bytes), expectedSHA256: nil)
        try await layered.delete(stored.key)
        try await aTrue(try await !old.exists(stored.key))
        try await aTrue(try await !layered.exists(stored.key))

        _ = try await layered.put(tenant: tenant, stream: streamOf(bytes), expectedSHA256: nil)
        let sweepable = try XCTUnwrap(layered as? any OrphanSweepableStore)
        try await aEq(try await sweepable.unreferencedObjects(tenant: tenant, graceSeconds: 3600, on: db), UnreferencedObjects(stale: [], young: 1))
        try await aTrue(try await !sweepable.deleteIfStale(stored.key, graceSeconds: 3600, on: db))
        try await Task.sleep(for: .seconds(2))
        try await aEq(try await sweepable.unreferencedObjects(tenant: tenant, graceSeconds: 0, on: db), UnreferencedObjects(stale: [stored.key.sha256], young: 0))
        try await aTrue(try await sweepable.deleteIfStale(stored.key, graceSeconds: 0, on: db))
        try await aTrue(try await !layered.exists(stored.key))
    }
}

/// A broken S3 setup must reach the user as "storage unavailable", quickly, not as an internal error after minutes.
final class DMSS3FailureTests: DMSTestBase, @unchecked Sendable {
    private var overrides: [String: String] = [:]
    override var testModules: [any HubModule] {
        [DMSModule(maxUploadBytes: Self.uploadLimit, environment: (TestS3.environment ?? [:]).merging(overrides) { $1 })]
    }

    private func assertUploadReportsStorage(_ change: [String: String], file: StaticString = #filePath, line: UInt = #line) async throws {
        _ = try TestS3.config()
        let w = try await world()
        overrides = change
        let broken = try await makeApp()
        do {
            let started = Date()
            let response = try await upload(w.alice, w.tenantA, pdf("broken-\(UUID().uuidString)", padding: 1_000), query: "filename=x.pdf", via: broken)
            XCTAssertEqual(response.status, .serviceUnavailable, "\(response.json)", file: file, line: line)
            XCTAssertEqual(response.json["code"] as? String, "storage_unavailable", file: file, line: line)
            XCTAssertLessThan(Date().timeIntervalSince(started), 20, file: file, line: line)
        } catch { try await broken.asyncShutdown(); throw error }
        try await broken.asyncShutdown()
    }

    func testWrongSecretKey() async throws { try await assertUploadReportsStorage(["S3_SECRET_KEY": String(repeating: "9", count: 64)]) }
    func testUnknownBucket() async throws { try await assertUploadReportsStorage(["S3_BUCKET": "no-such-bucket"]) }
    func testRefusedConnection() async throws { try await assertUploadReportsStorage(["S3_ENDPOINT": "http://127.0.0.1:1"]) }
    func testUnknownHost() async throws { try await assertUploadReportsStorage(["S3_ENDPOINT": "http://s3.invalid:3900"]) }
    func testSilentHost() async throws { try await assertUploadReportsStorage(["S3_ENDPOINT": "http://10.255.255.1:3900"]) }
}

/// `App storage-check`: the operator learns what is wrong.
final class StorageCheckTests: XCTestCase {
    private func problem(_ change: [String: String]) async throws -> String? {
        _ = try TestS3.config()
        return await StorageCheckCommand.problem(environment: (TestS3.environment ?? [:]).merging(change) { $1 })
    }

    func testWorkingStoreHasNoProblemAndLeavesNothing() async throws {
        let none = try await problem([:])
        XCTAssertNil(none)
        let left = try await TestS3.store().list(prefix: ".check/")
        XCTAssertEqual(left.map(\.key), [])
    }

    func testEachFailureNamesItsSetting() async throws {
        let secret = String(repeating: "9", count: 64)
        for (change, expected) in [(["S3_SECRET_KEY": secret], "S3_SECRET_KEY"), (["S3_BUCKET": "no-such-bucket"], "S3_BUCKET"),
                                   (["S3_ENDPOINT": "http://127.0.0.1:1"], "S3_ENDPOINT")] {
            let text = try await problem(change) ?? ""
            XCTAssertTrue(text.contains(expected), "\(change.keys): \(text)")
            XCTAssertFalse(text.contains(secret))
        }
    }
}
