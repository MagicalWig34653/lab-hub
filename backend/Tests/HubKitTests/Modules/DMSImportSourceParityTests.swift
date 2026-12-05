import XCTVapor
import AsyncHTTPClient
@testable import HubCore
@testable import HubKit
@testable import HubModuleDMS

// Karte 5DE9B9A1: dieselben erfundenen Daten über beide Paperless-Quellen (Export-Manifest und REST-API) ergeben dieselben Stammdaten und gemeinsamen Dokumentfelder.
// Die API läuft als Server in diesem Prozess (127.0.0.1); Dateiverweise, Prüfsummen und Fassungen unterscheiden die Quellen und kommen hier nicht vor.

final class DMSImportSourceParityTests: XCTestCase {
    private typealias Row = (id: Int, fields: [String: Any])

    private let references: [(model: String, route: String, rows: [Row])] = [
        ("documents.correspondent", "correspondents", [(1, ["name": "Beispiel GmbH", "match": "beispiel", "matching_algorithm": 3, "is_insensitive": false])]),
        ("documents.documenttype", "document_types", [(2, ["name": "Rechnung"])]),
        ("documents.tag", "tags", [(3, ["name": "offen", "color": "#ff0000"])]),
        ("documents.storagepath", "storage_paths", [(4, ["name": "Ablage", "path": "{{ created_year }}/{{ title }}"])]),
        ("documents.customfield", "custom_fields", [(5, ["name": "Status", "data_type": "select",
            "extra_data": ["select_options": ["frei", ["id": "a1", "label": "neu"], ["id": 7, "label": "alt"]]]])]),
    ]
    private let documents: [Row] = [
        (10, ["title": "Synthetisch", "content": "erfundener Text", "created": "2025-03-04", "added": "2025-03-05T10:00:00Z", "archive_serial_number": 42,
              "correspondent": 1, "document_type": 2, "storage_path": 4, "tags": [3], "owner": 1]),
        // nur `created_date` (Ausweichschlüssel): muss in beiden Quellen gleich gelesen werden
        (11, ["title": "Nur Datum", "created_date": "2024-12-31"]),
    ]
    private let note: [String: Any] = ["note": "Notiz", "created": "2025-03-06T08:00:00Z"]

    private func exportSource() throws -> PaperlessExportSource {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lh-parity-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        func entry(_ model: String, _ pk: Int, _ fields: [String: Any]) -> [String: Any] { ["model": model, "pk": pk, "fields": fields] }
        var manifest = references.flatMap { kind in kind.rows.map { entry(kind.model, $0.id, $0.fields) } }
        manifest += documents.map { entry("documents.document", $0.id, $0.fields.merging(["original_filename": "scan.pdf"]) { a, _ in a }) }
        manifest.append(entry("documents.note", 20, note.merging(["document": 10]) { a, _ in a }))
        manifest.append(entry("documents.customfieldinstance", 30, ["document": 10, "field": 5, "value_select": "a1"]))
        try JSONSerialization.data(withJSONObject: manifest).write(to: dir.appendingPathComponent("manifest.json"))
        return try PaperlessExportSource(dir: dir, key: "export:parity")
    }

    private func apiSource() async throws -> PaperlessAPISource {
        let app = try await Application.make(.testing)
        func serve(_ route: String, _ rows: [[String: Any]]) throws {
            let body = String(decoding: try JSONSerialization.data(withJSONObject: ["count": rows.count, "next": NSNull(), "results": rows]), as: UTF8.self)
            app.get("api", .constant(route)) { _ in body }
        }
        for kind in references { try serve(kind.route, kind.rows.map { $0.fields.merging(["id": $0.id]) { a, _ in a } }) }
        try serve("documents", documents.map { row in
            var f = row.fields.merging(["id": row.id, "original_file_name": "scan.pdf"]) { a, _ in a }
            if row.id == 10 {
                f["notes"] = [note.merging(["id": 20]) { a, _ in a }]
                f["custom_fields"] = [["field": 5, "value": "a1"]]
            }
            return f
        })
        try await app.server.start(address: .hostname("127.0.0.1", port: 0))
        addTeardownBlock { await app.server.shutdown(); try? await app.asyncShutdown() }
        var policy = PaperlessEndpoint.Policy(); policy.insecureDev = true
        let endpoint = try PaperlessEndpoint.parse("http://127.0.0.1:\(try XCTUnwrap(app.http.server.shared.localAddress?.port))", policy: policy)
        let client = HTTPClient(eventLoopGroupProvider: .singleton, configuration: PaperlessAPISource.clientConfiguration(host: nil, pinnedIP: nil))
        addTeardownBlock { try? await client.shutdown() }
        return PaperlessAPISource(endpoint: endpoint, token: "synthetic-token", tempRoot: FileManager.default.temporaryDirectory, client: client)
    }

    private func docs(_ source: any PaperlessSource) async throws -> [String] {
        var out: [String] = []
        try await source.pages(size: 10) { page, _ in out += page.map { String(describing: $0) } }
        return out
    }

    func testAK5DE9B9A1_1_bothSourcesReadTheSameReferences() async throws {
        let export = try await exportSource().references(), api = try await apiSource().references()
        let kinds: [KeyPath<PLReferences, [PLEntity]>] = [\.correspondents, \.types, \.tags, \.paths, \.fields]
        for kind in kinds {
            XCTAssertEqual(export[keyPath: kind].count, 1)
            XCTAssertEqual(export[keyPath: kind].map { String(describing: $0) }, api[keyPath: kind].map { String(describing: $0) })
        }
        XCTAssertEqual(api.fields.first?.options, [PLOption(id: nil, label: "frei"), PLOption(id: "a1", label: "neu"), PLOption(id: "7", label: "alt")])
    }

    func testAK5DE9B9A1_2_bothSourcesReadTheSameDocumentFields() async throws {
        let export = try await docs(exportSource()), api = try await docs(apiSource())
        XCTAssertEqual(export.count, 2)
        XCTAssertEqual(export, api)
    }
}
