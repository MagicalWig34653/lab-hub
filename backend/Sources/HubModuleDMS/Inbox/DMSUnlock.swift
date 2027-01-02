import Vapor
import Fluent
import SQLKit
import HubCore

// Card E6DED770: a password for a protected PDF. The password goes to `qpdf` on its standard input and nowhere else:
// not into the database, the log, the audit trail, a job, an argument list or a file. The original stays as it is;
// the unlocked copy is kept as the archive file, which the reader then works from.
enum DMSUnlock {
    static func unlock(_ document: UUID, password: String, tenant: UUID, actor: UUID, quotaBytes: Int64, config: ObjectStoreConfig, requestID: String,
                       logger: Logger, on db: any Database) async throws -> DMSProcessingOut {
        guard (1...256).contains(password.count), !password.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else { throw DMSError.invalid("password") }
        let s = try sql(db)
        guard let doc = try await s.raw("SELECT trashed_at FROM dms_documents WHERE tenant_id = \(bind: tenant) AND id = \(bind: document)").first() else { throw DMSError.notFound }
        if try doc.decode(column: "trashed_at", as: Date?.self) != nil { throw DMSError.trashed }
        guard let status = try await DMSOCR.status(document: document, tenant: tenant, on: s), status.state == "failed_permanent", status.error_code == "pdf_encrypted",
              let sha = try await s.raw("SELECT sha256 FROM dms_document_files WHERE tenant_id = \(bind: tenant) AND document_id = \(bind: document) AND role = 'original'")
                  .first()?.decode(column: "sha256", as: String.self)
        else { throw HubError(.conflict, "password_not_needed") }

        let work = FileManager.default.temporaryDirectory.appendingPathComponent("lh-unlock-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: work) }
        let store = try config.makeStore(db: s)
        let input = work.appendingPathComponent("input.pdf"), output = work.appendingPathComponent("unlocked.pdf")
        try await DMSFiles.copy(try await store.get(try ObjectKey(tenantID: tenant, sha256: sha)), to: input, unwritable: OCRFailure(code: "workdir_unwritable", permanent: false))
        let result = try await ToolProcess.run("qpdf", ["--password-file=-", "--decrypt", input.path, output.path], workDir: work, timeout: 60,
                                               memoryBytes: 1 << 30, inheritEnvironment: false, stdin: Data((password + "\n").utf8))
        // 3 = done with warnings
        guard result.exitCode == 0 || result.exitCode == 3 else {
            if result.exitCode == 127 { throw HubError(.serviceUnavailable, "pdf_tool_missing") }
            throw DMSError.invalid("password", result.stderr.contains("invalid password") ? "wrong_password" : "unreadable_file")
        }
        let stored = try await store.put(tenant: tenant, stream: try DMSFiles.stream(output), expectedSHA256: nil)
        do {
            try await dmsTransaction(db) { _, s in
                _ = try await s.raw("SELECT 1 AS x FROM dms_documents WHERE tenant_id = \(bind: tenant) AND id = \(bind: document) FOR UPDATE").first()
                let file = try await DMSUpload.registerWithinQuota(stored, backend: store.kind, contentType: "application/pdf", quotaBytes: quotaBytes, on: s)
                try await s.raw("""
                    INSERT INTO dms_document_files (tenant_id, document_id, role, file_id, mime, size_bytes, sha256)
                    VALUES (\(bind: tenant), \(bind: document), 'archive', \(bind: file), 'application/pdf', \(bind: stored.size), \(bind: stored.key.sha256))
                    ON CONFLICT (document_id, role) WHERE role IN ('archive', 'thumbnail') DO NOTHING
                    """).run()
                try await AuditLog.record(AuditEvent(action: "dms.document.unlocked", actor: actor, tenant: tenant, subjectType: "dms.document", subjectID: document.uuidString,
                                                     requestID: requestID), on: s)
            }
        } catch {
            await DMSUpload.discardIfUnreferenced(stored.key, config: config, db: db, logger: logger)
            throw error
        }
        return try await DMSOCR.retryPermanent(document: document, tenant: tenant, actor: actor, requestID: requestID, priority: DMSOCR.priorityManual, on: db)
    }
}
