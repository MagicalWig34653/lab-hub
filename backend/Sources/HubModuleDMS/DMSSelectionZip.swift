import Vapor
import Fluent
import SQLKit
import NIOConcurrencyHelpers
import HubCore

// Card 62A39513: the originals of a selection as one ZIP, built while it is sent (no temporary file, one document in memory at a time).
enum DMSSelectionZip {
    struct Body: Decodable { let ids: [UUID] }

    private struct Entry: Sendable { let id: UUID; let title: String; let sha256: String; let mime: String }

    static func response(_ req: Request, module: DMSModule) async throws -> Response {
        let tenant = try req.requireTenant().tenantID, user = try req.requireAuth().user.id, requestID = req.requestId
        guard let body = try? req.content.decode(Body.self), !body.ids.isEmpty else { throw DMSError.invalid("ids", "required") }
        let s = try sql(req.db)
        let entries = try await s.raw("""
            SELECT d.id, d.title, f.sha256, f.mime FROM dms_documents d
            JOIN LATERAL (SELECT sha256, mime FROM dms_document_files WHERE tenant_id = d.tenant_id AND document_id = d.id AND role = 'original' ORDER BY created_at, id LIMIT 1) f ON true
            WHERE d.tenant_id = \(bind: tenant) AND d.trashed_at IS NULL AND d.id = ANY(\(bind: body.ids)::uuid[])
            ORDER BY lower(d.title), d.id
            """).all().map {
            Entry(id: try $0.decode(column: "id", as: UUID.self), title: try $0.decode(column: "title", as: String.self),
                  sha256: try $0.decode(column: "sha256", as: String.self), mime: try $0.decode(column: "mime", as: String.self))
        }
        // A foreign or unknown id is not found, as for a single document.
        guard entries.count == Set(body.ids).count else { throw DMSError.notFound }
        try await dmsTransaction(req.db) { _, tx in
            for entry in entries {
                try await AuditLog.record(AuditEvent(action: "dms.document.downloaded", actor: user, tenant: tenant, subjectType: "dms.document", subjectID: entry.id.uuidString,
                                                     meta: ["role": .token("original")], requestID: requestID), on: tx)
            }
        }
        let store = try module.makeStore(req)
        var headers = HTTPHeaders()
        headers.contentType = HTTPMediaType(type: "application", subType: "zip")
        headers.replaceOrAdd(name: .contentDisposition, value: "attachment; filename=\"dokumente.zip\"")
        headers.replaceOrAdd(name: .cacheControl, value: "no-store")
        return Response(status: .ok, headers: headers, body: .init(managedAsyncStream: { writer in
            let pending = NIOLockedValueBox(Data())
            let zip = ZIPWriter(timestamp: Date()) { piece in pending.withLockedValue { $0.append(piece) } }
            func flush() async throws {
                let data = pending.withLockedValue { data in defer { data = Data() }; return data }
                if !data.isEmpty { try await writer.writeBuffer(ByteBuffer(data: data)) }
            }
            var used: Set<String> = []
            for entry in entries {
                let ext = DMSDownload.ext(for: entry.mime), base = DMSExport.safeName(entry.title)
                var name = "\(base).\(ext)", number = 2
                while !used.insert(name.lowercased()).inserted { name = "\(base) (\(number)).\(ext)"; number += 1 }
                _ = try await zip.add(name: name, stream: try await store.get(try ObjectKey(tenantID: tenant, sha256: entry.sha256)))
                try await flush()
            }
            try zip.finish()
            try await flush()
        }))
    }
}
