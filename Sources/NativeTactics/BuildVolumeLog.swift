import Darwin

/// Diagnostic only. Neither paths nor mounted volume names belong in this line.
enum BuildVolumeLog {
    struct Info {
        let type: String?
        let bytes: UInt64?
    }

    /// Only ENOENT permits trying a parent. Do not mask an inaccessible mount with another disk.
    static func read(_ path: String) -> Info? {
        var fs = statfs()
        guard statfs(path, &fs) == 0 else {
            return errno == ENOENT ? nil : Info(type: nil, bytes: nil)
        }
        let type = withUnsafeBytes(of: &fs.f_fstypename) {
            String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self)
        }
        return Info(type: type, bytes: available(blocks: UInt64(fs.f_bavail), size: UInt64(fs.f_bsize)))
    }

    static func available(blocks: UInt64, size: UInt64) -> UInt64? {
        let (bytes, overflow) = blocks.multipliedReportingOverflow(by: size)
        return size == 0 || overflow ? nil : bytes
    }

    static func line(work: String, staging: String, destination: String,
                     probe: (String) -> Info? = read) -> String {
        func describe(_ folder: String) -> String {
            var path = folder
            while path.first == "/" {
                if let info = probe(path) {
                    if info.bytes == nil && info.type == nil { break }
                    let type = info.type ?? ""
                    let safe = (1...15).contains(type.utf8.count) && type.utf8.allSatisfy {
                        (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 95 || $0 == 45
                    }
                    let free = info.bytes.map { String($0 >> 30) } ?? "?"
                    return (safe ? type : "?") + " " + free + " " + L.t("GiB", "ГиБ")
                }
                guard path != "/", let slash = path.lastIndex(of: "/") else { break }
                path = slash == path.startIndex ? "/" : String(path[..<slash])
                if path == "/Volumes" { break } // A missing external disk is not the startup disk.
            }
            return L.t("unknown", "нет данных")
        }
        let parts = [
            L.t("Free space", "Свободно"),
            L.t("work", "рабочая папка") + " " + describe(work),
            L.t("staging", "временная сборка") + " " + describe(staging),
            L.t("destination", "конечная папка") + " " + describe(destination)
        ]
        return parts.joined(separator: " · ")
    }
}
