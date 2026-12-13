import Darwin
import Foundation

/// Read-only preflight for an NVN host update. The signature is checked separately.
enum ShaderBank {
    nonisolated static func valid(in app: URL, chain: String) -> Bool {
        guard app.isFileURL, !app.path.contains("\0"), chain.utf8.count == 12,
              chain.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else { return false }
        let root = open(app.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
        guard root >= 0 else { return false }
        defer { close(root) }

        // Match launcher.c bundle_directory. An existing bundle shadows legacy Resources
        // even when its bank is missing, damaged or belongs to an older chain.
        let flags = O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW_ANY
        var msl = openat(root, "Contents/PlugIns/ShaderLibraries.bundle/Contents/Resources/msl", flags)
        if msl < 0 && (errno == ENOENT || errno == ENOTDIR) {
            msl = openat(root, "Contents/Resources/msl", flags)
        }
        guard msl >= 0 else { return false }
        defer { close(msl) }

        // DMChain describes program zero. Its siblings in p<N>/ can use vk, gl
        // or no shaders at all. A sibling cannot stand in for the main bank.
        let stem = "b-" + chain
        let image = openat(msl, stem + ".img", O_RDONLY | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW)
        if image >= 0 {
            defer { close(image) }
            return validImage(image)
        }
        guard errno == ENOENT else { return false }
        let folder = openat(msl, stem, flags)
        guard folder >= 0 else { return false }
        guard let entries = fdopendir(folder) else { close(folder); return false }
        defer { closedir(entries) }
        while let entry = readdir(entries) {
            let count = Int(entry.pointee.d_namlen)
            let name = withUnsafePointer(to: &entry.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: count + 1) { String(validatingUTF8: $0) }
            }
            guard let name, isLibrary(name.utf8) else { continue }
            var info = stat()
            if fstatat(folder, name, &info, AT_SYMLINK_NOFOLLOW) == 0,
               info.st_mode & S_IFMT == S_IFREG, info.st_size > 0 { return true }
        }
        return false
    }

    private static func isLibrary<C: Collection>(_ name: C) -> Bool where C.Element == UInt8 {
        let suffix = ".metallib".utf8
        guard name.first != 46, name.suffix(suffix.count).elementsEqual(suffix) else { return false }
        return !name.indices.contains { name[$0] == 46 && name[$0...].starts(with: ".tmp".utf8) }
    }

    // Two small independent windows follow the entry table and the name pool.
    // Even a multi-GB image only needs its 32-byte header and trailing index.
    private struct Window {
        var bytes = [UInt8](repeating: 0, count: 64 * 1024)
        var start: UInt64 = 0
        var end: UInt64 = 0

        mutating func position(_ fd: Int32, _ offset: UInt64, _ count: UInt64, limit: UInt64) -> Int? {
            guard offset <= limit, count <= limit - offset, count <= UInt64(bytes.count) else { return nil }
            if offset >= start && offset + count <= end { return Int(offset - start) }
            let size = Int(min(limit - offset, UInt64(bytes.count)))
            let ok = bytes.withUnsafeMutableBytes { raw -> Bool in
                var done = 0
                while done < size {
                    let got = pread(fd, raw.baseAddress!.advanced(by: done), size - done, off_t(offset) + off_t(done))
                    if got < 0 && errno == EINTR { continue }
                    guard got > 0 else { return false }
                    done += got
                }
                return true
            }
            guard ok else { return nil }
            start = offset
            end = offset + UInt64(size)
            return 0
        }

        func number<T: FixedWidthInteger>(_ type: T.Type, at index: Int) -> T {
            bytes.withUnsafeBytes { T(littleEndian: $0.loadUnaligned(fromByteOffset: index, as: type)) }
        }
    }

    private static func validImage(_ fd: Int32) -> Bool {
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size >= 32 else { return false }
        let length = UInt64(info.st_size)
        var records = Window()
        guard records.position(fd, 0, 32, limit: 32) != nil,
              records.bytes.prefix(8).elementsEqual("DMROMFS1".utf8) else { return false }
        let index = records.number(UInt64.self, at: 8)
        let size = records.number(UInt64.self, at: 16)
        let count = records.number(UInt64.self, at: 24)
        guard index >= 32, index <= length, size == length - index,
              count >= 2, count <= UInt64(UInt32.max), count <= size / 24 else { return false }
        let pool = index + count * 24
        var names = Window()
        var previous: [UInt8] = []
        var found = false
        for i in 0..<count {
            guard let p = records.position(fd, index + i * 24, 24, limit: pool) else { return false }
            let a = records.number(UInt64.self, at: p)
            let b = records.number(UInt64.self, at: p + 8)
            let offset = UInt64(records.number(UInt32.self, at: p + 16))
            let n = UInt64(records.number(UInt16.self, at: p + 20))
            let type = records.bytes[p + 22]
            guard records.bytes[p + 23] == 0 else { return false }
            if i == 0 {
                guard type == 0, a == 1, b == count - 1, offset == 0, n == 0 else { return false }
                continue
            }
            // shader_lib.py writes a flat, byte-sorted directory. Aliases may
            // share the same data range, and empty metadata files are legal.
            guard type == 1, a >= 32, a <= index, b <= index - a,
                  n > 0, n <= 0x300, offset <= length - pool,
                  let j = names.position(fd, pool + offset, n, limit: length) else { return false }
            let name = names.bytes[j..<(j + Int(n))]
            guard !name.contains(0), !name.contains(47), !name.elementsEqual(".".utf8),
                  !name.elementsEqual("..".utf8), previous.lexicographicallyPrecedes(name) else { return false }
            previous = Array(name)
            if b > 0 && !found && isLibrary(name) { found = true }
        }
        return found
    }
}
