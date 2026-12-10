import Vapor

/// Allows another module to add its own authorized report to the document archive job.
package protocol DocumentArchiveExporting: HubModule {
    func enqueueArchive(documentIDs: [UUID], reportYear: Int, files: [String: Data], request: Request) async throws -> Response
}
