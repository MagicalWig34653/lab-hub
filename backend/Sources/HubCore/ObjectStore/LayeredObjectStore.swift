import Foundation
import SQLKit

/// `OBJECT_STORE=s3` keeps earlier documents readable: new objects go to `primary`, objects stored before the switch stay where they are
/// (`earlier`: database, volume). Reads ask the earlier stores first, so old documents do not depend on the S3 server. Deletes reach every store.
public struct LayeredObjectStore: ObjectStore {
    public var kind: ObjectStoreKind { primary.kind }
    let primary: any OrphanSweepableStore
    let earlier: [any OrphanSweepableStore]
    private var all: [any OrphanSweepableStore] { earlier + [primary] }

    public func put(tenant: UUID, stream: ByteStream, expectedSHA256: String?) async throws -> StoredObject {
        try await primary.put(tenant: tenant, stream: stream, expectedSHA256: expectedSHA256)
    }

    public func get(_ key: ObjectKey) async throws -> ByteStream {
        for store in earlier where try await store.exists(key) { return try await store.get(key) }
        return try await primary.get(key)
    }

    public func exists(_ key: ObjectKey) async throws -> Bool {
        for store in all where try await store.exists(key) { return true }
        return false
    }

    public func delete(_ key: ObjectKey) async throws {
        for store in all { try await store.delete(key) }
    }
}

extension LayeredObjectStore: OrphanSweepableStore {
    package func unreferencedObjects(tenant: UUID, graceSeconds: Int, on db: any SQLDatabase) async throws -> UnreferencedObjects {
        var stale: Set<String> = [], young = 0
        for store in all {
            let found = try await store.unreferencedObjects(tenant: tenant, graceSeconds: graceSeconds, on: db)
            stale.formUnion(found.stale); young += found.young
        }
        return UnreferencedObjects(stale: stale.sorted(), young: young)
    }

    package func deleteIfStale(_ key: ObjectKey, graceSeconds: Int, on db: any SQLDatabase) async throws -> Bool {
        var deleted = false
        for store in all where try await store.deleteIfStale(key, graceSeconds: graceSeconds, on: db) { deleted = true }
        return deleted
    }

    package func sweepStaging(tenant: UUID, graceSeconds: Int, on db: any SQLDatabase) async throws -> Int {
        var removed = 0
        for store in all { removed += try await store.sweepStaging(tenant: tenant, graceSeconds: graceSeconds, on: db) }
        return removed
    }
}
