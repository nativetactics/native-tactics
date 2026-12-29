import XCTest
import Foundation
import Darwin
@testable import NativeTactics

final class InstalledLargeFileTests: XCTestCase {
    func testFingerprintUsesBoundedMemory() throws {
        let fm = FileManager.default
        let image = fm.temporaryDirectory.appendingPathComponent("engine-read-\(UUID().uuidString)")
        let fd = open(image.path, O_RDWR | O_EXCL | O_CREAT | O_CLOEXEC, 0o600)
        guard fd >= 0 else { XCTFail("create failed"); return }
        defer {
            close(fd)
            try? fm.removeItem(at: image)
        }
        let length = 256 << 20
        XCTAssertEqual(ftruncate(fd, Int64(length)), 0)
        var old = rusage(), new = rusage()
        XCTAssertEqual(getrusage(RUSAGE_SELF, &old), 0)
        let actual = try EngineKit.fingerprint(image, size: length)
        XCTAssertEqual(actual, "a6d72ac7690f53be6ae46ba88506bd97302a093f7108472bd9efc3cefda06484")
        XCTAssertEqual(getrusage(RUSAGE_SELF, &new), 0)
        print("Fingerprint peak growth \(new.ru_maxrss - old.ru_maxrss) bytes")
        XCTAssertLessThan(new.ru_maxrss - old.ru_maxrss, 64 << 20)
        XCTAssertThrowsError(try EngineKit.fingerprint(image, size: length + 1))
    }
}
