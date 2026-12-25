import Foundation

/// A capacity reading belongs to the exact volume that will receive the data.
/// A missing read must not silently become zero or a reading from the root disk.
enum BuildCapacity {
    static func available(_ directory: URL,
                          important: (URL) -> Int64? = { url in
                              (try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
                                  .volumeAvailableCapacityForImportantUsage
                          },
                          filesystem: (String) -> UInt64? = { BuildVolumeLog.read($0)?.bytes }) -> UInt64? {
        let first = important(directory)
        if let first, first > 0 { return UInt64(first) }
        return filesystem(directory.path)
    }

    /// The firmware installer holds two copies at peak. Count the new data
    /// only. Existing files are already excluded from the available amount.
    static func firmwarePeak(_ packages: [[String: Any]]) -> UInt64? {
        var needed: UInt64 = 0
        for package in packages {
            guard let size = package["size"] as? Int, size >= 0 else { return nil }
            let (total, overflow) = needed.addingReportingOverflow(UInt64(size))
            guard !overflow else { return nil }
            needed = total
        }
        let (peak, overflow) = needed.multipliedReportingOverflow(by: 2)
        return overflow ? nil : peak
    }

    /// The staging directory already occupies its own volume. A direct rename
    /// does not need another payload. When copying, count one extra payload on
    /// the destination, including nested bundles. Never follow symlinks.
    static func exceeds(_ app: URL, free: UInt64) -> Bool? {
        let keys: [URLResourceKey] = [.isSymbolicLinkKey, .isRegularFileKey, .fileSizeKey]
        let wanted = Set(keys)
        var failed = false
        guard let files = FileManager.default.enumerator(at: app, includingPropertiesForKeys: keys,
                options: [], errorHandler: { _, _ in failed = true; return false }) else { return nil }
        var remaining = free
        for case let file as URL in files {
            guard let values = try? file.resourceValues(forKeys: wanted) else { return nil }
            if values.isSymbolicLink == true { files.skipDescendants(); continue }
            guard values.isRegularFile == true else { continue }
            guard let size = values.fileSize, size >= 0 else { return nil }
            if UInt64(size) > remaining { return true }
            remaining -= UInt64(size)
        }
        return failed ? nil : false
    }

    static func checkCopy(_ app: URL, target: URL,
                          space: (URL) -> UInt64? = { available($0) },
                          estimate: (URL, UInt64) -> Bool? = exceeds,
                          warning: (String) -> Void) throws {
        guard let free = space(target) else { return }
        guard free > 0 else {
            throw BuildError.message(L.t("Not enough free disk space. Free up a few gigabytes and try again.",
                                         "Недостаточно свободного места на диске. Освободите несколько гигабайт и повторите."))
        }
        // Sparse files, compression, clones and quotas make a positive capacity
        // advisory. The verified swap remains authoritative.
        if estimate(app, free) == true {
            warning(L.build("The copy may need more space on the destination drive. The current app will stay in place until the copy is verified.",
                            "На диске назначения может не хватить места. Текущая игра останется на месте до проверки копии."))
        }
    }
}
