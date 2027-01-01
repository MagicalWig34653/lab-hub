import XCTest
@testable import HubModuleDMS

/// Card 02AB965A, AK-FO-5: the proposal and the draft check as pure functions. Invented data only.
final class DMSFolderProposalTests: XCTestCase {
    private let docs = (0..<20).map { _ in UUID() }
    private func source(_ kind: DMSFolderSource, _ name: String, _ documents: [Int]) -> DMSFolderProposal.Source { .init(kind: kind, id: UUID(), name: name, documents: Set(documents.map { docs[$0] })) }
    private func paths(_ out: DMSFolderProposalOut) -> [String] {
        var known: [String: String] = [:]
        return out.folders.map { f in let path = (f.parent_key.flatMap { known[$0] }.map { $0 + "/" } ?? "") + f.name; known[f.key] = path; return path }
    }

    func testAKFO5_tagsNestAndMarksStayOut() {
        let out = DMSFolderProposal.make(sources: [
            source(.tag, "Arzt", [0, 1, 2, 3, 4]), source(.tag, "Zahnarzt", [0, 1, 2]), source(.tag, "Krone", [0, 1]), source(.tag, "Einzeln", [3]),
            source(.tag, " neu ", [0, 5]), source(.tag, "Alles", Array(0..<12)), source(.documentType, "arzt", [7]), source(.storagePath, "Haus/Strom / 2026", [8])
        ], inbox: 12, existing: [], saved: [])
        XCTAssertEqual(paths(out), ["Haus", "Haus/Strom", "Haus/Strom/2026", "Arzt", "Arzt/Zahnarzt", "Arzt/Zahnarzt/Krone", "Einzeln"], "one single document proves no nesting; a type with a known name joins that folder")
        XCTAssertEqual(out.items.compactMap(\.source_name), ["Haus/Strom / 2026", "Krone", "Zahnarzt", "Einzeln", "Arzt", "arzt"])
        XCTAssertEqual(Set(out.items.suffix(2).compactMap(\.folder_key)).count, 1)
    }

    func testAKFO5_keepsWhatIsConfirmedAndReusesFolders() {
        let doctor = source(.tag, "Arzt", [0, 1, 2]), dentist = source(.tag, "Zahnarzt", [0, 1]), car = source(.tag, "Auto", [4])
        let health = UUID(), garage = UUID()
        let saved = [DMSFolderMappingItem(source_kind: "tag", source_id: doctor.id, source_name: "Arzt", folder_id: health, folder_name: "Gesundheit")]
        let out = DMSFolderProposal.make(sources: [doctor, dentist, car], inbox: 5, existing: [(garage, "AUTO", health), (health, "Gesundheit", nil)], saved: saved)
        XCTAssertEqual(out.items.first, saved[0])
        XCTAssertEqual(out.folders, [DMSFolderDraft(key: "n1", name: "Zahnarzt", parent_id: health)], "below the folder the bigger tag already has")
        XCTAssertEqual(out.items.last?.folder_id, garage, "an existing folder with the name is used")
        // the same answer every time
        XCTAssertEqual(DMSFolderProposal.make(sources: [car, dentist, doctor], inbox: 5, existing: [(garage, "AUTO", health), (health, "Gesundheit", nil)], saved: saved).items, out.items)
    }

    func testAKFO5_depthEqualTagsAndOddNames() {
        let deep = source(.storagePath, (1...15).map { "E\($0)" }.joined(separator: "/"), [0]), same = [source(.tag, "A", [1, 2]), source(.tag, "B", [1, 2])]
        let out = DMSFolderProposal.make(sources: [deep, source(.storagePath, " / ", [3])] + same, inbox: 4, existing: [], saved: [])
        XCTAssertEqual(out.folders.filter { $0.name.hasPrefix("E") }.count, DMSFolders.maxDepth)
        XCTAssertEqual(out.folders.filter { ["A", "B"].contains($0.name) }.compactMap(\.parent_key), [], "equal tags stand side by side")
        XCTAssertFalse(out.items.contains { $0.source_name == " / " })
        XCTAssertEqual(DMSFolderProposal.make(sources: [source(.tag, String(repeating: "ä\u{7}", count: 150), [0])], inbox: 1, existing: [], saved: []).folders.first?.name.count, 100)
    }

    func testAKFO5_draftMayOnlyNameEarlierParents() throws {
        func field(_ folders: [[String: DMSJSON]]) -> String? {
            do { _ = try DMSFolderMapping.parse(["folders": .array(folders.map { .object($0) })]); return nil } catch { return "\(error)" }
        }
        XCTAssertNil(field([["key": .string("a"), "name": .string("A")], ["key": .string("b"), "name": .string("B"), "parent_key": .string("a")]]))
        for folders in [[["key": .string("a"), "name": .string("A"), "parent_key": .string("a")]], [["key": .string("a"), "name": .string("A")], ["key": .string("a"), "name": .string("B")]],
                        [["name": .string("A")]], [["key": .string("a"), "name": .string("A"), "colour": .string("red")]]] as [[[String: DMSJSON]]] { XCTAssertNotNil(field(folders)) }
    }
}
