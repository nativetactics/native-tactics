import CryptoKit
import XCTest
@testable import NativeTactics

final class NUPReadTests: XCTestCase {
    let title: UInt64 = 0x0400000000001000

    private func sample(_ body: (URL, Data) throws -> Void) throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".nup")
        defer { try? FileManager.default.removeItem(at: url) }
        try SelfTest.writeMinimalNUP(to: url, titleID: title, hasDLC: true)
        try body(url, Data(contentsOf: url))
    }

    private func u64(_ value: Int) -> Data {
        withUnsafeBytes(of: UInt64(value).littleEndian) { Data($0) }
    }

    private func number(_ data: Data, _ offset: Int) -> Int {
        Int(UInt64(littleEndian: data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset, as: UInt64.self) }))
    }

    // Move the entire payload above 4 GiB without allocating a large buffer or reading a game.
    func testWideOffsetsReadOnlyHeaderTOCAndProgramMetadata() throws {
        try sample { url, original in
            var data = original
            let shift = 1 << 33
            let blob = number(data, 56)
            let toc = 0x80..<(0x80 + number(data, 16))
            let files = 0x80 + 0x30 + 2 * 0x40 + 3 * 0x18
            for offset in [56, 64, files + 16, files + 0x50 + 16] {
                let value = number(data, offset)
                data.replaceSubrange(offset..<(offset + 8), with: u64(value + shift))
            }
            let digest = SHA256.hash(data: data[toc])
            data.replaceSubrange(24..<56, with: Data(digest))
            var seen = [Range<Int>]()
            let id = try NxNativeInput.scanNUP(length: data.count + shift) { range in
                seen.append(range)
                if range.upperBound <= blob { return data.subdata(in: range) }
                guard range.lowerBound >= shift + blob else { throw CocoaError(.fileReadCorruptFile) }
                return data.subdata(in: (range.lowerBound - shift)..<(range.upperBound - shift))
            }
            XCTAssertNil(id.error)
            XCTAssertTrue(id.hasEmbeddedDLC)
            XCTAssertEqual(id.titleID, String(format: "%016llX", title))
            XCTAssertEqual(seen, [0..<0x80, toc, (shift + blob)..<(shift + blob + 0x100)])
            let plain = NxNativeInput.validateNUP(url)
            XCTAssertNil(plain.error)
            XCTAssertEqual(plain.titleID, id.titleID)
            XCTAssertEqual(plain.hasEmbeddedDLC, id.hasEmbeddedDLC)
        }
    }

    func testIncompleteReadAndDamagedRecords() throws {
        try sample { url, original in
            for fail in 1...3 {
                var count = 0
                XCTAssertThrowsError(try NxNativeInput.scanNUP(length: original.count) { range in
                    count += 1
                    return original.subdata(in: count == fail ? range.dropLast() : range)
                })
            }
            for index in [0x80, number(original, 56) + 10] {
                var damaged = original
                damaged[index] ^= 1
                try damaged.write(to: url)
                XCTAssertNotNil(NxNativeInput.validateNUP(url).error)
            }
            try original.dropLast().write(to: url)
            XCTAssertNotNil(NxNativeInput.validateNUP(url).error)
        }
    }

    func testContentTagMatchesPreviousFormatAcrossChunks() throws {
        try sample { url, original in
            var values = Set<String>()
            let large = original + Data(repeating: 19, count: 2 * 256 * 1024 + 19)
            var changed = large
            changed[256 * 1024 + 7] ^= 1
            let seconds = 1_700_000_000
            for data in [Data(), original, large, changed] {
                try data.write(to: url)
                try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: Double(seconds))],
                                                      ofItemAtPath: url.path)
                var hash = SHA256()
                hash.update(data: Data((url.standardizedFileURL.path + String(data.count) + String(seconds)).utf8))
                hash.update(data: Data(SHA256.hash(data: data)))
                let expected = hash.finalize().prefix(8).map { String(format: "%02x", $0) }.joined()
                let actual = NxNativeInput.contentTag([url.path])
                XCTAssertEqual(actual, expected)
                values.insert(actual)
            }
            XCTAssertEqual(values.count, 4)
        }
    }
}
