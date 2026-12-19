import Crypto
import Foundation
import XCTest
@testable import HubCore

/// Hex text and ISO-8601 date text have exactly one implementation each in the backend.
final class SharedFormatTests: XCTestCase {
    func testHexStringKeepsLeadingZeros() {
        // SHA-256 of "286" starts with two zero bytes.
        XCTAssertEqual(SHA256.hash(data: Data("286".utf8)).hexString,
                       "00328ce57bbc14b33bd6695bc8eb32cdf2fb5f3a7d89ec14a42825e15d39df60")
        XCTAssertEqual([UInt8]([0x00, 0x0f, 0xa0, 0xff]).hexString, "000fa0ff")
        XCTAssertEqual([UInt8]().hexString, "")
    }

    func testIsoIsUTCWithoutFraction() {
        XCTAssertEqual(iso(Date(timeIntervalSince1970: 0.75)), "1970-01-01T00:00:00Z")
    }

    func testSourcesHoldNoPrivateCopies() throws {
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources")
        var found: [String: [String]] = [:]
        let needles = ["\"%02x\"", "ISO8601DateFormatter().string(from", "format.string(from: at)"]
        let files = try XCTUnwrap(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
        for case let file as URL in files where file.pathExtension == "swift" {
            for line in try String(contentsOf: file, encoding: .utf8).split(separator: "\n") {
                for needle in needles where line.contains(needle) { found[needle, default: []].append(file.lastPathComponent) }
            }
        }
        XCTAssertEqual(found["\"%02x\""], ["Hex.swift"])
        XCTAssertEqual(found["ISO8601DateFormatter().string(from"], ["AuthRoutes.swift"])
        XCTAssertNil(found["format.string(from: at)"])
    }
}
