import Foundation
import NIOCore
import HubCore

// Pflege F6EBE570: Dateien zwischen Arbeitsverzeichnis und Objektspeicher, einmal für OCR, Miniaturen, Export und Import.
enum DMSFiles {
    /// Datei als Strom lesen (Stücke der Objektspeichergröße); der Griff wird am Ende geschlossen.
    static func stream(_ url: URL) throws -> ByteStream {
        let box = UnsafeSendableBox(try FileHandle(forReadingFrom: url))
        return ByteStream(unfolding: {
            guard let d = try box.value.read(upToCount: objectStoreChunkSize), !d.isEmpty else { try? box.value.close(); return nil }
            return ByteBuffer(data: d)
        })
    }

    /// Strom in eine neue Datei (0600) schreiben. `unwritable`: Fehler des Aufrufers, wenn die Datei nicht angelegt werden kann.
    static func copy(_ stream: ByteStream, to url: URL, unwritable: any Error) async throws {
        guard FileManager.default.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600]) else { throw unwritable }
        let h = try FileHandle(forWritingTo: url)
        defer { try? h.close() }
        for try await chunk in stream { try h.write(contentsOf: Data(buffer: chunk)) }
    }
}
