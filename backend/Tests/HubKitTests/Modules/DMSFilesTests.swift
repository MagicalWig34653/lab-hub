import XCTest
import NIOCore
@testable import HubCore
@testable import HubModuleDMS

/// Pflege F6EBE570: die gemeinsamen Datei-Helfer des DMS (ohne Datenbank).
final class DMSFilesTests: XCTestCase {
    private struct Unwritable: Error {}

    func testStreamChunksCopyKeepsBytesAndHandleIsClosed() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("labhub-dmsfiles-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let src = dir.appendingPathComponent("in.bin"), dst = dir.appendingPathComponent("out.bin")
        let data = Data((0..<(objectStoreChunkSize + 1)).map { UInt8(truncatingIfNeeded: $0 &* 31) })
        try data.write(to: src)

        var pieces: [Int] = []
        let counted = try DMSFiles.stream(src)
        var all = Data()
        for try await c in counted { pieces.append(c.readableBytes); all.append(Data(buffer: c)) }
        XCTAssertEqual(pieces, [objectStoreChunkSize, 1])
        XCTAssertEqual(all, data)

        try await DMSFiles.copy(try DMSFiles.stream(src), to: dst, unwritable: Unwritable())
        XCTAssertEqual(try Data(contentsOf: dst), data)
        XCTAssertEqual((try FileManager.default.attributesOfItem(atPath: dst.path)[.posixPermissions] as? Int), 0o600)

        // Griff geschlossen: nach dem Strom bleibt kein offener Deskriptor übrig.
        let before = try FileManager.default.contentsOfDirectory(atPath: "/dev/fd").count
        for _ in 0..<50 { for try await _ in try DMSFiles.stream(src) {} }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: "/dev/fd").count, before)
    }

    func testCopyThrowsCallersErrorWhenFileCannotBeCreated() async throws {
        let bad = URL(fileURLWithPath: "/nonexistent-\(UUID().uuidString)/x")
        let empty = ByteStream(unfolding: { nil })
        do { try await DMSFiles.copy(empty, to: bad, unwritable: Unwritable()); XCTFail("erwartet Fehler") }
        catch { XCTAssertTrue(error is Unwritable) }
    }
}
