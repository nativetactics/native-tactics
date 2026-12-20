import XCTest
@testable import NativeTactics

final class BuildVolumeLogTests: XCTestCase {
    func testRealTemporaryVolumeWithoutIdentifyingPaths() throws {
        let container = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        let folder = container.appendingPathComponent("private-name-" + UUID().uuidString)
        let info = try XCTUnwrap(BuildVolumeLog.read(container.path))
        let kind = try XCTUnwrap(info.type)
        XCTAssertFalse(kind.isEmpty)
        XCTAssertNotNil(info.bytes)
        let line = BuildVolumeLog.line(work: folder.path, staging: container.path, destination: folder.path)
        XCTAssertEqual(line.components(separatedBy: kind + " ").count, 4)
        XCTAssertFalse(line.contains("private-name-") || line.contains("/") || line.contains("\n"))
    }

    func testAnAbsentVolumeDoesNotFallBackToRoot() {
        let line = BuildVolumeLog.line(work: "/Volumes/NotMounted/future", staging: "relative",
                                       destination: "/Volumes/NotMounted") { path in
            if ["/", "/Volumes"].contains(path) { XCTFail("Read a different volume") }
            return nil
        }
        XCTAssertEqual(line.components(separatedBy: L.t("unknown", "нет данных")).count, 4)
    }

    func testMissingFoldersAndPrivacy() {
        var paths: [String] = []
        let line = BuildVolumeLog.line(work: "/Private/cache/title", staging: "/Local/temp",
                                       destination: "/Volumes/PrivateDisk/games") { path in
            paths.append(path)
            switch path {
            case "/Private": return .init(type: "apfs", bytes: (15 << 30) - 1)
            case "/Local/temp": return .init(type: "hfs", bytes: 42 << 30)
            case "/Volumes/PrivateDisk": return .init(type: "exfat", bytes: 0)
            default: return nil
            }
        }
        XCTAssertEqual(paths, ["/Private/cache/title", "/Private/cache", "/Private", "/Local/temp",
                               "/Volumes/PrivateDisk/games", "/Volumes/PrivateDisk"])
        XCTAssertTrue(line.contains("apfs 14 ") && line.contains("hfs 42 ") && line.contains("exfat 0 "))
        XCTAssertFalse(line.contains("/") || line.contains("Private") || line.contains("title") || line.contains("\n"))
    }

    func testMissingMountInaccessibleParentAndPartialValues() {
        var paths: [String] = []
        let line = BuildVolumeLog.line(work: "/Volumes/Gone/cache", staging: "/Denied",
                                       destination: "/Local") { path in
            paths.append(path)
            if path == "/Denied" { return .init(type: "apfs", bytes: nil) }
            if path == "/Local" { return .init(type: "/Secret\n", bytes: 7 << 30) }
            return nil
        }
        XCTAssertEqual(paths, ["/Volumes/Gone/cache", "/Volumes/Gone", "/Denied", "/Local"])
        XCTAssertTrue(line.contains("apfs ? ") && line.contains("? 7 "))
        XCTAssertFalse(line.contains("Gone") || line.contains("Secret") || line.contains("\n"))
    }

    func testCapacityBoundsAndAbsentProperties() {
        XCTAssertEqual(BuildVolumeLog.available(blocks: 262144, size: 4096), 1 << 30)
        XCTAssertNil(BuildVolumeLog.available(blocks: .max, size: 4096))
        XCTAssertNil(BuildVolumeLog.available(blocks: 4, size: 0))
        var paths: [String] = []
        let line = BuildVolumeLog.line(work: "/Denied", staging: "/Missing", destination: "/") { path in
            paths.append(path)
            return path == "/Denied" ? .init(type: nil, bytes: nil) : nil
        }
        XCTAssertEqual(paths, ["/Denied", "/Missing", "/", "/"])
        XCTAssertTrue(line.contains(L.t("unknown", "нет данных")))
    }
}
