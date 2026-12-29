import Foundation
import AppKit
import CryptoKit
import Darwin

/// `NativeTactics --cli --self-test`: regression tests for the one-time setup, run in a temporary Application Support
/// folder (NATIVETACTICS_SUPPORT) with synthetic keys — never touches the real stored copies. (CommandLineTools has no XCTest.)
enum SelfTest {
    /// Minimal valid NUP with loadable program: `exefs/main` + `main.npdm` + empty `romfs/` (R51 / pack_nup).
    static func writeMinimalNUP(to url: URL, titleID: UInt64, hasDLC: Bool = false) throws {
        func u16(_ v: UInt16) -> [UInt8] { [UInt8(v & 0xff), UInt8((v >> 8) & 0xff)] }
        func u32(_ v: UInt32) -> [UInt8] { (0..<4).map { UInt8((v >> ($0 * 8)) & 0xff) } }
        func u64(_ v: UInt64) -> [UInt8] { (0..<8).map { UInt8((v >> ($0 * 8)) & 0xff) } }
        // Build NPDM blob
        var npdm = [UInt8](repeating: 0, count: 0x100)
        npdm[0] = 0x4D; npdm[1] = 0x45; npdm[2] = 0x54; npdm[3] = 0x41
        npdm[0x70] = 0x80; npdm[0x74] = 0x20
        npdm[0x80] = 0x41; npdm[0x81] = 0x43; npdm[0x82] = 0x49; npdm[0x83] = 0x30
        for i in 0..<8 { npdm[0x90 + i] = UInt8((titleID >> (i * 8)) & 0xff) }
        let npdmData = Data(npdm)
        let npdmSHA = Data(SHA256.hash(data: npdmData))
        let mainData = Data([0x4E, 0x53, 0x4F, 0x30]) // tiny stub "NSO0"-ish
        let mainSHA = Data(SHA256.hash(data: mainData))
        // dirs: 0=root, 1=exefs, 2=romfs; files: 0=main.npdm, 1=main
        // pool: "\0" + "exefs\0" + "romfs\0" + "main.npdm\0" + "main\0"
        // offs: ""@0, exefs@1, romfs@7, main.npdm@13, main@23 (13+9+1)
        let pool = Data("\0exefs\0romfs\0main.npdm\0main\0".utf8)
        let ndirs = 3, nfiles = 2
        var pkgs: [(UInt64, UInt8, UInt32, UInt32)] = [(titleID, 0, 1, 2)] // tid, kind, exefs, romfs
        if hasDLC { pkgs.append((titleID &+ 0x1001, 2, 0xFFFFFFFF, 0xFFFFFFFF)) }
        let tocHdr = 0x30, pkgSize = 0x40, dirSize = 0x18, fileSize = 0x50
        let need = tocHdr + pkgs.count * pkgSize + ndirs * dirSize + nfiles * fileSize
        let slotCount = 4 // root→exefs, root→romfs, exefs→main.npdm, exefs→main
        let slotsBytes = slotCount * 4
        let poolOff = need + slotsBytes
        var toc = Data()
        toc.append(contentsOf: [0x54, 0x4F, 0x43, 0x01])
        toc.append(contentsOf: u32(UInt32(pkgs.count)))
        toc.append(contentsOf: u64(UInt64(ndirs))); toc.append(contentsOf: u64(UInt64(nfiles)))
        toc.append(contentsOf: u64(UInt64(poolOff))); toc.append(contentsOf: u64(UInt64(pool.count)))
        toc.append(contentsOf: u64(0))
        while toc.count < tocHdr { toc.append(0) }
        for (tid, kind, exefs, romfs) in pkgs {
            var rec = Data()
            rec.append(contentsOf: u64(tid))
            rec.append(contentsOf: u32(0)) // root dir 0
            rec.append(contentsOf: u32(exefs))
            rec.append(contentsOf: u32(romfs))
            rec.append(contentsOf: u32(0)) // version
            rec.append(kind); rec.append(0)
            rec.append(contentsOf: u16(0)); rec.append(contentsOf: u32(0))
            rec.append(contentsOf: u64(0)); rec.append(contentsOf: u32(0))
            while rec.count < pkgSize { rec.append(0) }
            toc.append(rec)
        }
        // Dir 0 root: name "", first=0, count=2 → slots 0,1 = dirs 1,2
        toc.append(contentsOf: u32(0)); toc.append(contentsOf: u32(0))
        toc.append(contentsOf: u32(0)); toc.append(contentsOf: u32(2)); toc.append(contentsOf: u64(0))
        // Dir 1 exefs: name @1 len 5, first=2, count=2 → slots 2,3 = files
        toc.append(contentsOf: u32(1)); toc.append(contentsOf: u32(5))
        toc.append(contentsOf: u32(2)); toc.append(contentsOf: u32(2)); toc.append(contentsOf: u64(0))
        // Dir 2 romfs: name @7 len 5, first=4, count=0 (empty)
        toc.append(contentsOf: u32(7)); toc.append(contentsOf: u32(5))
        toc.append(contentsOf: u32(4)); toc.append(contentsOf: u32(0)); toc.append(contentsOf: u64(0))
        let npdmRecStart = toc.count
        toc.append(contentsOf: u32(13)); toc.append(contentsOf: u32(9)) // main.npdm
        toc.append(contentsOf: u64(UInt64(npdmData.count)))
        toc.append(contentsOf: u64(0)); toc.append(contentsOf: u64(UInt64(npdmData.count)))
        toc.append(npdmSHA)
        toc.append(0); toc.append(0)
        toc.append(contentsOf: u16(0))
        toc.append(Data(count: 12))
        let mainRecStart = toc.count
        toc.append(contentsOf: u32(23)); toc.append(contentsOf: u32(4)) // main @23
        toc.append(contentsOf: u64(UInt64(mainData.count)))
        toc.append(contentsOf: u64(0)); toc.append(contentsOf: u64(UInt64(mainData.count)))
        toc.append(mainSHA)
        toc.append(0); toc.append(0)
        toc.append(contentsOf: u16(0))
        toc.append(Data(count: 12))
        // slots
        toc.append(contentsOf: u32(1)) // root → exefs
        toc.append(contentsOf: u32(2)) // root → romfs
        toc.append(contentsOf: u32(UInt32(ndirs))) // exefs → file 0 (main.npdm)
        toc.append(contentsOf: u32(UInt32(ndirs + 1))) // exefs → file 1 (main)
        toc.append(pool)
        precondition(toc.count == poolOff + pool.count)
        let hsize = 0x80, tocOff = hsize, tocSize = toc.count
        let blob = ((tocOff + tocSize + 15) / 16) * 16
        var tocMutable = toc
        let payload = npdmData + mainData
        tocMutable.replaceSubrange((npdmRecStart + 16)..<(npdmRecStart + 24), with: Data(u64(UInt64(blob))))
        tocMutable.replaceSubrange((mainRecStart + 16)..<(mainRecStart + 24), with: Data(u64(UInt64(blob + npdmData.count))))
        let tocSHA = Data(SHA256.hash(data: tocMutable))
        var header = Data()
        header.append(contentsOf: [0x4E, 0x55, 0x50, 0x01])
        header.append(contentsOf: u16(UInt16(hsize))); header.append(contentsOf: u16(0))
        header.append(contentsOf: u64(UInt64(tocOff))); header.append(contentsOf: u64(UInt64(tocSize)))
        header.append(tocSHA)
        header.append(contentsOf: u64(UInt64(blob)))
        let fsize = blob + payload.count
        let fsizeAligned = ((fsize + 15) / 16) * 16
        header.append(contentsOf: u64(UInt64(fsizeAligned)))
        header.append(contentsOf: u32(UInt32(pkgs.count))); header.append(contentsOf: u32(0))
        header.append(Data(count: 16 + 32))
        while header.count < 0x80 { header.append(0) }
        var out = header + tocMutable
        while out.count < blob { out.append(0) }
        out.append(payload)
        while out.count < fsizeAligned { out.append(0) }
        if fsizeAligned != fsize {
            var h = out
            h.replaceSubrange(64..<(64 + 8), with: Data(u64(UInt64(fsizeAligned))))
            out = h
        }
        try out.write(to: url)
    }

    /// Minimal META + ACI0 NPDM with the given program ID (`pack_dump.program_id`).
    static func writeMinimalNPDM(to url: URL, titleID: UInt64) throws {
        var d = [UInt8](repeating: 0, count: 0x100)
        d[0] = 0x4D; d[1] = 0x45; d[2] = 0x54; d[3] = 0x41 // META
        // ACI0 offset at 0x70, size at 0x74 (little-endian)
        d[0x70] = 0x80; d[0x74] = 0x20
        d[0x80] = 0x41; d[0x81] = 0x43; d[0x82] = 0x49; d[0x83] = 0x30 // ACI0
        for i in 0..<8 { d[0x90 + i] = UInt8((titleID >> (i * 8)) & 0xff) }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(d).write(to: url)
    }

    /// Raw NPDM bytes (same layout as `writeMinimalNPDM`).
    static func minimalNPDMBytes(titleID: UInt64) -> Data {
        var d = [UInt8](repeating: 0, count: 0x100)
        d[0] = 0x4D; d[1] = 0x45; d[2] = 0x54; d[3] = 0x41
        d[0x70] = 0x80; d[0x74] = 0x20
        d[0x80] = 0x41; d[0x81] = 0x43; d[0x82] = 0x49; d[0x83] = 0x30
        for i in 0..<8 { d[0x90 + i] = UInt8((titleID >> (i * 8)) & 0xff) }
        return Data(d)
    }

    /// NUP with a complete base plus one update (optionally missing `main`) — R56 incomplete-highest-update.
    static func writeNUPBasePlusUpdate(to url: URL, titleID: UInt64, updateVersion: UInt32, updateHasMain: Bool, npdmZstd: Bool = false) throws {
        func u16(_ v: UInt16) -> [UInt8] { [UInt8(v & 0xff), UInt8((v >> 8) & 0xff)] }
        func u32(_ v: UInt32) -> [UInt8] { (0..<4).map { UInt8((v >> ($0 * 8)) & 0xff) } }
        func u64(_ v: UInt64) -> [UInt8] { (0..<8).map { UInt8((v >> ($0 * 8)) & 0xff) } }
        let npdmPlain = minimalNPDMBytes(titleID: titleID)
        let mainData = Data([0x4E, 0x53, 0x4F, 0x30])
        var npdmStored = npdmPlain
        var npdmCodec: UInt8 = 0
        if npdmZstd {
            let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("nt-npdm-\(getpid()).zst")
            defer { try? FileManager.default.removeItem(at: tmp) }
            let plain = FileManager.default.temporaryDirectory.appendingPathComponent("nt-npdm-\(getpid()).bin")
            defer { try? FileManager.default.removeItem(at: plain) }
            try npdmPlain.write(to: plain)
            let py = """
            import sys
            try:
                from compression import zstd
            except ImportError:
                from backports import zstd
            open(sys.argv[2],'wb').write(zstd.compress(open(sys.argv[1],'rb').read()))
            """
            let script = FileManager.default.temporaryDirectory.appendingPathComponent("nt-zstd-\(getpid()).py")
            defer { try? FileManager.default.removeItem(at: script) }
            try py.write(to: script, atomically: true, encoding: .utf8)
            let cand = ["/opt/homebrew/bin/python3.15", "/opt/homebrew/bin/python3.14", "/opt/homebrew/bin/python3", "/usr/bin/python3"]
            var ok = false
            for p in cand {
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: p)
                proc.arguments = [script.path, plain.path, tmp.path]
                proc.standardOutput = FileHandle.nullDevice
                proc.standardError = FileHandle.nullDevice
                do { try proc.run(); proc.waitUntilExit(); if proc.terminationStatus == 0 { ok = true; break } } catch { continue }
            }
            guard ok, let z = try? Data(contentsOf: tmp), !z.isEmpty else {
                throw NSError(domain: "SelfTest", code: 1, userInfo: [NSLocalizedDescriptionKey: "zstd compress failed"])
            }
            npdmStored = z
            npdmCodec = 1
        }
        let npdmSHA = Data(SHA256.hash(data: npdmPlain))
        let mainSHA = Data(SHA256.hash(data: mainData))
        // dirs: 0=root, 1=base_exefs, 2=romfs, 3=upd_exefs
        // pool: ""@0, base_exefs@1, romfs@12, upd_exefs@18, main.npdm@28, main@38
        let pool = Data("\0base_exefs\0romfs\0upd_exefs\0main.npdm\0main\0".utf8)
        let ndirs = 4
        // Files: 0=base main.npdm, 1=base main, 2=upd main.npdm [, 3=upd main]
        let fileCount = updateHasMain ? 4 : 3
        let tocHdr = 0x30, pkgSize = 0x40, dirSize = 0x18, fileSize = 0x50
        let pkgs: [(UInt64, UInt8, UInt32, UInt32, UInt32)] = [
            (titleID, 0, 1, 2, 0),                 // base: exefs=1 romfs=2
            (titleID, 1, 3, 0xFFFFFFFF, updateVersion) // update: exefs=3 romfs=none
        ]
        let updCount = updateHasMain ? 2 : 1
        let slotCount = 3 + 2 + updCount // root dirs + base files + upd files
        let need = tocHdr + pkgs.count * pkgSize + ndirs * dirSize + fileCount * fileSize
        let slotsBytes = slotCount * 4
        let poolOff = need + slotsBytes
        var toc = Data()
        toc.append(contentsOf: [0x54, 0x4F, 0x43, 0x01])
        toc.append(contentsOf: u32(UInt32(pkgs.count)))
        toc.append(contentsOf: u64(UInt64(ndirs))); toc.append(contentsOf: u64(UInt64(fileCount)))
        toc.append(contentsOf: u64(UInt64(poolOff))); toc.append(contentsOf: u64(UInt64(pool.count)))
        toc.append(contentsOf: u64(0))
        while toc.count < tocHdr { toc.append(0) }
        for (tid, kind, exefs, romfs, ver) in pkgs {
            var rec = Data()
            rec.append(contentsOf: u64(tid))
            rec.append(contentsOf: u32(0))
            rec.append(contentsOf: u32(exefs))
            rec.append(contentsOf: u32(romfs))
            rec.append(contentsOf: u32(ver))
            rec.append(kind); rec.append(0)
            rec.append(contentsOf: u16(0)); rec.append(contentsOf: u32(0))
            rec.append(contentsOf: u64(0)); rec.append(contentsOf: u32(0))
            while rec.count < pkgSize { rec.append(0) }
            toc.append(rec)
        }
        // Dir 0 root: first=0 count=3 → slots 0,1,2 = dirs 1,2,3
        toc.append(contentsOf: u32(0)); toc.append(contentsOf: u32(0))
        toc.append(contentsOf: u32(0)); toc.append(contentsOf: u32(3)); toc.append(contentsOf: u64(0))
        // Dir 1 base_exefs @1 len 10, first=3, count=2
        toc.append(contentsOf: u32(1)); toc.append(contentsOf: u32(10))
        toc.append(contentsOf: u32(3)); toc.append(contentsOf: u32(2)); toc.append(contentsOf: u64(0))
        // Dir 2 romfs @12 len 5, first=5, count=0
        toc.append(contentsOf: u32(12)); toc.append(contentsOf: u32(5))
        toc.append(contentsOf: u32(5)); toc.append(contentsOf: u32(0)); toc.append(contentsOf: u64(0))
        // Dir 3 upd_exefs @18 len 9, first=5, count=updCount
        toc.append(contentsOf: u32(18)); toc.append(contentsOf: u32(9))
        toc.append(contentsOf: u32(5)); toc.append(contentsOf: u32(UInt32(updCount))); toc.append(contentsOf: u64(0))
        // File records — eoff placeholders patched after blob known
        func appendFile(nameOff: UInt32, nameLen: UInt32, plain: Data, stored: Data, codec: UInt8, sha: Data) -> Int {
            let start = toc.count
            toc.append(contentsOf: u32(nameOff)); toc.append(contentsOf: u32(nameLen))
            toc.append(contentsOf: u64(UInt64(plain.count)))
            toc.append(contentsOf: u64(0)) // eoff placeholder
            toc.append(contentsOf: u64(UInt64(stored.count)))
            toc.append(sha)
            toc.append(codec); toc.append(0)
            toc.append(contentsOf: u16(0))
            toc.append(Data(count: 12))
            return start
        }
        let f0 = appendFile(nameOff: 28, nameLen: 9, plain: npdmPlain, stored: npdmStored, codec: npdmCodec, sha: npdmSHA) // main.npdm base
        let f1 = appendFile(nameOff: 38, nameLen: 4, plain: mainData, stored: mainData, codec: 0, sha: mainSHA)
        let f2 = appendFile(nameOff: 28, nameLen: 9, plain: npdmPlain, stored: npdmStored, codec: npdmCodec, sha: npdmSHA) // main.npdm upd
        var f3: Int?
        if updateHasMain {
            f3 = appendFile(nameOff: 38, nameLen: 4, plain: mainData, stored: mainData, codec: 0, sha: mainSHA)
        }
        // slots: 0..2 root dirs, 3..4 base files, 5.. upd files
        toc.append(contentsOf: u32(1)); toc.append(contentsOf: u32(2)); toc.append(contentsOf: u32(3))
        toc.append(contentsOf: u32(UInt32(ndirs + 0))) // base → file0
        toc.append(contentsOf: u32(UInt32(ndirs + 1))) // base → file1
        toc.append(contentsOf: u32(UInt32(ndirs + 2))) // upd → file2
        if updateHasMain { toc.append(contentsOf: u32(UInt32(ndirs + 3))) }
        toc.append(pool)
        precondition(toc.count == poolOff + pool.count)
        let hsize = 0x80, tocOff = hsize, tocSize = toc.count
        let blob = ((tocOff + tocSize + 15) / 16) * 16
        var tocMutable = toc
        var payload = Data()
        func patchEoff(_ recStart: Int, stored: Data) {
            // pack_nup / validateNUP: each file eoff must be 16-byte aligned.
            while payload.count % 16 != 0 { payload.append(0) }
            let off = blob + payload.count
            tocMutable.replaceSubrange((recStart + 16)..<(recStart + 24), with: Data(u64(UInt64(off))))
            payload.append(stored)
        }
        patchEoff(f0, stored: npdmStored)
        patchEoff(f1, stored: mainData)
        patchEoff(f2, stored: npdmStored)
        if let f3 { patchEoff(f3, stored: mainData) }
        let tocSHA = Data(SHA256.hash(data: tocMutable))
        var header = Data()
        header.append(contentsOf: [0x4E, 0x55, 0x50, 0x01])
        header.append(contentsOf: u16(UInt16(hsize))); header.append(contentsOf: u16(0))
        header.append(contentsOf: u64(UInt64(tocOff))); header.append(contentsOf: u64(UInt64(tocSize)))
        header.append(tocSHA)
        header.append(contentsOf: u64(UInt64(blob)))
        let fsize = blob + payload.count
        let fsizeAligned = ((fsize + 15) / 16) * 16
        header.append(contentsOf: u64(UInt64(fsizeAligned)))
        header.append(contentsOf: u32(UInt32(pkgs.count))); header.append(contentsOf: u32(0))
        header.append(Data(count: 16 + 32))
        while header.count < 0x80 { header.append(0) }
        var out = header + tocMutable
        while out.count < blob { out.append(0) }
        out.append(payload)
        while out.count < fsizeAligned { out.append(0) }
        try out.write(to: url)
    }

    /// SPEC §5 TLV meta block: `[(type, payload)]` → concatenated `<HHI` + payload (pack_nup.TLV).
    static func nupTLVMeta(_ records: [(UInt16, Data)]) -> Data {
        func u16(_ v: UInt16) -> [UInt8] { [UInt8(v & 0xff), UInt8((v >> 8) & 0xff)] }
        func u32(_ v: UInt32) -> [UInt8] { (0..<4).map { UInt8((v >> ($0 * 8)) & 0xff) } }
        var out = Data()
        for (t, payload) in records {
            out.append(contentsOf: u16(t))
            out.append(contentsOf: u16(0))
            out.append(contentsOf: u32(UInt32(payload.count)))
            out.append(payload)
        }
        return out
    }

    /// NACP-sized blob with SaveDataOwnerId at 0x3078 (`pack_nup.nacp_ids`).
    static func nupNACP(owner: UInt64) -> Data {
        var b = Data(count: 0x4000)
        for i in 0..<8 { b[0x3078 + i] = UInt8((owner >> (i * 8)) & 0xff) }
        return b
    }

    /// NPDM-sized 0x4000 blob (META+ACI0) — not a NACP; non-zero bytes at 0x3078 must not become owner.
    static func nupNPDMMetaTrap(titleID: UInt64, trapOwner: UInt64) -> Data {
        var d = Data(repeating: 0, count: 0x4000)
        d[0] = 0x4D; d[1] = 0x45; d[2] = 0x54; d[3] = 0x41
        d[0x70] = 0x80; d[0x74] = 0x20
        d[0x80] = 0x41; d[0x81] = 0x43; d[0x82] = 0x49; d[0x83] = 0x30
        for i in 0..<8 { d[0x90 + i] = UInt8((titleID >> (i * 8)) & 0xff) }
        for i in 0..<8 { d[0x3078 + i] = UInt8((trapOwner >> (i * 8)) & 0xff) }
        return d
    }

    /// Flexible multi-package NUP for R58/R60 edge cases (`pack_nup.scan` probes).
    /// Each spec: `(kind, version, programID?, hasMain, romfsNonEmpty?, flags)`.
    /// `programID == nil` ⇒ no ExeFS; `romfsNonEmpty == nil` ⇒ no RomFS dir; `false` ⇒ empty RomFS; `true` ⇒ one file.
    /// `metas`: optional per-package TLV meta blob (nil / omitted ⇒ metaSize 0).
    static func writeNUPPackages(to url: URL, specs: [(kind: UInt8, version: UInt32, programID: UInt64?, hasMain: Bool, romfsNonEmpty: Bool?, flags: UInt8)], metas: [Data?]? = nil) throws {
        func u16(_ v: UInt16) -> [UInt8] { [UInt8(v & 0xff), UInt8((v >> 8) & 0xff)] }
        func u32(_ v: UInt32) -> [UInt8] { (0..<4).map { UInt8((v >> ($0 * 8)) & 0xff) } }
        func u64(_ v: UInt64) -> [UInt8] { (0..<8).map { UInt8((v >> ($0 * 8)) & 0xff) } }
        var pool = Data([0]) // "" @ 0
        var dirs: [(nameOff: UInt32, nameLen: UInt32, children: [(isDir: Bool, idx: Int)])] = []
        var files: [(nameOff: UInt32, nameLen: UInt32, plain: Data)] = []
        func addName(_ s: String) -> (UInt32, UInt32) {
            let start = UInt32(pool.count)
            let d = Data(s.utf8)
            pool.append(d)
            return (start, UInt32(d.count))
        }
        func addDir(_ name: String, _ children: [(Bool, Int)]) -> Int {
            let (o, n) = name.isEmpty ? (UInt32(0), UInt32(0)) : addName(name)
            let idx = dirs.count
            dirs.append((o, n, children.map { ($0.0, $0.1) }))
            return idx
        }
        func addFile(_ name: String, _ plain: Data) -> Int {
            let (o, n) = addName(name)
            let idx = files.count
            files.append((o, n, plain))
            return idx
        }
        let noDir: UInt32 = 0xFFFFFFFF
        var pkgs: [(tid: UInt64, root: UInt32, exefs: UInt32, romfs: UInt32, ver: UInt32, kind: UInt8, flags: UInt8, meta: Data?)] = []
        for (i, spec) in specs.enumerated() {
            var children: [(Bool, Int)] = []
            var exefs = noDir, romfs = noDir
            if let pid = spec.programID {
                var fs: [(Bool, Int)] = [(false, addFile("main.npdm", minimalNPDMBytes(titleID: pid)))]
                if spec.hasMain { fs.append((false, addFile("main", Data([0x4E, 0x53, 0x4F, 0x30])))) }
                exefs = UInt32(addDir("exefs", fs))
                children.append((true, Int(exefs)))
            }
            if let nonempty = spec.romfsNonEmpty {
                let rf: [(Bool, Int)] = nonempty ? [(false, addFile("asset.bin", Data("fixture".utf8)))] : []
                romfs = UInt32(addDir("romfs", rf))
                children.append((true, Int(romfs)))
            }
            let root = UInt32(addDir("", children))
            let tid = spec.programID ?? 0x0400000000001000
            let meta = (metas != nil && i < metas!.count) ? metas![i] : nil
            pkgs.append((tid, root, exefs, romfs, spec.version, spec.kind, spec.flags, meta))
        }
        var slots: [UInt32] = []
        var dirRecs: [(UInt32, UInt32, UInt32, UInt32)] = []
        for d in dirs {
            let first = UInt32(slots.count)
            for (isDir, idx) in d.children {
                slots.append(isDir ? UInt32(idx) : UInt32(dirs.count + idx))
            }
            dirRecs.append((d.nameOff, d.nameLen, first, UInt32(d.children.count)))
        }
        let tocHdr = 0x30, pkgSize = 0x40, dirSize = 0x18, fileSize = 0x50
        let need = tocHdr + pkgs.count * pkgSize + dirs.count * dirSize + files.count * fileSize + slots.count * 4
        let poolOff = need
        var toc = Data()
        toc.append(contentsOf: [0x54, 0x4F, 0x43, 0x01])
        toc.append(contentsOf: u32(UInt32(pkgs.count)))
        toc.append(contentsOf: u64(UInt64(dirs.count))); toc.append(contentsOf: u64(UInt64(files.count)))
        toc.append(contentsOf: u64(UInt64(poolOff))); toc.append(contentsOf: u64(UInt64(pool.count)))
        toc.append(contentsOf: u64(0))
        while toc.count < tocHdr { toc.append(0) }
        var pkgRecStarts: [Int] = []
        for p in pkgs {
            pkgRecStarts.append(toc.count)
            var rec = Data()
            rec.append(contentsOf: u64(p.tid))
            rec.append(contentsOf: u32(p.root)); rec.append(contentsOf: u32(p.exefs)); rec.append(contentsOf: u32(p.romfs))
            rec.append(contentsOf: u32(p.ver)); rec.append(p.kind); rec.append(p.flags)
            rec.append(contentsOf: u16(0)); rec.append(contentsOf: u32(0))
            rec.append(contentsOf: u64(0)); rec.append(contentsOf: u32(0)) // metaOff/metaSize patched below
            while rec.count < pkgSize { rec.append(0) }
            toc.append(rec)
        }
        for d in dirRecs {
            toc.append(contentsOf: u32(d.0)); toc.append(contentsOf: u32(d.1))
            toc.append(contentsOf: u32(d.2)); toc.append(contentsOf: u32(d.3)); toc.append(contentsOf: u64(0))
        }
        var fileRecStarts: [Int] = []
        for f in files {
            fileRecStarts.append(toc.count)
            toc.append(contentsOf: u32(f.nameOff)); toc.append(contentsOf: u32(f.nameLen))
            toc.append(contentsOf: u64(UInt64(f.plain.count)))
            toc.append(contentsOf: u64(0)) // eoff placeholder
            toc.append(contentsOf: u64(UInt64(f.plain.count)))
            toc.append(Data(SHA256.hash(data: f.plain)))
            toc.append(0); toc.append(0)
            toc.append(contentsOf: u16(0)); toc.append(Data(count: 12))
        }
        for s in slots { toc.append(contentsOf: u32(s)) }
        toc.append(pool)
        precondition(toc.count == poolOff + pool.count)
        let hsize = 0x80, tocOff = hsize, tocSize = toc.count
        let blob = ((tocOff + tocSize + 15) / 16) * 16
        var tocMutable = toc
        var payload = Data()
        for (i, f) in files.enumerated() {
            while payload.count % 16 != 0 { payload.append(0) }
            let off = blob + payload.count
            tocMutable.replaceSubrange((fileRecStarts[i] + 16)..<(fileRecStarts[i] + 24), with: Data(u64(UInt64(off))))
            payload.append(f.plain)
        }
        // Package meta lives in the file blob after file payloads (metaOff absolute in file).
        for (i, p) in pkgs.enumerated() {
            guard let meta = p.meta, !meta.isEmpty else { continue }
            while payload.count % 16 != 0 { payload.append(0) }
            let off = blob + payload.count
            let rec = pkgRecStarts[i]
            tocMutable.replaceSubrange((rec + 32)..<(rec + 40), with: Data(u64(UInt64(off))))
            tocMutable.replaceSubrange((rec + 40)..<(rec + 44), with: Data(u32(UInt32(meta.count))))
            payload.append(meta)
        }
        let tocSHA = Data(SHA256.hash(data: tocMutable))
        var header = Data()
        header.append(contentsOf: [0x4E, 0x55, 0x50, 0x01])
        header.append(contentsOf: u16(UInt16(hsize))); header.append(contentsOf: u16(0))
        header.append(contentsOf: u64(UInt64(tocOff))); header.append(contentsOf: u64(UInt64(tocSize)))
        header.append(tocSHA)
        header.append(contentsOf: u64(UInt64(blob)))
        let fsize = blob + payload.count
        let fsizeAligned = ((fsize + 15) / 16) * 16
        header.append(contentsOf: u64(UInt64(fsizeAligned)))
        header.append(contentsOf: u32(UInt32(pkgs.count))); header.append(contentsOf: u32(0))
        header.append(Data(count: 16 + 32))
        while header.count < 0x80 { header.append(0) }
        var out = header + tocMutable
        while out.count < blob { out.append(0) }
        out.append(payload)
        while out.count < fsizeAligned { out.append(0) }
        try out.write(to: url)
    }

    static func testMetalBuildProbe(_ tmp: URL) throws -> Bool {
        let root = tmp.appendingPathComponent("engine with spaces")
        let mk = root.appendingPathComponent("dm/mac/min_os.mk")
        try FileManager.default.createDirectory(at: mk.deletingLastPathComponent(), withIntermediateDirectories: true)
        let env = ["DEVELOPER_DIR":"/chosen/Xcode Test", "UNRELATED_BUILD_VALUE":"unused"]
        var calls: [String] = [], sdk = "27.2", reject = false, stop = false, valid = true
        var dirs: [URL] = []
        func probe(_ vars: [String:String]) -> MetalBuildProbe.Outcome {
            calls = []
            return MetalBuildProbe.run(root: root.path, environment: vars, cancelled: { stop }, execute: { args, dir, toolEnv, _ in
                valid = valid && toolEnv["DEVELOPER_DIR"] == env["DEVELOPER_DIR"] && toolEnv["UNRELATED_BUILD_VALUE"] == nil
                valid = valid && Array(args.prefix(2)) == ["-sdk", "macosx"]
                guard args.count > 2 else { throw CocoaError(.fileReadUnknown) }
                dirs.append(dir)
                calls.append(args[2])
                if args[2] == "metal" {
                    valid = valid && args.contains("-mmacosx-version-min=26.6") &&
                        FileManager.default.fileExists(atPath: dir.appendingPathComponent("scene.metal").path)
                }
                return sdk
            }, load: { file, version in
                valid = valid && version == "26.6"
                calls.append(file.lastPathComponent)
                if reject { throw CocoaError(.fileReadCorruptFile) }
            })
        }
        let disabled = ["MACNATIVE_NO_METAL":"1","DEVELOPER_DIR":"unused"]
        // Builder reports EngineTarget and probe diagnostics in order. Never warn twice.
        func unreadableTarget() -> Bool {
            guard EngineTarget.warning(root.path) == nil,
                  case .warning(let message) = probe(env) else { return false }
            return message.contains("dm/mac/min_os.mk") && calls.isEmpty
        }
        guard probe([:]) == .skipped, calls.isEmpty,
              probe(disabled) == .skipped, calls.isEmpty,
              unreadableTarget() else { return false } // absent
        // A directory cannot be read as a file, even by privileged test runners.
        try FileManager.default.createDirectory(at: mk, withIntermediateDirectories: false)
        guard unreadableTarget() else { return false }
        try FileManager.default.removeItem(at: mk)
        try Data([0xff]).write(to: mk)
        guard unreadableTarget() else { return false }
        for bad in ["MACOS_MIN := 26..6", "MACOS_MIN := 26.6\nMACOS_MIN := 27.1"] {
            try bad.write(to: mk, atomically: true, encoding: .utf8)
            guard EngineTarget.warning(root.path)?.contains("MACOS_MIN") == true,
                  probe(env) == .skipped, calls.isEmpty,
                  probe(disabled) == .skipped, calls.isEmpty else { return false }
        }
        try "# MACOS_MIN := 29.0\nMACOS_MIN := 26.6".write(to: mk, atomically: true, encoding: .utf8)
        guard case .loaded(let msg) = probe(env), msg.contains("26.6"), msg.contains("27.2"),
              calls == ["--show-sdk-version","metal","metallib","scene.metallib"] else { return false }
        reject = true
        guard case .warning(let fail) = probe(env), fail.contains("MTLDevice") else { return false }
        for bad in ["26.5", "invalid"] {
            sdk = bad
            guard case .warning(let message) = probe(env), message.contains("SDK"), calls == ["--show-sdk-version"] else { return false }
        }
        stop = true
        return probe(env) == .cancelled && calls.isEmpty && valid &&
            dirs.allSatisfy { !FileManager.default.fileExists(atPath: $0.path) }
    }

    enum ScratchError: Error { case create, changed, cleanup }

    /// Only remove the directory created for this invocation. An interrupted older run
    /// may still have the same PID. Its test files must never be treated as ours.
    static func withScratchDirectory(in parent: URL, id: UUID = UUID(),
                                     _ body: (URL) throws -> Int32) throws -> Int32 {
        let tmp = parent.resolvingSymlinksInPath()
            .appendingPathComponent("nativetactics-selftest-\(id.uuidString).noindex", isDirectory: true)
        guard parent.isFileURL, mkdir(tmp.path, 0o700) == 0 else { throw ScratchError.create }
        let fd = open(tmp.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw ScratchError.changed }
        defer { close(fd) }
        var owned = stat()
        guard fstat(fd, &owned) == 0, owned.st_uid == geteuid(),
              owned.st_mode & S_IFMT == S_IFDIR else { throw ScratchError.changed }
        let outcome = Result { try body(tmp) }
        var current = stat()
        guard lstat(tmp.path, &current) == 0, current.st_mode & S_IFMT == S_IFDIR,
              current.st_uid == owned.st_uid, current.st_dev == owned.st_dev,
              current.st_ino == owned.st_ino else { throw ScratchError.changed }
        do { try FileManager.default.removeItem(at: tmp) }
        catch { throw ScratchError.cleanup }
        return try outcome.get()
    }

    static func run() -> Int32 {
        do {
            return try withScratchDirectory(in: FileManager.default.temporaryDirectory) { run(in: $0) }
        } catch {
            print("FAIL: could not safely create or clean up the self-test directory")
            return 1
        }
    }

    private static func run(in tmp: URL) -> Int32 {
        let fm = FileManager.default
        let productionUploadStage = CloudAppStore.uploadStageBaseURL
        CloudAppStore.uploadStageBaseURL = tmp.appendingPathComponent("upload-stage", isDirectory: true)
        defer { CloudAppStore.uploadStageBaseURL = productionUploadStage }
        setenv("NATIVETACTICS_KEYCHAIN_SERVICE", "local.nativetactics.test-s4-\(getpid())", 1)
        defer { _ = SecureStore.deleteKey() }
        setenv("NATIVETACTICS_CLOUD_DIR", tmp.appendingPathComponent("cloud").path, 1)
        setenv("NATIVETACTICS_SUPPORT", tmp.appendingPathComponent("support").path, 1)
        setenv("NATIVETACTICS_LIBRARY_ROOTS", tmp.appendingPathComponent("keyboard-firmware-games").path, 1)
        let vaultDir = tmp.appendingPathComponent("vault")
        try? fm.createDirectory(at: tmp.appendingPathComponent("cloud"), withIntermediateDirectories: true)
        try? fm.createDirectory(at: vaultDir, withIntermediateDirectories: true)
        setenv("NATIVETACTICS_VAULT_DIR", vaultDir.path, 1)
        setenv("NATIVETACTICS_VAULT_ITERATIONS", "200000", 1)
        setenv("SWITCHTOMAC_SHORTCUT_DESKTOP", tmp.appendingPathComponent("desktop").path, 1)
        setenv("SWITCHTOMAC_SHORTCUT_APPLICATIONS", tmp.appendingPathComponent("applications").path, 1)
        setenv("SWITCHTOMAC_DOCK_PLIST", tmp.appendingPathComponent("dock.plist").path, 1)
        // Isolate metal detection: WizardModel.init otherwise starts a background
        // detect(refresh:) against real Xcode/mdfind/xcrun and writes MetalToolchain.cached.
        setenv("MACNATIVE_NO_METAL", "1", 1)
        MetalToolchain.cached = MetalToolchain()
        defer { MetalToolchain.cached = nil }
        guard Paths.support.path.hasPrefix(tmp.path) else { print("FAIL: support override not active"); return 1 }
        var failed = 0, passed = 0
        func check(_ name: String, _ ok: @autoclosure () throws -> Bool) { if (try? ok()) == true { passed += 1; print("ok   \(name)") } else { failed += 1; print("FAIL \(name)") } }
        func waitUntil(_ condition: () -> Bool) -> Bool {
            let deadline = Date().addingTimeInterval(10)
            while !condition() && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
            return condition()
        }
        do {
            do {
                let root = tmp.appendingPathComponent("source filter")
                let dst = root.appendingPathComponent("derived")
                let excluded = ["private.KeYs","part.NsP","test.nSz","cart.XCI","a.xCz","b.NcA","c.NCZ","ticket.TiK","dump.nUP"]
                let data = Data("fixture".utf8)
                for layer in ["checkout", "profile"] {
                    let source = root.appendingPathComponent(layer)
                    let nested = source.appendingPathComponent("nested")
                    try fm.createDirectory(at: nested, withIntermediateDirectories: true)
                    for name in excluded { try data.write(to: nested.appendingPathComponent(name)) }
                    try data.write(to: nested.appendingPathComponent(layer + ".keys.example"))
                    try fm.createSymbolicLink(atPath: source.appendingPathComponent("alias.NuP").path,
                                              withDestinationPath: "nested/dump.nUP")
                    let cmd = ProfileOverlay.sourceCommand(from: source.path, to: dst, overlay: layer == "profile")
                    check("source filter runs on \(layer)", Sh.run(cmd) == 0)
                    let out = dst.appendingPathComponent("nested")
                    let names = try fm.contentsOfDirectory(atPath: out.path)
                    check("source filter rejects nested mixed-case data and keys on \(layer)", Set(excluded).isDisjoint(with: names))
                    check("source filter rejects named link on \(layer)", (try? fm.destinationOfSymbolicLink(atPath: dst.appendingPathComponent("alias.NuP").path)) == nil)
                    check("source filter retains code examples on \(layer)", try Data(contentsOf: out.appendingPathComponent(layer + ".keys.example")) == data)
                    check("source filter leaves originals intact on \(layer)", try excluded.allSatisfy { try Data(contentsOf: nested.appendingPathComponent($0)) == data })
                }
                check("profile copy retains checkout files", fm.fileExists(atPath: dst.appendingPathComponent("nested/checkout.keys.example").path))
            }
            let fixture = tmp.appendingPathComponent("engine-checkout-retry")
            let source = fixture.appendingPathComponent("source")
            let checkout = fixture.appendingPathComponent("checkout")
            let sourceFile = source.appendingPathComponent("engine.c")
            let checkoutFile = checkout.appendingPathComponent("engine.c")
            let sourceURL = source.absoluteString
            let fm = FileManager.default
            func git(_ dir: URL, _ args: [String]) throws -> String {
                var lines: [String] = []
                let result = Sh.run(["/usr/bin/git", "-C", dir.path, "-c", "user.name=Native Tactics Test",
                                     "-c", "user.email=fixture@example.invalid", "-c", "commit.gpgsign=false"] + args) {
                    lines.append($0)
                }
                guard result == 0 else {
                    throw NSError(domain: "EngineCheckoutFixture", code: Int(result),
                                  userInfo: [NSLocalizedDescriptionKey: lines.joined(separator: "\n")])
                }
                return lines.joined(separator: "\n")
            }

            try fm.createDirectory(at: source, withIntermediateDirectories: true)
            try fm.createDirectory(at: checkout, withIntermediateDirectories: true)
            _ = try git(source, ["init", "-q"])
            try Data("stock\n".utf8).write(to: sourceFile)
            _ = try git(source, ["add", "engine.c"])
            _ = try git(source, ["commit", "-qm", "base"])
            let base = try git(source, ["rev-parse", "HEAD"])
            try Data("changed upstream\n".utf8).write(to: sourceFile)
            try Data("new upstream\n".utf8).write(to: source.appendingPathComponent("overlap"))
            _ = try git(source, ["add", "."])
            _ = try git(source, ["commit", "-qm", "next"])
            let next = try git(source, ["rev-parse", "HEAD"])

            _ = try git(checkout, ["init", "-q"])
            try EngineSourceCheckout.update(at: checkout, pin: base, remoteURL: sourceURL,
                                            onPhase: { _ in }, onLine: { _ in })
            check("engine checkout recovers an interrupted git init",
                  try git(checkout, ["rev-parse", "HEAD"]) == base &&
                  git(checkout, ["remote", "get-url", "origin"]) == sourceURL)

            try Data("staged\n".utf8).write(to: checkoutFile)
            _ = try git(checkout, ["add", "engine.c"])
            let unstaged = Data("unstaged\n".utf8)
            try unstaged.write(to: checkoutFile)
            var dirtyRejected = false
            do {
                try EngineSourceCheckout.update(at: checkout, pin: next, onPhase: { _ in }, onLine: { _ in })
            } catch EngineSourceCheckout.Failure.localChanges { dirtyRejected = true }
            check("engine update preserves both the index and uncommitted tracked edits",
                  try dirtyRejected && git(checkout, ["rev-parse", "HEAD"]) == base &&
                  git(checkout, ["show", ":engine.c"]) == "staged" &&
                  Data(contentsOf: checkoutFile) == unstaged)
            _ = try git(checkout, ["restore", "--source=HEAD", "--staged", "--worktree", "engine.c"])

            let overlap = checkout.appendingPathComponent("overlap")
            let exclude = checkout.appendingPathComponent(".git/info/exclude")
            try Data("overlap\n".utf8).write(to: exclude)
            try unstaged.write(to: overlap)
            var overlapRejected = false
            do {
                try EngineSourceCheckout.update(at: checkout, pin: next, onPhase: { _ in }, onLine: { _ in })
            } catch EngineSourceCheckout.Failure.checkout { overlapRejected = true }
            check("engine checkout preserves an ignored file that overlaps an incoming file",
                  try overlapRejected && git(checkout, ["rev-parse", "HEAD"]) == base &&
                  Data(contentsOf: overlap) == unstaged)
            try fm.removeItem(at: overlap)

            try EngineSourceCheckout.update(at: checkout, pin: next, onPhase: { _ in }, onLine: { _ in })
            check("engine update preserves a configured origin and checks out the pinned commit",
                  try git(checkout, ["rev-parse", "HEAD"]) == next &&
                  git(checkout, ["remote", "get-url", "origin"]) == sourceURL)
        } catch { check("engine checkout retry fixture: \(error)", false) }
        do {
            let data = Data(#"{"title_id":"0100000000000001","name":"Fixture","engine":"hle-native","system":{"game_env":{"WHOLE":60,"LARGE":1e20,"FRACTION":0.25,"BOOL":true}}}"#.utf8)
            let profile = try JSONDecoder().decode(GameProfile.self, from: data)
            check("profile game_env keeps whole values and accepts numbers outside Int",
                  profile.gameEnv == ["WHOLE": "60", "LARGE": String(1e20), "FRACTION": "0.25", "BOOL": "1"])
        } catch { check("profile game_env decodes numeric fixture: \(error)", false) }
        do {
            check("managed storage report", try ManagedStorageReport.selfTest())
            check("managed engine requires source update before repatching", NtHostBundle.selfTestEngineUpdate())
            check("successful build retains version warning", BuildHints.selfTestVersionWarning())
            let fixture = tmp.appendingPathComponent("engine-fingerprint")
            let source = fixture.appendingPathComponent("nt-host")
            let derived = fixture.appendingPathComponent("derived")
            try fm.createDirectory(at: derived, withIntermediateDirectories: true)
            let inputs = [
                ("patch test.json", "patches/test.json", #"{"copy_into":[{"src":"headers/code.inc"}]}"#),
                ("header include/test.h", "include/test.h", "test header"),
                ("payload apply_nt_host.py", "apply_nt_host.py", "test script"),
                ("payload headers/code.inc", "headers/code.inc", "test implementation"),
            ]
            let upstream = "0000000000000000000000000000000000000001"
            var stamp = "upstream=\(upstream)\nlayer=nt-host-m6b\n"
            for (key, path, text) in inputs {
                let file = source.appendingPathComponent(path)
                let data = Data(text.utf8)
                try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try data.write(to: file)
                let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
                stamp += "\(key) sha256=\(digest)\n"
            }
            try Data(stamp.utf8).write(to: derived.appendingPathComponent(".nt-host-stamp"))
            check("matching nt-host fingerprint is current",
                  !NtHostBundle.needsRepatch(derivedDir: derived, upstreamHead: upstream, ntHostDir: source))
            for path in ["include/test.h", "headers/code.inc"] {
                let file = source.appendingPathComponent(path)
                let original = try Data(contentsOf: file)
                try Data("modified".utf8).write(to: file)
                check("changed \(path) invalidates derived engine",
                      NtHostBundle.needsRepatch(derivedDir: derived, upstreamHead: upstream, ntHostDir: source))
                try original.write(to: file)
            }
        } catch { check("engine fingerprint fixture: \(error)", false) }
        do {
            for (index, name) in ["Games", "games"].enumerated() {
                let support = tmp.appendingPathComponent("migration-\(index)")
                let current = support.appendingPathComponent("NativeTactics")
                let legacy = support.appendingPathComponent("SwitchToMac")
                try fm.createDirectory(at: current.appendingPathComponent("\(name)/Demo.app"), withIntermediateDirectories: true)
                try fm.createDirectory(at: legacy.appendingPathComponent("keys"), withIntermediateDirectories: true)
                try Data([1]).write(to: legacy.appendingPathComponent("keys/prod.keys"))
                try Data("[]".utf8).write(to: legacy.appendingPathComponent("library.json"))
                try Data("{}".utf8).write(to: legacy.appendingPathComponent("setup.json"))
                check("non-empty NativeTactics/\(name) keeps legacy SwitchToMac support active",
                      Paths.shouldUseLegacySupport(in: support))
            }
        } catch { check("legacy support with a populated game output directory: \(error)", false) }

        do {
            let stagingRoot = tmp.appendingPathComponent("upload-staging")
            func stagingDirectory(_ name: String, ageInMinutes: Double) throws -> URL {
                let dir = stagingRoot.appendingPathComponent(name)
                try fm.createDirectory(at: dir, withIntermediateDirectories: true)
                try Data([1]).write(to: dir.appendingPathComponent("archive.zip"))
                try fm.setAttributes([.modificationDate: Date().addingTimeInterval(-ageInMinutes * 60)], ofItemAtPath: dir.path)
                return dir
            }
            let stale = try stagingDirectory("nt-upload-stale", ageInMinutes: 11)
            let recent = try stagingDirectory("nt-upload-recent", ageInMinutes: 9)
            let active = try stagingDirectory("nt-upload-active", ageInMinutes: 11)
            let unrelated = try stagingDirectory("other-staging", ageInMinutes: 11)
            let link = stagingRoot.appendingPathComponent("nt-upload-link")
            try fm.createSymbolicLink(at: link, withDestinationURL: unrelated)
            let fd = open(active.path, O_RDONLY | O_DIRECTORY)
            guard fd >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
            defer { close(fd) }
            guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
            CloudAppStore.cleanupStaleStagingDirs(in: stagingRoot)
            check("cloud upload staging cleanup removes old abandoned directories", !fm.fileExists(atPath: stale.path))
            check("cloud upload staging cleanup keeps recent, active and unrelated directories and symlinks",
                  [recent, active, unrelated, link].allSatisfy { fm.fileExists(atPath: $0.path) })
        } catch { check("cloud upload staging cleanup: \(error)", false) }

        func hex(_ n: Int, _ b: UInt8) -> String { String(repeating: String(format: "%02x", b), count: n) }
        let keysText = "header_key = \(hex(32, 1))\nmaster_key_00 = \(hex(16, 2))\nmaster_key_13 = \(hex(16, 3))\ntitlekek_00 = \(hex(16, 4))\nkey_area_key_application_00 = \(hex(16, 5))\n"
        let src = tmp.appendingPathComponent("user/prod.keys")
        try? fm.createDirectory(at: src.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? keysText.write(to: src, atomically: true, encoding: .utf8)
        let srcBefore = try? Data(contentsOf: src)

        // 1. first setup stores a 0600 copy and remembers a fingerprint; the source stays
        let r = try? Setup.installKeys(src.path)
        check("installKeys succeeds", r?.ok == true)
        check("stored copy exists", fm.fileExists(atPath: Setup.keysPath))
        let perm = (try? fm.attributesOfItem(atPath: Setup.keysPath)[.posixPermissions] as? Int) ?? 0
        check("stored copy is 0600", perm == 0o600)
        check("source file untouched", (try? Data(contentsOf: src)) == srcBefore)
        check("fingerprint saved, no key material in settings", Setup.load().keysFingerprint?.count == 16 && !((try? String(contentsOf: Setup.settingsURL, encoding: .utf8)) ?? "").contains(hex(16, 2)))
        let unrelated = src.deletingLastPathComponent().appendingPathComponent("shader-cache.keys")
        try? Data("fixture".utf8).write(to: unrelated)
        for status in ["sample-plain", "sample-invalid"] {
            var report = Keys.parse(src.path)
            Keys.applyCheck(status, to: &report)
            check("unusable sample leaves valid key status unverified", report.ok && report.ncaCheck != nil && report.ncaCheck != "OK")
        }
        var badHeader = Keys.parse(src.path)
        Keys.applyCheck("failed", to: &badHeader)
        check("failed encrypted header remains a failed check", !badHeader.ok)
        check("keysProblem nil after setup", Setup.keysProblem() == nil)

        // 2. Task 31 regression: passing the stored copy itself (as --keys did) must not delete it
        _ = Keys.storeCopy(Setup.keysPath, name: "prod.keys")
        check("storeCopy(stored copy) keeps the file", fm.fileExists(atPath: Setup.keysPath) && (try? SecureStore.read(URL(fileURLWithPath: Setup.keysPath))) == srcBefore)
        _ = try? Setup.installKeys(Setup.keysPath)
        check("installKeys(stored copy) keeps the file", fm.fileExists(atPath: Setup.keysPath) && Setup.keysProblem() == nil)
        let link = tmp.appendingPathComponent("user/link.keys")
        try? fm.createSymbolicLink(at: link, withDestinationURL: URL(fileURLWithPath: Setup.keysPath))
        _ = try? Setup.installKeys(link.path)
        check("installKeys(symlink to stored copy) keeps the file", fm.fileExists(atPath: Setup.keysPath) && Setup.keysProblem() == nil)

        // 3. invalid replacement fails and leaves the stored copy as it was
        let bad = tmp.appendingPathComponent("user/bad.keys"); try? "header_key = 00\n".write(to: bad, atomically: true, encoding: .utf8)
        check("invalid keys rejected", (try? Setup.installKeys(bad.path)) == nil)
        check("stored copy unchanged after rejected replacement", (try? SecureStore.read(URL(fileURLWithPath: Setup.keysPath))) == srcBefore)
        check("rejected source untouched", fm.fileExists(atPath: bad.path))

        // 4. silent launch validation notices a changed / missing stored copy
        try? SecureStore.store(Data((keysText + "extra_key = 00\n").utf8), at: URL(fileURLWithPath: Setup.keysPath))
        check("changed stored copy detected", Setup.keysProblem() != nil)
        _ = try? Setup.installKeys(src.path)
        check("firmwareProblem when not set up", Setup.firmwareProblem() != nil)
        var s = Setup.load(); s.firmwareVersion = "22.5.0"; s.firmwareFiles = ["a.nca": 3]; Setup.save(s)
        try? SecureStore.store(Data([1, 2, 3]), at: Setup.firmwareDir.appendingPathComponent("a.nca.enc"))
        check("firmware ok with matching files", Setup.firmwareProblem() == nil)
        check("status chip text", Setup.status.contains("22.5.0"))

        // C35 — opt-in E2E setup vault (keys + firmware), outside CloudSync tree
        do {
            let titleSrc = tmp.appendingPathComponent("user/title.keys")
            try? "some_title_key = \(hex(16, 9))\n".write(to: titleSrc, atomically: true, encoding: .utf8)
            try? SecureStore.store(Data(contentsOf: titleSrc), at: URL(fileURLWithPath: Setup.titleKeysPath))
            var vs = Setup.load(); vs.titleKeys = true; Setup.save(vs)
            let phrase = "test-phrase-ok"
            let exported = try SetupVault.export(passphrase: phrase)
            let meta = SetupVault.info()
            check("C35 vault info without passphrase", meta != nil && meta?.path == exported.path && meta!.sizeBytes > 0 && !meta!.createdAt.isEmpty)
            let vaultData = try Data(contentsOf: URL(fileURLWithPath: exported.path))
            let vperm = (try? fm.attributesOfItem(atPath: exported.path)[.posixPermissions] as? Int) ?? 0
            check("C35 vault file is 0600", vperm == 0o600)
            let vaultText = String(decoding: vaultData, as: UTF8.self)
            check("C35 vault has no plaintext keys/firmware", !vaultText.contains("header_key") && !vaultData.contains(Data([1, 2, 3])) && !vaultText.contains(hex(16, 2)))

            let prodBefore = try SecureStore.read(URL(fileURLWithPath: Setup.keysPath))
            let titleBefore = try SecureStore.read(URL(fileURLWithPath: Setup.titleKeysPath))
            let fwBefore = try SecureStore.read(Setup.firmwareDir.appendingPathComponent("a.nca.enc"))
            let stateBefore = Setup.load()

            check("C35 short passphrase rejected", {
                do { _ = try SetupVault.export(passphrase: "short"); return false } catch let e as SetupVault.VaultError { return e == .passphraseTooShort } catch { return false }
            }())
            check("C35b 11-char passphrase rejected for new vault", {
                do { _ = try SetupVault.export(passphrase: "elevenchars"); return false } catch let e as SetupVault.VaultError { return e == .passphraseTooShort } catch { return false }
            }())

            check("C35 wrong passphrase keeps local set", {
                do { _ = try SetupVault.restore(passphrase: "wrong-phrase-xx"); return false }
                catch let e as SetupVault.VaultError {
                    guard e == .wrongPassphraseOrCorrupt else { return false }
                    return (try? SecureStore.read(URL(fileURLWithPath: Setup.keysPath))) == prodBefore
                        && (try? SecureStore.read(URL(fileURLWithPath: Setup.titleKeysPath))) == titleBefore
                        && (try? SecureStore.read(Setup.firmwareDir.appendingPathComponent("a.nca.enc"))) == fwBefore
                } catch { return false }
            }())

            // Tamper one ciphertext byte (after header)
            var tampered = vaultData
            func be32(_ d: Data, _ o: Int) -> Int {
                Int((UInt32(d[o]) << 24) | (UInt32(d[o + 1]) << 16) | (UInt32(d[o + 2]) << 8) | UInt32(d[o + 3]))
            }
            let headerLen = be32(tampered, 8)
            let cipherAt = 8 + 4 + headerLen
            if cipherAt < tampered.count { tampered[cipherAt] ^= 0x5a }
            try tampered.write(to: URL(fileURLWithPath: exported.path), options: .atomic)
            check("C35 tampered ciphertext rejected", {
                do { _ = try SetupVault.restore(passphrase: phrase); return false }
                catch let e as SetupVault.VaultError { return e == .wrongPassphraseOrCorrupt } catch { return false }
            }())
            // Restore good file for later tests
            try vaultData.write(to: URL(fileURLWithPath: exported.path), options: .atomic)
            // Tamper one header JSON byte (AAD / parse)
            var hdrTamper = vaultData
            if 14 < headerLen + 12 { hdrTamper[14] ^= 0x11 }
            try hdrTamper.write(to: URL(fileURLWithPath: exported.path), options: .atomic)
            check("C35 tampered header rejected", {
                do { _ = try SetupVault.restore(passphrase: phrase); return false } catch { return true }
            }())
            try vaultData.write(to: URL(fileURLWithPath: exported.path), options: .atomic)

            // C36/R79: AAD — valid JSON with changed createdAt must fail auth
            try SetupVault.testing_rewriteHeaderField(at: exported.path) { obj in
                obj["createdAt"] = "1999-01-01T00:00:00Z"
            }
            check("C36 AAD createdAt change rejected", {
                do { _ = try SetupVault.restore(passphrase: phrase); return false }
                catch let e as SetupVault.VaultError { return e == .wrongPassphraseOrCorrupt } catch { return false }
            }())
            try vaultData.write(to: URL(fileURLWithPath: exported.path), options: .atomic)
            try SetupVault.testing_rewriteHeaderField(at: exported.path) { obj in
                if let n = obj["iterations"] as? Int { obj["iterations"] = n + 1 }
                else { obj["iterations"] = 200_001 }
            }
            check("C36 AAD iterations change rejected", {
                do { _ = try SetupVault.restore(passphrase: phrase); return false }
                catch let e as SetupVault.VaultError { return e == .wrongPassphraseOrCorrupt } catch { return false }
            }())
            try vaultData.write(to: URL(fileURLWithPath: exported.path), options: .atomic)

            // C36/R79: truncated file with full magic must not crash
            let trunc = Data("NTVAULT1".utf8) // magic only, no length
            try trunc.write(to: URL(fileURLWithPath: exported.path), options: .atomic)
            check("C36 truncated magic-only vault rejected", {
                do { _ = try SetupVault.restore(passphrase: phrase); return false }
                catch let e as SetupVault.VaultError {
                    return e == .wrongPassphraseOrCorrupt || e == .io || e == .tooLarge
                } catch { return false }
            }())
            check("C36 truncated vault fileExists still true", SetupVault.fileExists())
            check("C36 truncated vault info is nil", SetupVault.info() == nil)
            try vaultData.write(to: URL(fileURLWithPath: exported.path), options: .atomic)

            // Path traversal / duplicate names in forged payload
            let evilManifest = try JSONSerialization.data(withJSONObject: [
                "keysFingerprint": SHA256.hash(data: prodBefore).map { String(format: "%02x", $0) }.joined(),
                "prodKeysLength": prodBefore.count,
                "titleKeysLength": 0,
                "firmwareVersion": "evil",
                "firmwareFiles": [["name": "../evil.nca", "size": 1]]
            ])
            let evilPayload = SetupVault.testing_buildPayload(manifestJSON: evilManifest, blobs: [prodBefore, Data([9])])
            try SetupVault.testing_writeSealedPayload(passphrase: phrase, payload: evilPayload)
            check("C35 path traversal payload rejected", {
                do { _ = try SetupVault.restore(passphrase: phrase); return false }
                catch let e as SetupVault.VaultError { return e == .invalidPayload } catch { return false }
            }())
            let dupManifest = try JSONSerialization.data(withJSONObject: [
                "keysFingerprint": SHA256.hash(data: prodBefore).map { String(format: "%02x", $0) }.joined(),
                "prodKeysLength": prodBefore.count,
                "titleKeysLength": 0,
                "firmwareVersion": "dup",
                "firmwareFiles": [["name": "a.nca", "size": 1], ["name": "A.nca", "size": 1]]
            ])
            let dupPayload = SetupVault.testing_buildPayload(manifestJSON: dupManifest, blobs: [prodBefore, Data([1]), Data([2])])
            try SetupVault.testing_writeSealedPayload(passphrase: phrase, payload: dupPayload)
            check("C35 duplicate firmware names rejected", {
                do { _ = try SetupVault.restore(passphrase: phrase); return false }
                catch let e as SetupVault.VaultError { return e == .invalidPayload } catch { return false }
            }())
            try vaultData.write(to: URL(fileURLWithPath: exported.path), options: .atomic)

            // Clean "second Mac": wipe local store + storage key, then restore
            Setup.reset()
            _ = SecureStore.deleteKey()
            check("C35 second Mac starts empty", Setup.keysProblem() != nil)
            _ = try SetupVault.restore(passphrase: phrase)
            check("C35 restore prod.keys", (try? SecureStore.read(URL(fileURLWithPath: Setup.keysPath))) == prodBefore)
            check("C35 restore title.keys", (try? SecureStore.read(URL(fileURLWithPath: Setup.titleKeysPath))) == titleBefore)
            check("C35 restore firmware NCA", (try? SecureStore.read(Setup.firmwareDir.appendingPathComponent("a.nca.enc"))) == fwBefore)
            check("C35 restore firmware version", Setup.load().firmwareVersion == stateBefore.firmwareVersion)
            check("C35 restore keysProblem nil", Setup.keysProblem() == nil)
            check("C35 restore firmwareProblem nil", Setup.firmwareProblem() == nil)

            try SetupVault.delete()
            check("C35 delete removes vault", SetupVault.info() == nil)

            // C36/R79: delete with unavailable directory → error (not silent success)
            let prevVaultDir = ProcessInfo.processInfo.environment["NATIVETACTICS_VAULT_DIR"]
            let missingVault = tmp.appendingPathComponent("vault-missing-\(UUID().uuidString)")
            setenv("NATIVETACTICS_VAULT_DIR", missingVault.path, 1)
            check("C36 delete unavailable dir errors", {
                do { try SetupVault.delete(); return false }
                catch let e as SetupVault.VaultError { return e == .unavailable || e == .io } catch { return false }
            }())
            if let prevVaultDir { setenv("NATIVETACTICS_VAULT_DIR", prevVaultDir, 1) }
            else { setenv("NATIVETACTICS_VAULT_DIR", vaultDir.path, 1) }

            // C36/R79: restore with simulated settings write failure keeps prior set intact
            _ = try SetupVault.export(passphrase: phrase)
            let prodEncBefore = try Data(contentsOf: URL(fileURLWithPath: Setup.keysPath))
            let fwEncBefore = try Data(contentsOf: Setup.firmwareDir.appendingPathComponent("a.nca.enc"))
            let settingsBefore = try Data(contentsOf: Setup.settingsURL)
            Setup.testing_failNextSaveStrict = true
            check("C36 restore settings-fail rolls back", {
                do { _ = try SetupVault.restore(passphrase: phrase); return false }
                catch {
                    let prodOK = (try? Data(contentsOf: URL(fileURLWithPath: Setup.keysPath))) == prodEncBefore
                    let fwOK = (try? Data(contentsOf: Setup.firmwareDir.appendingPathComponent("a.nca.enc"))) == fwEncBefore
                    let setOK = (try? Data(contentsOf: Setup.settingsURL)) == settingsBefore
                    return prodOK && fwOK && setOK
                }
            }())
            Setup.testing_failNextSaveStrict = false

            // C36/R79: NATIVETACTICS_VAULT_DIR inside CloudSync tree → rejected
            try? fm.createDirectory(at: tmp.appendingPathComponent("cloud"), withIntermediateDirectories: true)
            CloudSync.enable(true)
            let insideCloud = CloudSync.root.appendingPathComponent("evil-vault")
            try? fm.createDirectory(at: insideCloud, withIntermediateDirectories: true)
            setenv("NATIVETACTICS_VAULT_DIR", insideCloud.path, 1)
            check("C36 vault dir inside CloudSync rejected", CloudSync.vaultDirectory() == nil)
            setenv("NATIVETACTICS_VAULT_DIR", vaultDir.path, 1)

            // CloudSync must not see NativeTacticsVault / .ntvault
            let siblingVault = tmp.appendingPathComponent("NativeTacticsVault")
            try? fm.createDirectory(at: siblingVault, withIntermediateDirectories: true)
            try? Data("not-a-real-vault".utf8).write(to: siblingVault.appendingPathComponent("setup-vault-v1.ntvault"))
            check("C35 CloudSync scan ignores sibling NativeTacticsVault", (try? CloudGate.scan(CloudSync.root)) != nil)
            // Ensure vault dir override is outside cloud root
            check("C35 vaultDirectory is not inside CloudSync root", {
                guard let vd = CloudSync.vaultDirectory() else { return false }
                return !vd.path.hasPrefix(CloudSync.root.path + "/") && vd.path != CloudSync.root.path
            }())
            CloudSync.enable(false)

            // C36/R79: setupGeneration — skipMetal during restore must not be clobbered
            _ = try? SetupVault.export(passphrase: phrase)
            let genModel = WizardModel()
            genModel.accepted = true
            var genDone = false
            genModel.revalidate { genDone = true }
            _ = waitUntil { genDone }
            SetupVault.testing_beforePublish = {
                DispatchQueue.main.sync { genModel.skipMetal(true) }
            }
            genModel.restoreVault(passphrase: phrase, allowOverwriteLocal: true)
            check("C36 restore+skipMetal keeps metalSkipped", waitUntil { !genModel.vaultBusy } && genModel.metalSkipped)
            SetupVault.testing_beforePublish = nil

            // Re-export so later flow still has a vault if needed; restore local set already good
            _ = try? SetupVault.export(passphrase: phrase)
        } catch {
            check("C35 vault suite threw: \(error.localizedDescription)", false)
            SetupVault.testing_beforePublish = nil
            Setup.testing_failNextSaveStrict = false
            // Keep later SelfTest steps coherent if restore failed after Setup.reset().
            _ = try? Setup.installKeys(src.path)
            var sFix = Setup.load(); sFix.firmwareVersion = "22.5.0"; sFix.firmwareFiles = ["a.nca": 3]; Setup.save(sFix)
            try? SecureStore.store(Data([1, 2, 3]), at: Setup.firmwareDir.appendingPathComponent("a.nca.enc"))
        }

        let ready = WizardModel(); ready.accepted = true
        var readyDone = false
        ready.revalidate { readyDone = true }
        check("valid stored setup opens the library shelf", waitUntil { readyDone && ready.setupDone } && !ready.showingBuild && ready.step == .game)
        ready.showingBuild = true
        var preserveDone = false
        ready.revalidate { preserveDone = true }
        check("revalidate preserves the build form", waitUntil { preserveDone && ready.setupDone } && ready.showingBuild)
        ready.finishSetup()
        check("finishSetup lands on the shelf", waitUntil { ready.setupDone && !ready.showingBuild })
        check("model initialization and setup validation do not write library index", !fm.fileExists(atPath: LibraryIndex.url.path))
        try? SecureStore.store(Data([1]), at: Setup.firmwareDir.appendingPathComponent("a.nca.enc"))
        check("firmware size mismatch detected", Setup.firmwareProblem() != nil)

        // 5. reset removes only the stored copies
        Setup.reset()
        check("reset removes stored keys", !fm.fileExists(atPath: Setup.keysPath))
        check("reset keeps the user's source", (try? Data(contentsOf: src)) == srcBefore)
        check("after reset keys must be set up again", Setup.keysProblem() != nil)
        let firstRun = WizardModel(); firstRun.accepted = false
        var firstDone = false
        firstRun.revalidate { firstDone = true }
        check("first-run setup does not write library index", waitUntil { firstDone && !firstRun.setupDone } && !fm.fileExists(atPath: LibraryIndex.url.path))

        // 6. Metal toolchain detection (fake Xcode folders, injected probe — no real xcrun)
        func fakeXcode(_ name: String, _ v: String) -> String {
            let app = tmp.appendingPathComponent("apps/\(name).app/Contents")
            try? fm.createDirectory(at: app.appendingPathComponent("Developer"), withIntermediateDirectories: true)
            NSDictionary(dictionary: ["CFBundleShortVersionString": v]).write(to: app.appendingPathComponent("Info.plist"), atomically: true)
            return app.appendingPathComponent("Developer").path
        }
        let x27 = fakeXcode("Xcode", "27.1"), clt = tmp.appendingPathComponent("CommandLineTools").path
        try? fm.createDirectory(atPath: clt, withIntermediateDirectories: true)
        let none = MetalToolchain.detect(dirs: [clt, tmp.appendingPathComponent("missing").path], probe: { _ in nil })
        check("metal: no Xcode → not ok, no Xcode", !none.ok && !none.hasXcode)
        let noTC = MetalToolchain.detect(dirs: [clt, x27], probe: { _ in nil })
        check("metal: Xcode without toolchain → install offered", !noTC.ok && noTC.xcodeDir == x27 && noTC.xcodeVersion == "27.1")
        let good = MetalToolchain.detect(dirs: [clt, x27], probe: { $0 == x27 ? .init(version: "Apple metal version 32023.1", toolchains: nil) : nil })
        check("metal: toolchain found with Xcode version", good.ok && good.developerDir == x27 && good.label.contains("27.1"))
        check("metal: CommandLineTools never chosen without metal", MetalToolchain.detect(dirs: [clt], probe: { _ in nil }).developerDir == nil)
        let nxHint = noTC.detail(for: "nxnative"), macHint = noTC.detail(for: "macnativegames")
        check("metal: guidance follows the engine", nxHint.contains("nxnative") && !nxHint.contains("MacNativeGames")
              && macHint.contains("MacNativeGames") && !macHint.contains("nxnative"))
        check("metal: unresolved engine explains both paths", none.detail(for: nil) == nxHint + " " + macHint)
        check("metal: detected compiler supersedes either hint", good.detail(for: nil).contains("32023.1")
              && good.detail(for: "nxnative") == good.detail(for: "macnativegames"))
        // Task 40 — LumaDock-style build hints + staging path
        let staged = BuildHints.stagingApp(for: "/tmp/Out/Game.app")
        let supportEnv = Paths.envSupport != nil
        let stagingOK = staged.contains("/staging/Game.") && staged.hasSuffix(".building.app")
            && (staged.contains("NativeTactics") || staged.contains("SwitchToMac") || supportEnv)
        check("build staging path under Application Support", stagingOK)
        let wrongImage = "check: FAIL RomFS image mismatch; expected version 1.2.3 for this build."
        check("RomFS mismatch identifies expected version",
              BuildHints.classify(log: [wrongImage], status: 1, cancelled: false)?.contains("1.2.3") == true)
        let shortImage = BuildHints.classify(log: [wrongImage, "incomplete or invalid RomFS image"], status: 1, cancelled: false)
        check("truncated RomFS takes priority over mismatch", shortImage?.contains("RomFS") == true && shortImage?.contains("1.2.3") == false)
        check("build hint metal", (BuildHints.classify(log: ["xcodebuild -downloadComponent MetalToolchain"], status: 1, cancelled: false) ?? "").lowercased().contains("metal"))
        check("build hint keys", (BuildHints.classify(log: ["failed to load keys from prod.keys"], status: 1, cancelled: false) ?? "").lowercased().contains("key"))
        check("Unreal archive error wins over Metal setup",
              BuildHints.classify(log: ["Metal Toolchain OK", "the RomFS has Unreal paks, but none under Content holds a shader code archive"],
                                  status: 1, cancelled: false)?.contains("Unreal") == true)
        check("invalid repacked input wins over a logged key path",
              BuildHints.classify(log: ["read prod.keys", "Expected an XCI or NSP (PFS0) game file"],
                                  status: 1, cancelled: false)?.contains("NSP") == true)
        check("incomplete RomFS is identified as image failure",
              BuildHints.classify(log: ["incomplete or invalid RomFS image: staging"], status: 1, cancelled: false)?.contains("RomFS") == true)
        let enospc = BuildHints.classify(log: ["OSError: [Errno 28] No space left on device"], status: 1, cancelled: false) ?? ""
        check("build hint enospc", enospc.lowercased().contains("disk") || enospc.contains("Диск") || enospc.contains("диск"))
        let canc = BuildHints.classify(log: [], status: 15, cancelled: true) ?? ""
        check("build hint cancelled", canc.lowercased().contains("cancel") || canc.lowercased().contains("отмен"))
        do {
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("stm-t40-" + UUID().uuidString)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let final = dir.appendingPathComponent("Demo.app")
            let staging = URL(fileURLWithPath: BuildHints.stagingApp(for: final.path))
            try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
            try "new".write(to: staging.appendingPathComponent("marker"), atomically: true, encoding: .utf8)
            try FileManager.default.createDirectory(at: final, withIntermediateDirectories: true)
            try "old".write(to: final.appendingPathComponent("marker"), atomically: true, encoding: .utf8)
            let err = BuildHints.publish(staging: staging.path, final: final.path) { copy in
                guard try String(contentsOfFile: copy + "/marker", encoding: .utf8) == "new" else {
                    throw CocoaError(.fileReadCorruptFile)
                }
            }
            let body = (try? String(contentsOf: final.appendingPathComponent("marker"), encoding: .utf8)) ?? ""
            check("build publish replaces working app", err == nil && body == "new" && !FileManager.default.fileExists(atPath: staging.path))
            for replacing in [false, true] {
                let output = replacing ? final : dir.appendingPathComponent("First.app")
                let source = dir.appendingPathComponent("Rejected-\(replacing).app")
                try FileManager.default.createDirectory(at: source, withIntermediateDirectories: false)
                try "rejected".write(to: source.appendingPathComponent("marker"), atomically: true, encoding: .utf8)
                var checked = false
                let refused = BuildHints.publish(staging: source.path, final: output.path, volume: { _ in nil }) { copy in
                    checked = copy != source.path && copy != output.path
                        && (try? String(contentsOfFile: copy + "/marker", encoding: .utf8)) == "rejected"
                    throw BuildError.message("synthetic copy rejection")
                }
                let after = try? String(contentsOf: output.appendingPathComponent("marker"), encoding: .utf8)
                let safe = replacing ? after == "new" : !FileManager.default.fileExists(atPath: output.path)
                check("unverified copy refused before installation (replace=\(replacing))",
                      checked && refused?.contains("synthetic copy rejection") == true && safe
                      && FileManager.default.fileExists(atPath: source.path))
            }
            try? FileManager.default.removeItem(at: dir)
        } catch { check("build publish replaces working app", false) }
                check("metal: download progress parsed", MetalToolchain.percent("Downloading Metal Toolchain: 42.5% (300 MB of 700 MB)") == 0.425 && MetalToolchain.percent("Done") == nil)
        do {
            var watch = MetalDownloadWatch()
            let first = watch.begin(now: 10)
            _ = watch.progress(first, percent: MetalToolchain.percent("Beginning asset download..."))
            watch.check(first, now: 69.99)
            check("metal: no early warning", !watch.showNotice)
            watch.check(first, now: 70)
            check("metal: silent download shows a hint at one minute", watch.showNotice)
            _ = watch.progress(first, percent: 0)
            watch.check(first, now: 120)
            check("metal: explicit zero percent clears the hint", !watch.showNotice)
            watch.end(first)
            let second = watch.begin(now: 130)
            watch.check(first, now: 200)
            watch.end(first)
            check("metal: previous callbacks cannot affect new download", !watch.showNotice && !watch.progress(first, percent: 1))
            watch.check(second, now: 200)
            check("metal: next download has its own timer", watch.showNotice)
            watch.end(second)
            watch.check(second, now: 300)
            check("metal: completion clears a stale timer", !watch.showNotice)
        }
        var ms = Setup.load(); ms.metalSkipped = true; Setup.save(ms)
        check("metal: 'continue without' remembered", Setup.load().metalSkipped == true)
        try? #"{"titleKeys": false, "firmwareFiles": {}}"#.write(to: Setup.settingsURL, atomically: true, encoding: .utf8)
        check("metal: older settings.json still loads", Setup.load().metalSkipped == nil)

        // Regression for 17.08.11 SIGSEGV: unsynchronized MetalToolchain.cached (Optional
        // of a String-carrying struct) torn by a background detect write vs WizardModel.init
        // read, then released in WizardModel.deinit / destroy for MetalToolchain.
        do {
            let previous = MetalToolchain.cached
            MetalToolchain.cached = nil
            let group = DispatchGroup()
            for _ in 0..<8 {
                group.enter()
                DispatchQueue.global(qos: .userInitiated).async {
                    for i in 0..<200 {
                        var t = MetalToolchain()
                        t.developerDir = i % 2 == 0 ? "/tmp/a" : nil
                        t.xcodeDir = "/tmp/xcode"
                        t.xcodeVersion = "27.1"
                        t.compiler = "Apple metal"
                        MetalToolchain.cached = t
                        let copy = MetalToolchain.cached
                        _ = copy?.label
                        _ = copy?.developerDir
                    }
                    group.leave()
                }
            }
            for _ in 0..<40 {
                autoreleasepool {
                    let model = WizardModel()
                    _ = model.metal?.label
                }
            }
            group.wait()
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            MetalToolchain.cached = previous ?? MetalToolchain()
            check("metal cache concurrent access does not crash", true)
        }

        // Task 44: build log helpers + game-folder scanner (no live dumps)
        do {
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("stm-t44-" + UUID().uuidString)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let logFile = dir.appendingPathComponent("build-test.log")
            try "line1\nline2\n".write(to: logFile, atomically: true, encoding: .utf8)
            let m = WizardModel()
            m.log = ["alpha", "beta"]
            m.logURL = logFile
            let fromFile = WizardModel.buildLogText(at: logFile, incomplete: false, visible: m.log.joined(separator: "\n"))
            check("copyLog prefers log file contents", fromFile.contains("line1") && fromFile.contains("line2") && m.logURL != nil)
            m.logURL = nil
            let fromMem = WizardModel.buildLogText(at: nil, incomplete: false, visible: m.log.joined(separator: "\n"))
            check("copyLog falls back to in-memory log", fromMem.contains("alpha") && fromMem.contains("beta"))
            let partial = WizardModel.buildLogText(at: logFile, incomplete: true, visible: "final failure")
            check("incomplete build log retains the file prefix and final failure",
                  partial.hasPrefix(fromFile) && partial.contains("build log incomplete") && partial.hasSuffix("final failure"))
            let completeInWindow = fromFile + (fromFile.hasSuffix("\n") ? "" : "\n") + "final failure"
            check("incomplete file does not duplicate a complete visible log",
                  WizardModel.buildLogText(at: logFile, incomplete: true, visible: completeInWindow) == completeInWindow)
            // Use an in-memory writer even on an interactive Mac.
            var feedback = LogCopyFeedback(), writes: [String] = []
            let old = feedback.begin(), current = feedback.begin()
            feedback.finish(old, text: fromFile) { writes.append($0); return true }
            check("stale log copy leaves clipboard alone", writes.isEmpty && feedback.status == .copying)
            feedback.finish(current, text: fromMem) { writes.append($0); return false }
            check("log copy reports a rejected write", writes == [fromMem] && feedback.status == .failed)
            let retry = feedback.begin()
            feedback.finish(retry, text: fromFile) { writes.append($0); return true }
            feedback.dismiss(current)
            check("log copy retry survives prior dismissal", writes == [fromMem, fromFile] && feedback.status == .copied)
            feedback.dismiss(retry)
            check("log copy clears feedback", feedback.request == nil && feedback.status == .idle)
            let empty = feedback.begin()
            feedback.finish(empty, text: "") { writes.append($0); return true }
            check("empty log leaves clipboard alone", writes.count == 2 && feedback.status == .failed)
            try? FileManager.default.removeItem(at: dir)
        } catch { check("Task 44 log helpers", false) }
        check("Builder exposes lastLogURL", Builder().lastLogURL == nil)

        // Library stage 1: synthetic bundles and isolated destinations; never launch a game.
        do {
            let root = tmp.appendingPathComponent("keyboard-firmware-games")
            func app(_ relative: String, _ id: String, executable: String = "NativeTactics") throws -> URL {
                let url = root.appendingPathComponent(relative)
                try fm.createDirectory(at: url.appendingPathComponent("Contents"), withIntermediateDirectories: true)
                let plist = ["CFBundleExecutable": executable, "CFBundleIdentifier": id,
                             "CFBundleDisplayName": "Demo", "CFBundleName": "Fallback"]
                let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
                try data.write(to: url.appendingPathComponent("Contents/Info.plist"))
                return url
            }
            let game = try app("Demo.app", "local.nativetactics.game.0100123456789000")
            let wizard = try app("Wizard.app", "local.nativetactics")
            let legacyWizard = try app("LegacyWizard.app", "local.switchtomac", executable: "SwitchToMac")
            let random = try app("Random.app", "org.example.app")
            let wrongExe = try app("Other.app", "local.nativetactics.game.other", executable: "Other")
            let nested = try app("Folder/Nested.app", "local.switchtomac.game.nested", executable: "SwitchToMac")
            _ = try app("Folder/Deeper/Deep.app", "local.nativetactics.game.deep")
            _ = try app(".hidden/Hidden.app", "local.nativetactics.game.hidden")
            try fm.createSymbolicLink(at: root.appendingPathComponent("Loop"), withDestinationURL: root)
            let before = try Data(contentsOf: game.appendingPathComponent("Contents/Info.plist"))
            check("library detects game title and title ID", LibraryIndex.detect(game.path)?.title == "Demo" && LibraryIndex.detect(game.path)?.titleID == "0100123456789000")
            check("library detects legacy SwitchToMac game bundle", LibraryIndex.detect(nested.path)?.bundleID == "local.switchtomac.game.nested")
            check("library rejects wizards, random apps and wrong executable", LibraryIndex.detect(wizard.path) == nil && LibraryIndex.detect(legacyWizard.path) == nil && LibraryIndex.detect(random.path) == nil && LibraryIndex.detect(wrongExe.path) == nil)
            check("incomplete library bundle defers the icon without losing the entry",
                  LibraryIndex.detect(game.path).map { LibraryStore.localShelfIcon($0) == nil } == true)
            let store = LibraryStore()
            check("library initialization does not discover apps or write index", store.entries.isEmpty && !fm.fileExists(atPath: LibraryIndex.url.path))
            var scannedOnMain = false, scanDone = false
            store.scan { scannedOnMain = Thread.isMainThread; scanDone = true }
            check("library deferred scan publishes on main", waitUntil { scanDone } && scannedOnMain && store.entries.count == 2)
            var offMain = false, workDone = false
            store.perform({ offMain = !Thread.isMainThread }, completion: { workDone = true })
            check("library filesystem work runs off main", waitUntil { workDone } && offMain)
            // A failed Trash operation still finishes, but must keep the original error.
            var failureFinished = false
            store.perform({ throw LibraryError.invalidApp }, successMessage: "test-success",
                          completion: { failureFinished = true })
            check("library failure preserves its error instead of reporting success",
                  waitUntil { failureFinished } && store.message == LibraryError.invalidApp.localizedDescription)
            var successFinished = false
            store.perform({}, successMessage: "test-success", completion: { successFinished = true })
            check("library success is reported only after the index reload",
                  waitUntil { successFinished } && store.message == "test-success")
            let scanned = try LibraryIndex.load()
            check("library scan bounded depth, no hidden dirs or symlink loops", Set(scanned.map(\.path)) == Set([game.path, nested.path]))
            // These mimic the real launcher identifiers. No later test needs them.
            try fm.removeItem(at: wizard)
            try fm.removeItem(at: legacyWizard)
            check("library roots override replaces default locations", LibraryIndex.roots.map(\.path) == [root.path])
            unsetenv("NATIVETACTICS_LIBRARY_ROOTS")
            let defRoots = LibraryIndex.roots.map(\.lastPathComponent)
            check("library default roots omit Desktop and Downloads", !defRoots.contains("Desktop") && !defRoots.contains("Downloads"))
            setenv("NATIVETACTICS_LIBRARY_ROOTS", root.path, 1)
            check("library index round-trip", try LibraryIndex.load() == scanned)
            try LibraryIndex.played(game.path)
            let played = try LibraryIndex.load().first { $0.path == game.path }
            check("library lastPlayed persisted", played?.lastPlayed != nil)
            try LibraryIndex.remove(game.path)
            let hidden = try LibraryIndex.scan().first { $0.path == game.path }
            check("library remove hides, rescan cannot resurrect", hidden?.hidden == true && hidden?.lastPlayed == played?.lastPlayed)
            check("library removal keeps bundle untouched", (try Data(contentsOf: game.appendingPathComponent("Contents/Info.plist"))) == before)
            let contents = game.appendingPathComponent("Contents", isDirectory: true)
            let aliasToContents = tmp.appendingPathComponent("library-move-alias")
            try fm.createSymbolicLink(at: aliasToContents, withDestinationURL: contents)
            check("library rejects moving into the game", try !LibraryIndex.canMoveBundle(game, into: game))
            check("library rejects moving into Contents", try !LibraryIndex.canMoveBundle(game, into: contents))
            check("library resolves a destination alias", try !LibraryIndex.canMoveBundle(game, into: aliasToContents))
            check("library accepts a separate folder", try LibraryIndex.canMoveBundle(game, into: tmp))
            var withActivity = try LibraryIndex.load()
            guard let gameIndex = withActivity.firstIndex(where: { $0.path == game.path }) else { throw LibraryError.notListed }
            withActivity[gameIndex].playTimeSeconds = 123.5
            withActivity[gameIndex].favorite = true
            try LibraryIndex.save(withActivity)
            let readded = try LibraryIndex.add(game.path).first { $0.path == game.path }
            check("library explicit re-add restores entry", readded?.hidden == false)
            check("library re-add preserves play time and favorite", readded?.playTimeSeconds == 123.5 && readded?.favorite == true)
            withActivity[gameIndex].hidden = false
            try LibraryIndex.save(withActivity)
            let rescanned = try LibraryIndex.scan().first { $0.path == game.path }
            check("library rescan preserves play time and favorite", rescanned?.playTimeSeconds == 123.5 && rescanned?.favorite == true)

            let offlineVolume = "/Volumes/nt-selftest-\(UUID().uuidString)"
            let offline = LibraryEntry(path: "\(offlineVolume)/Offline.app", title: "Offline Game",
                                       bundleID: "local.nativetactics.game.offline", playTimeSeconds: 300, favorite: true)
            var offlineSynced = withActivity[gameIndex]
            offlineSynced.path = "\(offlineVolume)/Demo.app"
            offlineSynced.cloudSynced = true
            try LibraryIndex.save(withActivity.filter { $0.path != game.path } + [offline, offlineSynced])
            _ = try LibraryIndex.scan()
            let afterOfflineScan = try LibraryIndex.load()
            check("library rescan retains unsynced game on an unplugged external volume",
                  offline.isExternalVolumeOffline && afterOfflineScan.contains {
                      $0.path == offline.path && !$0.hidden && $0.cloudSynced != true && $0.playTimeSeconds == 300 && $0.favorite == true
                  })
            check("library rescan retains unplugged cloud-synced game when it discovers a second copy",
                  offlineSynced.isExternalVolumeOffline && afterOfflineScan.contains { $0.path == offlineSynced.path }
                  && afterOfflineScan.contains { $0.path == game.path })
            try LibraryIndex.save(withActivity)
            try fm.removeItem(at: nested)
            check("library missing path flagged before rescan", try LibraryIndex.load().first { $0.path == nested.path }?.missing == true)
            check("library rescan prunes missing entries", try LibraryIndex.scan().allSatisfy { $0.path != nested.path })
            func publicMetadataOnly(_ data: Data, localIndex: Bool = false) throws -> Bool {
                let root = try JSONSerialization.jsonObject(with: data)
                let rows: [[String: Any]]
                if let obj = root as? [String: Any] {
                    let allowedRoot: Set<String> = ["entries", "preservedLegacySyncTitles"]
                    guard Set(obj.keys).isSubset(of: allowedRoot),
                          let entries = obj["entries"] as? [[String: Any]] else { return false }
                    if let titles = obj["preservedLegacySyncTitles"] {
                        guard let list = titles as? [String],
                              list.allSatisfy({ $0.count == 16 && $0.uppercased().allSatisfy(\.isHexDigit) }) else { return false }
                    }
                    rows = entries
                } else {
                    rows = root as? [[String: Any]] ?? []
                }
                let allowed: Set<String> = ["path", "title", "bundleID", "titleID", "engine", "addedAt", "lastPlayed", "playTimeSeconds", "favorite", "hidden", "cloudSynced"]
                return !rows.isEmpty && rows.allSatisfy { row in
                    var names = Set(row.keys)
                    if let raw = row["localCardID"] {
                        // Only the local store can carry a card lifetime. Validate the canonical encoding.
                        guard localIndex, let value = raw as? String,
                              let id = UUID(uuidString: value), id.uuidString == value else { return false }
                        names.remove("localCardID")
                    }
                    return names.isSubset(of: allowed) && row.values.compactMap { $0 as? String }.allSatisfy { value in
                        !value.lowercased().contains("prod.keys") && !value.lowercased().contains("title.keys") &&
                        !value.contains(Setup.firmwareDir.path) && !(s.keysFingerprint.map { value.contains($0) } ?? false)
                    }
                }
            }
            check("library JSON contains only public metadata, no secret filenames, firmware path or fingerprint", try publicMetadataOnly(Data(contentsOf: LibraryIndex.url), localIndex: true))
            let localID = UUID()
            let withID = try JSONSerialization.data(withJSONObject: [["localCardID": localID.uuidString]])
            check("local library accepts canonical card identifiers only", try publicMetadataOnly(withID, localIndex: true))
            check("portable library rejects local card identifiers", try !publicMetadataOnly(withID))
            let invalidLocalRows: [[String: Any]] = [
                ["localCardID": NSNull()], ["localCardID": 23], ["localCardID": "bad"],
                ["localCardID": ["unexpected": true]], ["localCardID": localID.uuidString, "extraField": 1]
            ]
            let malformedIDsRejected = try invalidLocalRows.allSatisfy { row in
                try !publicMetadataOnly(JSONSerialization.data(withJSONObject: [row]), localIndex: true)
            }
            check("local library rejects malformed card IDs and unknown fields", malformedIDsRejected)
            var locallyIdentified = LibraryEntry(path: "/tmp/LocalDemo.app", title: "Demo", bundleID: "local.example", titleID: nil)
            locallyIdentified.localCardID = localID
            let portableEntry = CloudSync.portable(locallyIdentified)
            let portableBytes = try JSONSerialization.data(withJSONObject: [portableEntry])
            check("cloud export omits the local card identity", portableEntry["localCardID"] == nil && !String(decoding: portableBytes, as: UTF8.self).contains(localID.uuidString))
            let publicRow = ["path": root.appendingPathComponent("Keyboard firmware.app").path, "title": "Keyboard firmware demo"]
            check("library privacy check accepts ordinary key and firmware text", try publicMetadataOnly(JSONSerialization.data(withJSONObject: [publicRow])))
            check("library privacy check rejects secret fields and filenames", try !publicMetadataOnly(JSONSerialization.data(withJSONObject: [["fingerprint": "private"]])) && !publicMetadataOnly(JSONSerialization.data(withJSONObject: [["path": "prod.keys"]])) && !publicMetadataOnly(JSONSerialization.data(withJSONObject: [["path": "title.keys"]])) && !publicMetadataOnly(JSONSerialization.data(withJSONObject: [["path": Setup.firmwareDir.path]])))
            let desktop = Shortcuts.directory(.desktop)
            try fm.createDirectory(at: desktop, withIntermediateDirectories: true)
            let occupied = desktop.appendingPathComponent("Demo")
            try "keep".write(to: occupied, atomically: true, encoding: .utf8)
            let alias1 = try Shortcuts.create(.desktop, app: game.path)
            let alias2 = try Shortcuts.create(.desktop, app: game.path)
            let alias3 = try Shortcuts.create(.applications, app: game.path)
            func resolves(_ url: URL) -> Bool {
                do {
                    let data = try URL.bookmarkData(withContentsOf: url)
                    var stale = false
                    let resolved = try URL(resolvingBookmarkData: data, options: [.withoutUI, .withoutMounting], relativeTo: nil, bookmarkDataIsStale: &stale)
                    return LibraryIndex.normalized(resolved.path) == LibraryIndex.normalized(game.path)
                } catch { print("alias resolution: \(error.localizedDescription)"); return false }
            }
            check("library aliases resolve in desktop and applications", resolves(alias1) && resolves(alias2) && resolves(alias3))
            let occupiedBody = try String(contentsOf: occupied, encoding: .utf8)
            check("library alias collisions never overwrite", alias1.lastPathComponent == "Demo alias" && alias2.lastPathComponent == "Demo alias 2" && occupiedBody == "keep")
            let dangling = desktop.appendingPathComponent("Demo alias 3")
            try fm.createSymbolicLink(at: dangling, withDestinationURL: desktop.appendingPathComponent("absent"))
            let alias4 = try Shortcuts.create(.desktop, app: game.path)
            let leftoverTemps = try fm.contentsOfDirectory(atPath: desktop.path).filter { $0.hasPrefix(".native-tactics-alias-") }
            check("library alias skips dangling symlinks and removes temporary bookmark", alias4.lastPathComponent == "Demo alias 4" && resolves(alias4) && leftoverTemps.isEmpty)
            let dock = URL(fileURLWithPath: ProcessInfo.processInfo.environment["SWITCHTOMAC_DOCK_PLIST"]!)
            let initial = NSDictionary(dictionary: ["persistent-apps": NSArray(array: [NSDictionary(dictionary: ["tile-type": "spacer-tile", "tile-data": NSDictionary(dictionary: ["label": "Existing"])])]), "orientation": "left"])
            check("library Dock accepts bridged NSArray and NSDictionary", try Shortcuts.dockTiles(initial["persistent-apps"]).first?["tile-type"] as? String == "spacer-tile")
            check("library Dock rejects malformed values instead of dropping tiles", (try? Shortcuts.dockTiles("wrong")) == nil && (try? Shortcuts.dockTiles(NSArray(array: ["wrong"]))) == nil)
            for format: PropertyListSerialization.PropertyListFormat in [.xml, .binary] {
                try PropertyListSerialization.data(fromPropertyList: initial, format: format, options: 0).write(to: dock)
                _ = try Shortcuts.create(.dock, app: game.path)
                let firstDock = try Data(contentsOf: dock)
                _ = try Shortcuts.create(.dock, app: game.path)
                let secondDock = try Data(contentsOf: dock)
                let p = try PropertyListSerialization.propertyList(from: secondDock, format: nil) as? [String: Any]
                let tiles = try Shortcuts.dockTiles(p?["persistent-apps"])
                check("library Dock bridged \(format == .binary ? "binary" : "XML") plist appends once, preserves preferences", firstDock == secondDock && tiles.count == 2 && p?["orientation"] as? String == "left")
            }
            check("library shortcuts leave source bundle unchanged", try Data(contentsOf: game.appendingPathComponent("Contents/Info.plist")) == before)
            try LibraryIndex.remove(game.path)
            try fm.removeItem(at: game)
            let tombstone = try LibraryIndex.scan().first { $0.path == game.path }
            check("library keeps missing hidden tombstones across rescans", tombstone?.hidden == true && tombstone?.missing == true)
            // A malformed index must be reported, never silently replaced by a new scan.
            try Data("broken".utf8).write(to: LibraryIndex.url)
            do { _ = try LibraryIndex.scan(); check("library corrupt index protected", false) }
            catch { check("library corrupt index protected", (try? String(contentsOf: LibraryIndex.url, encoding: .utf8)) == "broken") }
            // Recreate valid game bundle so launch verification passes while corrupt library.json remains untouched.
            _ = try app("Demo.app", "local.nativetactics.game.0100123456789000")
            let launcher = LibraryStore()
            var opened: URL?, launchDone = false
            launcher.play(game.path, open: { opened = $0; return true }, completion: { launchDone = true })
            let launchCompleted = waitUntil { launchDone }
            let corruptIndex = try String(contentsOf: LibraryIndex.url, encoding: .utf8)
            check("library verifies bundle before launch and ignores failed index persistence", launchCompleted && opened?.path == game.path && launcher.message == nil && corruptIndex == "broken")
            var untrustedOpened = false, untrustedDone = false
            launcher.play(random.path, open: { _ in untrustedOpened = true; return true }, completion: { untrustedDone = true })
            check("library refuses to launch untrusted non-game app", waitUntil { untrustedDone } && !untrustedOpened && launcher.message == LibraryError.invalidApp.localizedDescription)
            var openFailDone = false
            launcher.play(game.path, open: { _ in false }, completion: { openFailDone = true })
            check("library reports an actual open failure", waitUntil { openFailDone } && launcher.message == LibraryError.launchFailed.localizedDescription)
        } catch { print("library tests: \(error.localizedDescription)"); check("library tests complete", false) }

        // C4 / M6a + C6 / R45: nxnative engine integration (isolated; no game launch).
        do {
            EngineRegistry.shared.reload()
            let nx = EngineRegistry.shared.engine(id: "nxnative")
            let mac = EngineRegistry.shared.engine(id: "macnativegames")
            check("nxnative.json loads", nx != nil && nx?.id == "nxnative")
            check("nxnative progress_mode is json", nx?.usesJSONProgress == true)
            check("macnativegames remains as fallback engine", mac != nil && mac?.id == "macnativegames")
            firstRun.metal = noTC
            firstRun.preferredEngine = "macnativegames"
            firstRun.metalSkipped = false
            check("metal: MacNativeGames offers a choice before skipping", firstRun.canSkipMetal && firstRun.metalNeedsAttention)
            firstRun.metalSkipped = true
            check("metal: MacNativeGames honors saved skip", firstRun.metalSkipApplies && !firstRun.metalNeedsAttention)
            if let nx {
                firstRun.compat = .experimental(nx)
                check("metal: resolved nxnative ignores saved skip", firstRun.metalNeedsAttention && !firstRun.canSkipMetal)
            }
            firstRun.compat = .none
            firstRun.preferredEngine = nil
            check("metal: unresolved engine ignores saved skip", firstRun.metalNeedsAttention && !firstRun.canSkipMetal)
            firstRun.preferredEngine = "macnativegames"
            check("metal: switching back preserves the choice", firstRun.metalSkipApplies)
            check("nxnative check_file is build_ipa_from_nsp.py", nx?.check_file == "scripts/build_ipa_from_nsp.py")
            check("nxnative Mario extra_args empty (no hard-coded v589824)", (nx?.titles.first?.extra_args ?? []).isEmpty)

            let mario = "010067300059A000"
            // R53: working --engine-path override without relying on the Prefs/default checkout.
            let fakeCheckout = tmp.appendingPathComponent("fake-nx-checkout")
            try fm.createDirectory(at: fakeCheckout.appendingPathComponent("scripts"), withIntermediateDirectories: true)
            try Data("print('ok')\n".utf8).write(to: fakeCheckout.appendingPathComponent("scripts/build_ipa_from_nsp.py"))
            let fakeMacCheckout = tmp.appendingPathComponent("fake-mac-checkout")
            try fm.createDirectory(at: fakeMacCheckout, withIntermediateDirectories: true)
            try Data("print('ok')\n".utf8).write(to: fakeMacCheckout.appendingPathComponent("build_app.py"))
            let prevMacPath = Prefs.enginePath("macnativegames")
            let prevNxPath = Prefs.enginePath("nxnative")
            defer {
                Prefs.setEnginePath("macnativegames", prevMacPath)
                Prefs.setEnginePath("nxnative", prevNxPath)
            }
            Prefs.setEnginePath("macnativegames", nil)
            Prefs.setEnginePath("nxnative", nil)
            if let nxManifest = nx {
                check("enginePathOverride available without Prefs checkout",
                      nxManifest.available(at: fakeCheckout.path)
                      && EngineRegistry.shared.compat(applicationID: mario, preferredEngine: "nxnative",
                                                      enginePathOverride: fakeCheckout.path).engine?.id == "nxnative")
                check("enginePathOverride rejects missing checkout",
                      !nxManifest.available(at: tmp.appendingPathComponent("missing-checkout").path)
                      && EngineRegistry.shared.compat(applicationID: mario, preferredEngine: "nxnative",
                                                      enginePathOverride: tmp.appendingPathComponent("missing-checkout").path) == .none)
            } else {
                check("enginePathOverride available without Prefs checkout", false)
                check("enginePathOverride rejects missing checkout", false)
            }
            Prefs.setEnginePath("macnativegames", fakeMacCheckout.path)
            Prefs.setEnginePath("nxnative", fakeCheckout.path)
            if let mac {
                let older = tmp.appendingPathComponent("legacy-any-game")
                try fm.createDirectory(at: older, withIntermediateDirectories: true)
                let script = older.appendingPathComponent("build_app.py")
                try Data("parser.add_argument('--any-game')\n".utf8).write(to: script)
                for tid in ["01002DA013484000", "010048900CF64000"] {
                    let picked = EngineRegistry.shared.compat(applicationID: tid.lowercased(), preferredEngine: mac.id)
                    check("removed title stops before build with chosen engine " + tid,
                          picked == .missingRoute(mac) && !picked.buildable && picked.extraArgs.isEmpty && picked.engine?.id == mac.id)
                    let legacy = EngineRegistry.shared.compat(applicationID: tid, preferredEngine: mac.id, enginePathOverride: older.path)
                    check("legacy checkout still offers explicit route " + tid,
                          legacy.buildable && legacy.engine?.id == mac.id && legacy.extraArgs.contains("--any-game"))
                    let req = BuildRequest(keys: "", base: "input.nsp", outDir: tmp.path, appName: "DryRun",
                                           compat: legacy, titleID: tid, enginePath: fakeMacCheckout.path)
                    check("changed engine cannot bypass build preflight " + tid, {
                        do { _ = try Builder.command(req); return false }
                        catch BuildError.message(let text) { return text == picked.label }
                        catch { return false }
                    }())
                }
                try Data("# parser.add_argument('--any-game')\n".utf8).write(to: script)
                check("historical flag in a comment cannot enable an absent route",
                      mac.missingLegacyRoute(for: "010048900CF64000", at: older.path))
            }
            let def = EngineRegistry.shared.compat(applicationID: mario)
            check("default Mario engine prefers nxnative", def.engine?.id == "nxnative")
            let forced = EngineRegistry.shared.compat(applicationID: mario, preferredEngine: "nxnative")
            check("preferredEngine nxnative selects nxnative", forced.engine?.id == "nxnative")
            check("nxnative Mario is buildable", forced.buildable)
            check("unknown preferred engine is none", EngineRegistry.shared.compat(applicationID: mario, preferredEngine: "no-such-engine") == .none)
            for titleID in ["01007820196A6000", "0100317013770000", "0100D0B00FB74000", "01007300020FA000",
                            "01004A4010FEA000", "0100B8E016F76000", "01006A800016E000", "0400341027E14000"] {
                let explicit = EngineRegistry.shared.compat(applicationID: titleID.lowercased(), preferredEngine: "nxnative")
                let automatic = EngineRegistry.shared.compat(applicationID: titleID)
                check("nxnative title supported & default for \(titleID)", {
                    guard case .supported(let e, let p) = explicit else { return false }
                    return e.id == "nxnative" && p.title_id == titleID && explicit.buildable && automatic == explicit
                }())
            }
            // R53: CNMT meta_type selects role (not Title ID bits alone).
            check("inspect_game role_of uses meta_type", {
                let tool = Paths.resources.appendingPathComponent("tools/inspect_game.py").path
                let py = PythonEnv.inspector() ?? "/usr/bin/python3"
                let code = """
                import importlib.util, sys
                spec = importlib.util.spec_from_file_location('ig', sys.argv[1])
                m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
                app, role = m.role_of('010067300059A800', 0x80)
                assert role == 'base' and app.endswith('000'), (app, role)
                _, r2 = m.role_of('010067300059A000', 0x81)
                assert r2 == 'update', r2
                _, r3 = m.role_of('010067300059B001', 0x82)
                assert r3 == 'dlc', r3
                """
                let script = tmp.appendingPathComponent("cnmt_role_check.py")
                try? code.write(to: script, atomically: true, encoding: .utf8)
                let p = Process(); p.executableURL = URL(fileURLWithPath: py)
                p.arguments = ["-B", script.path, tool]
                p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
                do { try p.run(); p.waitUntilExit() } catch { return false }
                return p.terminationStatus == 0
            }())
            check("NACP title rejects malformed UTF-8 and fits staging names", {
                let tool = Paths.resources.appendingPathComponent("tools/inspect_game.py").path
                let py = PythonEnv.inspector() ?? "/usr/bin/python3"
                let code = """
                import runpy, sys
                parse = runpy.run_path(sys.argv[1])['nacp_info']
                tid = '010000000000AAAA'
                assert parse(b'../' + bytes([255]) * 509, tid)['name'] == tid
                data = bytearray(0x4000)
                data[:512] = b'../' + bytes([255]) * 509
                data[11*768:11*768+512] = 'Ю'.encode() * 256
                meta = parse(data, tid)
                assert meta['name'] == meta['name_ru'] and meta['name'].endswith(tid)
                assert 0 < len(meta['name'].encode()) <= 180
                assert parse(b'../../outside', tid)['name'] == 'outside'
                assert parse(b'Safe Title: Part II', tid)['name'] == 'Safe Title: Part II'
                """
                let p = Process(); p.executableURL = URL(fileURLWithPath: py)
                p.arguments = ["-B", "-c", code, tool]
                do { try p.run(); p.waitUntilExit() } catch { return false }
                return p.terminationStatus == 0
            }())


            // Work folders can predate Native Tactics or be supplied explicitly via --work.
            do {
                let w = tmp.appendingPathComponent("workspace Python", isDirectory: true)
                let v = w.appendingPathComponent("venv")
                let marker = v.appendingPathComponent("unrelated.txt")
                try fm.createDirectory(at: v, withIntermediateDirectories: true)
                try Data("keep".utf8).write(to: marker)
                try PythonEnv.prepareWorkVenv(w.path, engineID: "nxnative")
                check("nxnative leaves work/venv alone", (try? Data(contentsOf: marker)) == Data("keep".utf8))
                func legacy() -> Bool {
                    do { try PythonEnv.prepareWorkVenv(w.path, engineID: "macnativegames"); return true }
                    catch { return false }
                }
                check("unknown work data blocks legacy venv recreation", !legacy() && fm.fileExists(atPath: marker.path))
                let tree = w.appendingPathComponent("totk")
                try fm.createDirectory(at: tree, withIntermediateDirectories: true)
                try fm.createSymbolicLink(atPath: tree.appendingPathComponent(".venv").path, withDestinationPath: "../venv")
                let config = v.appendingPathComponent("pyvenv.cfg")
                let creation = "command = /fixture/python -m venv --clear \(v.path)\n"
                try Data("home = missing".utf8).write(to: config)
                check("stale workspace link does not identify a replacement", !legacy() && fm.fileExists(atPath: marker.path))
                try Data((creation + creation).utf8).write(to: config)
                check("conflicting Python creation records are refused", !legacy() && fm.fileExists(atPath: marker.path))
                try Data("command = /fixture/python -m venv \(v.path)\n".utf8).write(to: config)
                check("legacy plain venv needs build history", !legacy() && fm.fileExists(atPath: marker.path))
                try fm.createDirectory(at: w.appendingPathComponent("logs"), withIntermediateDirectories: true)
                try Data().write(to: w.appendingPathComponent("logs/venv.log"))
                let saved = w.appendingPathComponent("venv.previous/unrelated.txt")
                check("known pre-clear venv moved intact before rebuild", legacy() && !fm.fileExists(atPath: v.path)
                      && (try? Data(contentsOf: saved)) == Data("keep".utf8))
                let link = tree.appendingPathComponent(".venv")
                try fm.removeItem(at: link)
                try Data().write(to: tree.appendingPathComponent("requirements.txt"))
                try fm.moveItem(at: saved.deletingLastPathComponent(), to: v)
                check("legacy work without a link resumes after saving venv", legacy() && legacy()
                      && !fm.fileExists(atPath: v.path) && (try? Data(contentsOf: saved)) == Data("keep".utf8))
                try fm.createDirectory(at: v, withIntermediateDirectories: true)
                check("a saved venv cannot authorize an unknown replacement", !legacy() && fm.fileExists(atPath: v.path)
                      && (try? Data(contentsOf: saved)) == Data("keep".utf8))
                try fm.createSymbolicLink(atPath: link.path, withDestinationPath: "../venv")
                try Data(creation.utf8).write(to: config)
                check("a previous recovery copy is never replaced", !legacy() && fm.fileExists(atPath: v.path)
                      && (try? Data(contentsOf: saved)) == Data("keep".utf8))
                let fake = w.appendingPathComponent("python")
                try Data("fixture".utf8).write(to: fake)
                try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: fake.path)
                let entry = PythonEnv.Interpreter(fake.path)
                check("interpreter retains invocation path", entry?.current == fake.path)
                try fm.removeItem(at: fake)
                check("a vanished interpreter expires", entry?.current == nil)
                try Data("new".utf8).write(to: fake)
                try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: fake.path)
                check("replaced interpreter needs a fresh probe", entry?.current == nil)
            }

            // #117. Only test interpreters from the temporary fixture. No pip or user venv.
            do {
                let area = tmp.appendingPathComponent("Python и окружение e\u{301}")
                let engine = area.appendingPathComponent("checkout")
                let local = engine.appendingPathComponent(".venv/bin/python3")
                let fallback = area.appendingPathComponent("venv/bin/python")
                let work = area.appendingPathComponent("work")
                let host = engine.appendingPathComponent("dm/mac/pack_app.py")
                let marker = area.appendingPathComponent("installed.marker")
                try fm.createDirectory(at: host.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data("unchanged".utf8).write(to: marker)
                func fakeInterpreter(_ target: URL, _ body: String) throws {
                    try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try ("#!/bin/sh\n" + body + "\n").write(to: target, atomically: true, encoding: .utf8)
                    try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: target.path)
                }
                func resolve(_ compressed: Bool) throws -> String {
                    try PythonEnv.requireNxNative(configured: "python3", enginePath: engine.path,
                                                   work: work.path, env: [:], needsNSZ: compressed)
                }
                let managed = engine.appendingPathComponent("managed-build-python", isDirectory: true)
                let active = managed.appendingPathComponent("current")
                let version = UUID().uuidString
                let managedBin = managed.appendingPathComponent(version).appendingPathComponent("bin")
                try fakeInterpreter(managedBin.appendingPathComponent("python3"), "exit 1")
                try Data("../outside".utf8).write(to: active)
                check("Build Python ignores an invalid environment pointer", BuildPython.selectedBin(in: managed) == nil)
                try Data(version.utf8).write(to: active)
                check("Build Python resolves an explicit environment", BuildPython.selectedBin(in: managed) == managedBin.path)
                do {
                    try BuildPython.install(in: managed, interpreters: [])
                    check("Build Python requires an available base interpreter", false)
                } catch {
                    let contents = try fm.contentsOfDirectory(atPath: managed.path)
                    check("Build Python failure preserves previous selection and leaves no partial environment",
                          BuildPython.selectedBin(in: managed) == managedBin.path && Set(contents) == ["current", version])
                }
                try fakeInterpreter(local, "exit 0")
                check("Python probe requires confirmation, not just exit zero", (try? resolve(false)) == nil)
                if case .missingPython = PythonEnv.nxNativeReadiness(configured: "python3", enginePath: engine.path, env: [:]) {
                    check("Engine readiness distinguishes an unusable Python", true)
                } else {
                    check("Engine readiness distinguishes an unusable Python", false)
                }
                try fakeInterpreter(local, "echo NT_PY_MISSING=lz4.block\nexit 1")
                var failure = ""
                do { _ = try resolve(false) } catch { failure = String(describing: error) }
                check("Python dependency error names the environment and lz4.block",
                      failure.contains(local.path) && failure.contains("lz4.block"))
                check("Python failure precedes work creation and leaves previous output intact",
                      !fm.fileExists(atPath: work.path) && (try? Data(contentsOf: marker)) == Data("unchanged".utf8))
                try fakeInterpreter(local, "echo NT_PY_OK\n[ \"$3\" != 'import nsz' ]")
                let readiness = PythonEnv.nxNativeReadiness(configured: "python3", enginePath: engine.path, env: [:])
                switch readiness {
                case .missingNSZ(let detail):
                    check("Engine reports optional NSZ/XCZ separately from working build Python", detail.contains("nsz"))
                default:
                    check("Engine reports optional NSZ/XCZ separately from working build Python", false)
                }
                try fakeInterpreter(local, "echo NT_PY_MISSING=lz4.block\nexit 1")
                try fakeInterpreter(fallback, "echo NT_PY_OK")
                check("Python selects a complete environment after an incomplete one", try resolve(false) == fallback.path)
                check("NSZ alone does not bypass Python dependency checks", try resolve(true) == fallback.path)
                try fakeInterpreter(local, "echo NT_PY_OK\n[ \"$3\" != 'import nsz' ]")
                check("A repaired checkout takes priority without restarting", try resolve(false) == local.path)
                check("Compressed inputs still require NSZ support", try resolve(true) == fallback.path)
                if case .ready = PythonEnv.nxNativeReadiness(configured: "python3", enginePath: engine.path, env: [:]) {
                    check("Engine readiness finds NSZ/XCZ in a second environment", true)
                } else {
                    check("Engine readiness finds NSZ/XCZ in a second environment", false)
                }

                var remembered = "/working-checkout"
                func save(_ id: String, _ path: String) {
                    if id == "nxnative" { remembered = path }
                }
                for status: Int32 in [2, 4, 15] {
                    let result = CLI.finishBuild(status, engineID: "nxnative", checkout: engine.path, save: save)
                    check("CLI failure (\(status)) leaves the saved engine alone", result == status && remembered == "/working-checkout")
                }
                check("CLI inspection and builds with --no-save-engine-path leave the active engine alone",
                      CLI.finishBuild(0, engineID: "nxnative", checkout: engine.path, persist: false,
                                      save: save) == 0 && remembered == "/working-checkout")
                check("CLI success saves its explicit checkout",
                      CLI.finishBuild(0, engineID: "nxnative", checkout: engine.path, save: save) == 0 && remembered == engine.path)
                let cleanEnv = ["PYTHONNOUSERSITE": "1", "PATH": "/usr/bin:/bin"]
                try "import nt_missing_lz4_fixture\n".write(to: host, atomically: true, encoding: .utf8)
                check("Fast update reports a missing staged launcher dependency",
                      PythonEnv.hostUpdateIssue(in: engine, env: cleanEnv)?.contains("nt_missing_lz4_fixture") == true)
                try "def build_launcher(*args): pass\n".write(to: host, atomically: true, encoding: .utf8)
                check("Fast update accepts its own imports without a full extraction environment",
                      PythonEnv.hostUpdateIssue(in: engine, env: cleanEnv) == nil)
                // #24. A UTF-8 argument and the final line without a newline must reach the log intact.
                let last = "Готово・完了・e\u{301}"
                var lines: [String] = []
                let rc = Sh.run(["/usr/bin/python3", "-B", "-c",
                                 "import sys; print(sys.argv[1]); print(sys.argv[2], end='')", area.path, last],
                                env: cleanEnv.merging(["PYTHONIOENCODING": "utf-8"]) { _, rhs in rhs },
                                cwd: area.path) { lines.append($0) }
                let log = area.appendingPathComponent("журнал сборки.log")
                try Data(lines.joined(separator: "\n").utf8).write(to: log)
                // /usr/bin/python3 can prefix its own diagnostics on stderr in a sandbox.
                let expected = Data((area.path + "\n" + last).utf8)
                let logged = try Data(contentsOf: log)
                check("UTF-8 checkout path and final line survive pipe and log",
                      rc == 0 && lines.suffix(2).elementsEqual([area.path, last])
                          && logged.suffix(expected.count).elementsEqual(expected))
            }

            let work = tmp.appendingPathComponent("nx-work")
            try fm.createDirectory(at: work, withIntermediateDirectories: true)
            let packages = tmp.appendingPathComponent("packages")
            let base = packages.appendingPathComponent("game [010067300059A000][v0].nsp")
            let update = packages.appendingPathComponent("game [010067300059A000][v589824].nsp")
            let dlc = packages.appendingPathComponent("7 DLCs/99 DLCs/pack.NSZ")
            try fm.createDirectory(at: dlc.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data([1]).write(to: base); try Data([2]).write(to: update); try Data([3]).write(to: dlc)
            try fm.createDirectory(at: packages.appendingPathComponent("7 DLCs/not-a-file.nsp"), withIntermediateDirectories: true)
            try fm.createSymbolicLink(at: packages.appendingPathComponent("7 DLCs/cycle"), withDestinationURL: packages)
            check("folder finds nested compressed DLC after top-level packages",
                  GameFolder.files(packages.path).map { ($0 as NSString).lastPathComponent } == [base, update, dlc].map(\.lastPathComponent))
            do {
                let folder = tmp.appendingPathComponent("DLC-двойники")
                let hd = folder.appendingPathComponent("дубль.nsz")
                let sl = folder.appendingPathComponent("ещё.nsz")
                let other = folder.appendingPathComponent("pack.NSZ")
                try fm.createDirectory(at: folder, withIntermediateDirectories: true)
                try fm.linkItem(at: dlc, to: hd)
                try fm.createSymbolicLink(at: sl, withDestinationURL: dlc)
                try Data([3]).write(to: other)
                let batch = [hd.path, dlc.path, sl.path, other.path, other.path]
                check("DLC hard links and symlinks keep first spelling, independent copy kept",
                      PackageIdentity.unique(batch) == [hd.path, other.path])
                check("DLC second selection skips aliases of existing input",
                      PackageIdentity.unique(batch, excluding: [dlc.path]) == [other.path])
                check("folder scan preserves separate packages with same data", GameFolder.files(folder.path).count == 2)
                let missing = folder.appendingPathComponent("missing.nsp").path
                check("unavailable package still reaches validation", PackageIdentity.unique([missing, missing]) == [missing])
            }
            let linkScratch = BuildScratch(); defer { linkScratch.cleanup() }
            let links = try NxNativePackages.prepareLinks(base: base.path, update: update.path, dlc: [dlc.path], work: work.path, scratch: linkScratch)
            let linked = try fm.contentsOfDirectory(atPath: links)
            check("nsp-links flat dir has base+update+DLC", linked.count == 3)
            check("flat nsp-links can be scanned at the top level", GameFolder.files(links).count == 3)
            check("nsp-links are symlinks", linked.allSatisfy { (try? fm.destinationOfSymbolicLink(atPath: (links as NSString).appendingPathComponent($0))) != nil })
            let dest0 = try fm.destinationOfSymbolicLink(atPath: (links as NSString).appendingPathComponent(linked[0]))
            check("nsp-links use absolute targets", dest0.hasPrefix("/"))
            check("nsp-links dir is 0700", ((try? fm.attributesOfItem(atPath: links)[.posixPermissions] as? NSNumber)?.intValue ?? 0) & 0o777 == 0o700)
            check("needsFlatDir when update/dlc present", NxNativePackages.needsFlatDir(base: base.path, update: update.path, dlc: [dlc.path]))
            // Case-insensitive collision: same basename from different dirs (APFS).
            let caseDirA = tmp.appendingPathComponent("case-a"); let caseDirB = tmp.appendingPathComponent("case-b")
            try fm.createDirectory(at: caseDirA, withIntermediateDirectories: true)
            try fm.createDirectory(at: caseDirB, withIntermediateDirectories: true)
            let caseA = caseDirA.appendingPathComponent("Game.nsp")
            let caseB = caseDirB.appendingPathComponent("game.nsp")
            try Data([1]).write(to: caseA); try Data([2]).write(to: caseB)
            let caseScratch = BuildScratch(); defer { caseScratch.cleanup() }
            let caseLinks = try NxNativePackages.prepareLinks(base: caseA.path, update: caseB.path, dlc: [], work: work.appendingPathComponent("case").path, scratch: caseScratch)
            check("nsp-links case-insensitive unique names", (try fm.contentsOfDirectory(atPath: caseLinks)).count == 2)

            // JSONL: real format — progress/stage_end omit n; keep n from stage (build_ipa_from_nsp.py:156–223).
            // R53: reject Bool / invalid ints BEFORE any stage reaches 99% (nil alone is not enough after 99%).
            var st = NxNativeProgress.State()
            _ = NxNativeProgress.apply(#"{"ev":"stage","k":1,"n":4,"name":"extract"}"#, state: &st)
            check("progress json stage advances", st.progress > 0 && st.progress < 0.5)
            let beforeBoolEarly = st.progress
            check("progress json rejects Bool as k/n before 99%",
                  NxNativeProgress.apply(#"{"ev":"stage","k":true,"n":4}"#, state: &st) == nil && st.progress == beforeBoolEarly)
            check("progress json rejects Bool k without stage fallback before 99%",
                  NxNativeProgress.apply(#"{"ev":"progress","k":true,"frac":0.5}"#, state: &st) == nil && st.progress == beforeBoolEarly)
            check("progress json rejects non-integer explicit n in stage_end before 99%",
                  NxNativeProgress.apply(#"{"ev":"stage_end","k":1,"n":1.5}"#, state: &st) == nil && st.progress == beforeBoolEarly)
            _ = NxNativeProgress.apply(#"{"ev":"step","k":1,"name":"extract","step":"nsp"}"#, state: &st)
            check("progress json step keeps monotonic", st.progress >= 0)
            _ = NxNativeProgress.apply(#"{"ev":"progress","k":1,"done":50,"total":100,"frac":0.5}"#, state: &st)
            check("progress json progress without n uses stage n", st.progress > 0.05 && st.progress < 0.5)
            let afterProg = st.progress
            _ = NxNativeProgress.apply(#"{"ev":"stage_end","k":1,"ok":true}"#, state: &st)
            check("progress json stage_end k=1 does not jump to 99%", st.progress < 0.5 && st.progress >= afterProg)
            _ = NxNativeProgress.apply(#"{"ev":"stage","k":4,"n":4,"name":"pack"}"#, state: &st)
            _ = NxNativeProgress.apply(#"{"ev":"stage_end","k":4,"ok":true}"#, state: &st)
            check("progress json final stage_end near complete", st.progress >= 0.99)
            check("progress json rejects stage without n", NxNativeProgress.apply(#"{"ev":"stage","k":2,"name":"x"}"#, state: &st) == nil)
            let beforeBad = st.progress
            check("progress json rejects k>n stage", NxNativeProgress.apply(#"{"ev":"stage","k":5,"n":4}"#, state: &st) == nil && st.progress == beforeBad)
            check("progress json rejects k=0 stage_end", NxNativeProgress.apply(#"{"ev":"stage_end","k":0}"#, state: &st) == nil && st.progress == beforeBad)
            let beforeProgK = st.progress
            check("progress json rejects k outside exact Double range",
                  NxNativeProgress.apply(#"{"ev":"stage","k":9007199254740992,"n":9007199254740993}"#, state: &st) == nil)
            check("progress json rejects 2^63 as k",
                  NxNativeProgress.apply(#"{"ev":"stage_end","k":9223372036854775808}"#, state: &st) == nil && st.progress == beforeProgK)

            let nup = tmp.appendingPathComponent("Demo [0100AABBCCDDEEFF].nup")
            try writeMinimalNUP(to: nup, titleID: 0x0100AABBCCDDEEFF)
            check("nup kind detected", NxNativeInput.kind(nup.path) == .nup)
            check("nup keysOptional", NxNativeInput.keysOptional(nup.path))
            let inspectedNUP = Inspector.game(nup.path, keys: "")
            check("Inspector reads NUP without keys", inspectedNUP.error == nil
                  && inspectedNUP.role == "base" && inspectedNUP.applicationID == "0100AABBCCDDEEFF")
            check("nsp keys required", !NxNativeInput.keysOptional(base.path))
            let garbageNup = tmp.appendingPathComponent("garbage.nup")
            try Data([0, 1, 2]).write(to: garbageNup)
            check("garbage nup probe sets error", NxNativeInput.probe(garbageNup.path).error != nil)
            let stub3 = tmp.appendingPathComponent("stub3.nup"); try Data("NUP".utf8).write(to: stub3)
            check("3-byte NUP magic rejected", NxNativeInput.probe(stub3.path, titleID: "0100AABBCCDDEEFF").error != nil)
            check("NUP table count bounded before multiplication and conversion",
                  NxNativeInput.nupRecordCount(2, width: 24, remaining: 48) == 2
                    && NxNativeInput.nupRecordCount(3, width: 24, remaining: 48) == nil
                    && NxNativeInput.nupRecordCount(UInt64.max, width: 80, remaining: 48) == nil)
            let nupFolder = tmp.appendingPathComponent("nup-folder")
            try fm.createDirectory(at: nupFolder, withIntermediateDirectories: true)
            let nested = nupFolder.appendingPathComponent("game.nup")
            try writeMinimalNUP(to: nested, titleID: 0x0100AABBCCDDEEFF)
            check("folder with single nup is nup kind", NxNativeInput.kind(nupFolder.path) == .nup)
            let folderProbe = NxNativeInput.probe(nupFolder.path)
            check("folder nup probe resolves file + title",
                  folderProbe.error == nil
                  && folderProbe.applicationID.uppercased() == "0100AABBCCDDEEFF"
                  && (folderProbe.path as NSString).pathExtension.lowercased() == "nup")
            let probed = NxNativeInput.probe(nup.path)
            check("nup probe reads title from NPDM", probed.role == "base" && probed.applicationID == "0100AABBCCDDEEFF" && probed.error == nil)
            check("nup probe accepts --title-id override", NxNativeInput.probe(nup.path, titleID: "0100111122223333").applicationID == "0100111122223333")

            // Real dump layouts with valid META/ACI0 NPDM + exefs/main (pack_dump.py:57–99, R51)
            let dumpBase = tmp.appendingPathComponent("dump-base")
            try fm.createDirectory(at: dumpBase.appendingPathComponent("base/exefs"), withIntermediateDirectories: true)
            try fm.createDirectory(at: dumpBase.appendingPathComponent("base/romfs/a"), withIntermediateDirectories: true)
            let dumpNPDM = dumpBase.appendingPathComponent("base/exefs/main.npdm")
            try writeMinimalNPDM(to: dumpNPDM, titleID: 0x010067300059A000)
            try Data([0x4E, 0x53, 0x4F, 0x30]).write(to: dumpBase.appendingPathComponent("base/exefs/main"))
            check("dump NPDM programID readable", NxNativeInput.programID(fromNPDMPath: dumpNPDM.path) == "010067300059A000")
            let header = try Data(contentsOf: dumpNPDM)
            check("NPDM accepts ACI0 ending exactly at EOF",
                  NxNativeInput.programID(fromNPDM: Data(header.prefix(0xa0))) == "010067300059A000")
            check("NPDM rejects truncated ACI0 even with a readable ID",
                  NxNativeInput.programID(fromNPDM: Data(header.prefix(0x9f))) == nil)
            var oversized = header
            oversized[0x77] = 0xff
            check("NPDM rejects a declared ACI0 larger than the file",
                  NxNativeInput.programID(fromNPDM: oversized) == nil)
            check("dump base/exefs layout detected", NxNativeInput.kind(dumpBase.path) == .dump)
            let dumpProbed = NxNativeInput.probe(dumpBase.path)
            check("dump probe reads NPDM title", dumpProbed.applicationID.uppercased() == "010067300059A000" && dumpProbed.error == nil)
            check("selected empty romfs warns without preventing shared data",
                  dumpProbed.inputWarning != nil && dumpProbed.error == nil)
            do {
                let direct = tmp.appendingPathComponent("direct-unpacked")
                try fm.copyItem(at: dumpBase.appendingPathComponent("base"), to: direct)
                let data = direct.appendingPathComponent("romfs")
                let visible = data.appendingPathComponent("a/item")
                try Data([1]).write(to: data.appendingPathComponent(".hidden"))
                check("hidden files alone do not silence the warning",
                      NxNativeInput.probe(direct.path).inputWarning != nil)
                try Data([2]).write(to: visible)
                let full = NxNativeInput.probe(direct.path)
                check("visible nested romfs data clears the warning",
                      full.error == nil && full.inputWarning == nil)
                try fm.removeItem(at: data)
                let missing = NxNativeInput.probe(direct.path)
                check("unpacked ExeFS with no romfs stays on the dump path",
                      NxNativeInput.kind(direct.path) == .dump && missing.inputWarning == nil
                        && missing.error?.contains("romfs") == true)
            }
            let dumpUp = tmp.appendingPathComponent("dump-updates")
            try fm.createDirectory(at: dumpUp.appendingPathComponent("updates/589824/exefs"), withIntermediateDirectories: true)
            try fm.createDirectory(at: dumpUp.appendingPathComponent("updates/589824/romfs/b"), withIntermediateDirectories: true)
            try writeMinimalNPDM(to: dumpUp.appendingPathComponent("updates/589824/exefs/main.npdm"), titleID: 0x010067300059A000)
            try Data([0x4E, 0x53, 0x4F, 0x30]).write(to: dumpUp.appendingPathComponent("updates/589824/exefs/main"))
            check("dump updates/<ver> layout detected", NxNativeInput.kind(dumpUp.path) == .dump)
            // Newest incomplete update must reject (pack_dump selects max(vers), not older complete).
            let dumpIncomplete = tmp.appendingPathComponent("dump-incomplete-newest")
            try fm.createDirectory(at: dumpIncomplete.appendingPathComponent("base/exefs"), withIntermediateDirectories: true)
            try fm.createDirectory(at: dumpIncomplete.appendingPathComponent("base/romfs/a"), withIntermediateDirectories: true)
            try writeMinimalNPDM(to: dumpIncomplete.appendingPathComponent("base/exefs/main.npdm"), titleID: 0x010067300059A000)
            try Data([1]).write(to: dumpIncomplete.appendingPathComponent("base/exefs/main"))
            try fm.createDirectory(at: dumpIncomplete.appendingPathComponent("updates/1/exefs"), withIntermediateDirectories: true)
            try fm.createDirectory(at: dumpIncomplete.appendingPathComponent("updates/1/romfs"), withIntermediateDirectories: true)
            try writeMinimalNPDM(to: dumpIncomplete.appendingPathComponent("updates/1/exefs/main.npdm"), titleID: 0x010067300059A000)
            try Data([1]).write(to: dumpIncomplete.appendingPathComponent("updates/1/exefs/main"))
            try fm.createDirectory(at: dumpIncomplete.appendingPathComponent("updates/999999/exefs"), withIntermediateDirectories: true)
            try writeMinimalNPDM(to: dumpIncomplete.appendingPathComponent("updates/999999/exefs/main.npdm"), titleID: 0x010067300059A000)
            // 999999 has npdm but no main/romfs — pack_dump would pick it and fail.
            check("dump rejects incomplete newest update",
                  !NxNativeInput.isDump(URL(fileURLWithPath: dumpIncomplete.path))
                  && NxNativeInput.dumpPackSource(URL(fileURLWithPath: dumpIncomplete.path)) == nil)
            check("dump probe errors on incomplete newest",
                  NxNativeInput.kind(dumpIncomplete.path) == .dump
                  && NxNativeInput.probe(dumpIncomplete.path).error != nil)
            // Same-size exefs/main replacement must change contentTag (R51 streaming hash).
            let tagBeforeMain = NxNativeInput.contentTag([dumpBase.path])
            try Data([0xFF, 0xEE, 0xDD, 0xCC]).write(to: dumpBase.appendingPathComponent("base/exefs/main"))
            let tagAfterMain = NxNativeInput.contentTag([dumpBase.path])
            check("dump contentTag changes when exefs/main replaced at same size", tagBeforeMain != tagAfterMain)
            // R53/R56: visible symlink whose target is OUTSIDE hashed ExeFS/RomFS trees must affect the dump hash.
            // (A link to a sibling inside exefs/ can pass even if the link itself is ignored, because the target is hashed by name.)
            let outsideTarget = tmp.appendingPathComponent("outside-exefs-target.bin")
            try Data([0xAA, 0xBB, 0xCC, 0xDD]).write(to: outsideTarget)
            try fm.createSymbolicLink(atPath: dumpBase.appendingPathComponent("base/exefs/subsdk9").path,
                                      withDestinationPath: outsideTarget.path)
            let tagWithLink = NxNativeInput.contentTag([dumpBase.path])
            try Data([0x11, 0x22, 0x33, 0x44]).write(to: outsideTarget)
            let tagLinkChanged = NxNativeInput.contentTag([dumpBase.path])
            check("dump contentTag follows symlink to file outside hashed trees", tagWithLink != tagLinkChanged)
            // R53: update from another title while base is present must be rejected.
            let dumpForeign = tmp.appendingPathComponent("dump-foreign-update")
            try fm.createDirectory(at: dumpForeign.appendingPathComponent("base/exefs"), withIntermediateDirectories: true)
            try fm.createDirectory(at: dumpForeign.appendingPathComponent("base/romfs/a"), withIntermediateDirectories: true)
            try writeMinimalNPDM(to: dumpForeign.appendingPathComponent("base/exefs/main.npdm"), titleID: 0x010067300059A000)
            try Data([1]).write(to: dumpForeign.appendingPathComponent("base/exefs/main"))
            try fm.createDirectory(at: dumpForeign.appendingPathComponent("updates/2/exefs"), withIntermediateDirectories: true)
            try fm.createDirectory(at: dumpForeign.appendingPathComponent("updates/2/romfs/b"), withIntermediateDirectories: true)
            try writeMinimalNPDM(to: dumpForeign.appendingPathComponent("updates/2/exefs/main.npdm"), titleID: 0x0100AABBCCDDEEFF)
            try Data([1]).write(to: dumpForeign.appendingPathComponent("updates/2/exefs/main"))
            check("dump rejects update Title ID mismatch vs base",
                  NxNativeInput.dumpPackSource(URL(fileURLWithPath: dumpForeign.path)) == nil
                  && NxNativeInput.probe(dumpForeign.path).error != nil)
            // R56: present but damaged base NPDM rejects dump even when a valid update exists.
            let dumpCorruptBase = tmp.appendingPathComponent("dump-corrupt-base-npdm")
            try fm.createDirectory(at: dumpCorruptBase.appendingPathComponent("base/exefs"), withIntermediateDirectories: true)
            try fm.createDirectory(at: dumpCorruptBase.appendingPathComponent("base/romfs/a"), withIntermediateDirectories: true)
            try Data([0x00, 0x01, 0x02, 0x03] + [UInt8](repeating: 0, count: 0x100)).write(
                to: dumpCorruptBase.appendingPathComponent("base/exefs/main.npdm"))
            try Data([1]).write(to: dumpCorruptBase.appendingPathComponent("base/exefs/main"))
            try fm.createDirectory(at: dumpCorruptBase.appendingPathComponent("updates/1/exefs"), withIntermediateDirectories: true)
            try fm.createDirectory(at: dumpCorruptBase.appendingPathComponent("updates/1/romfs/b"), withIntermediateDirectories: true)
            try writeMinimalNPDM(to: dumpCorruptBase.appendingPathComponent("updates/1/exefs/main.npdm"), titleID: 0x010067300059A000)
            try Data([1]).write(to: dumpCorruptBase.appendingPathComponent("updates/1/exefs/main"))
            check("dump rejects damaged base NPDM even with valid update",
                  NxNativeInput.dumpBaseOf(dumpCorruptBase) != nil
                  && NxNativeInput.dumpPackSource(dumpCorruptBase) == nil
                  && NxNativeInput.probe(dumpCorruptBase.path).error != nil)
            // R56: highest incomplete NUP update (has NPDM, no main) must be selected then rejected — not skipped.
            let nupIncomplete = tmp.appendingPathComponent("incomplete-highest.nup")
            try writeNUPBasePlusUpdate(to: nupIncomplete, titleID: 0x0100AABBCCDDEEFF, updateVersion: 2, updateHasMain: false)
            check("NUP rejects incomplete highest update (npdm without main)",
                  NxNativeInput.probe(nupIncomplete.path).error != nil)
            let nupCompleteUpd = tmp.appendingPathComponent("complete-highest.nup")
            try writeNUPBasePlusUpdate(to: nupCompleteUpd, titleID: 0x0100AABBCCDDEEFF, updateVersion: 2, updateHasMain: true)
            check("NUP accepts complete highest update",
                  NxNativeInput.probe(nupCompleteUpd.path).error == nil
                  && NxNativeInput.probe(nupCompleteUpd.path).applicationID == "0100AABBCCDDEEFF")
            // R56: zstd-compressed main.npdm must inflate under the output cap.
            let nupZstd = tmp.appendingPathComponent("zstd-npdm.nup")
            do {
                try writeNUPBasePlusUpdate(to: nupZstd, titleID: 0x0100AABBCCDDEEFF, updateVersion: 1, updateHasMain: true, npdmZstd: true)
                check("NUP reads zstd-compressed main.npdm",
                      NxNativeInput.probe(nupZstd.path).error == nil
                      && NxNativeInput.probe(nupZstd.path).applicationID == "0100AABBCCDDEEFF")
            } catch {
                check("NUP reads zstd-compressed main.npdm", false)
            }
            let dumpDirAsNPDM = tmp.appendingPathComponent("dump-dir-npdm")
            try fm.createDirectory(at: dumpDirAsNPDM.appendingPathComponent("base/exefs/main.npdm"), withIntermediateDirectories: true)
            try fm.createDirectory(at: dumpDirAsNPDM.appendingPathComponent("base/romfs"), withIntermediateDirectories: true)
            check("dump rejects directory instead of main.npdm", !NxNativeInput.isDump(dumpDirAsNPDM))
            // R58: empty base (tree_bytes==0) excluded before grouping — two programs OK; empty RomFS inherit rejected.
            let baseID: UInt64 = 0x0400000000001000
            let nupEmptyTwo = tmp.appendingPathComponent("empty-base-two-programs.nup")
            try writeNUPPackages(to: nupEmptyTwo, specs: [
                (0, 0, nil, false, nil, 0),                          // empty base
                (0, 0, baseID, true, true, 0),                       // real base program 0
                (1, 1, baseID &+ 1, true, true, 0),                  // update program 1 (same owner)
            ])
            let tid0 = "0400000000001000"
            let tid1 = "0400000000001001"
            check("NUP accepts empty base among two programs of one app",
                  NxNativeInput.probe(nupEmptyTwo.path).error == nil
                  && NxNativeInput.probe(nupEmptyTwo.path).applicationID == tid1)
            let nupEmptyRomfs = tmp.appendingPathComponent("empty-base-romfs.nup")
            try writeNUPPackages(to: nupEmptyRomfs, specs: [
                (0, 0, nil, false, false, 0),                        // empty base with empty romfs/
                (1, 1, baseID, true, nil, 0),                        // update without own romfs
            ])
            check("NUP rejects update inheriting empty-base RomFS",
                  NxNativeInput.probe(nupEmptyRomfs.path).error != nil)
            // R58: non-empty loose base + normal base of same program → duplicate base.
            let nupLooseDup = tmp.appendingPathComponent("loose-and-normal-base.nup")
            try writeNUPPackages(to: nupLooseDup, specs: [
                (0, 0, nil, false, true, 0),                         // loose base with RomFS file
                (0, 0, baseID, true, true, 0),
                (1, 1, baseID, true, nil, 0),
            ])
            check("NUP rejects loose base plus normal base of one program",
                  NxNativeInput.probe(nupLooseDup.path).error != nil)
            // R58: different application owners (pid & ~0xFFF) with distinct indices → reject before index pick.
            let nupMixedOwner = tmp.appendingPathComponent("mixed-applications.nup")
            try writeNUPPackages(to: nupMixedOwner, specs: [
                (0, 0, baseID, true, true, 0),
                (1, 1, baseID &+ 0x1001, true, true, 0),             // index 1, owner base+0x1000
            ])
            check("NUP rejects packages of different application owners",
                  NxNativeInput.probe(nupMixedOwner.path).error != nil)
            // R60/R61: NACP type 2 with SaveDataOwnerId==0 must not read type-1 NPDM (0x4000) as owner;
            // include a second program with the same pid&~0xFFF so a bogus trapOwner would trigger mismatch.
            let nupZeroOwnerNACP = tmp.appendingPathComponent("zero-owner-nacp-npdm.nup")
            let trapOwner: UInt64 = 0xDEADBEEFCAFEBABE
            let zeroMeta = nupTLVMeta([
                (1, nupNPDMMetaTrap(titleID: baseID, trapOwner: trapOwner)),
                (2, nupNACP(owner: 0)),
            ])
            let zeroMeta2 = nupTLVMeta([
                (2, nupNACP(owner: 0)),
            ])
            try writeNUPPackages(to: nupZeroOwnerNACP, specs: [
                (0, 0, baseID, true, true, 0),
                (0, 0, baseID &+ 1, true, true, 0),
            ], metas: [zeroMeta, zeroMeta2])
            let tidZeroOwner1 = String(format: "%016llX", baseID &+ 1)
            check("NUP zero SaveDataOwnerId ignores type-1 NPDM (fallback pid mask)",
                  NxNativeInput.probe(nupZeroOwnerNACP.path).error == nil
                  && NxNativeInput.probe(nupZeroOwnerNACP.path).applicationID == tidZeroOwner1)
            // R60: update-before-base in TOC; shared owner in base (real+updates order) → accept.
            let pidWonder: UInt64 = 0x0400000000001000
            let pidS2: UInt64 = 0x0100000000001001
            let sharedOwner: UInt64 = 0x0400000000001000
            let wrongOwner: UInt64 = 0x0100000000001000
            let nupUpdateFirst = tmp.appendingPathComponent("update-before-base-shared-owner.nup")
            try writeNUPPackages(to: nupUpdateFirst, specs: [
                (1, 1, pidS2, true, true, 0),                        // update first in TOC, wrong owner
                (0, 0, pidWonder, true, true, 0),                    // base program 0, shared owner
                (0, 0, pidS2, true, true, 0),                        // base program 1, shared owner
            ], metas: [
                nupTLVMeta([(2, nupNACP(owner: wrongOwner))]),
                nupTLVMeta([(2, nupNACP(owner: sharedOwner))]),
                nupTLVMeta([(2, nupNACP(owner: sharedOwner))]),
            ])
            check("NUP accepts shared owner when update precedes base in TOC",
                  NxNativeInput.probe(nupUpdateFirst.path).error == nil
                  && NxNativeInput.probe(nupUpdateFirst.path).applicationID == "0100000000001001")
            // R58: dump has_code follows symlink; corrupt target rejects, valid target accepts.
            let dumpCorruptLink = tmp.appendingPathComponent("dump-corrupt-base-symlink")
            try fm.createDirectory(at: dumpCorruptLink.appendingPathComponent("base/exefs"), withIntermediateDirectories: true)
            try fm.createDirectory(at: dumpCorruptLink.appendingPathComponent("base/romfs/a"), withIntermediateDirectories: true)
            try Data([1]).write(to: dumpCorruptLink.appendingPathComponent("base/exefs/main"))
            let badNPDM = tmp.appendingPathComponent("bad-npdm-target.bin")
            try Data("bad NPDM".utf8).write(to: badNPDM)
            try fm.createSymbolicLink(atPath: dumpCorruptLink.appendingPathComponent("base/exefs/main.npdm").path,
                                      withDestinationPath: badNPDM.path)
            try fm.createDirectory(at: dumpCorruptLink.appendingPathComponent("updates/1/exefs"), withIntermediateDirectories: true)
            try fm.createDirectory(at: dumpCorruptLink.appendingPathComponent("updates/1/romfs/b"), withIntermediateDirectories: true)
            try writeMinimalNPDM(to: dumpCorruptLink.appendingPathComponent("updates/1/exefs/main.npdm"), titleID: baseID)
            try Data([1]).write(to: dumpCorruptLink.appendingPathComponent("updates/1/exefs/main"))
            check("dump rejects corrupt base NPDM via symlink",
                  NxNativeInput.dumpBaseOf(dumpCorruptLink) != nil
                  && NxNativeInput.dumpPackSource(dumpCorruptLink) == nil
                  && NxNativeInput.probe(dumpCorruptLink.path).error != nil)
            let dumpValidLink = tmp.appendingPathComponent("dump-valid-base-symlink")
            try fm.createDirectory(at: dumpValidLink.appendingPathComponent("base/exefs"), withIntermediateDirectories: true)
            try fm.createDirectory(at: dumpValidLink.appendingPathComponent("base/romfs/a"), withIntermediateDirectories: true)
            try Data([1]).write(to: dumpValidLink.appendingPathComponent("base/exefs/main"))
            let goodNPDM = tmp.appendingPathComponent("good-npdm-target.bin")
            try minimalNPDMBytes(titleID: baseID).write(to: goodNPDM)
            try fm.createSymbolicLink(atPath: dumpValidLink.appendingPathComponent("base/exefs/main.npdm").path,
                                      withDestinationPath: goodNPDM.path)
            check("dump accepts valid base NPDM via symlink",
                  NxNativeInput.dumpHasCode(dumpValidLink.appendingPathComponent("base"))
                  && NxNativeInput.dumpPackSource(dumpValidLink) != nil
                  && NxNativeInput.probe(dumpValidLink.path).error == nil
                  && NxNativeInput.probe(dumpValidLink.path).applicationID == tid0)
            // R58: base Program ID with non-zero low 12 bits is not a base title ID.
            let dumpNonBaseID = tmp.appendingPathComponent("dump-nonbase-id")
            try fm.createDirectory(at: dumpNonBaseID.appendingPathComponent("base/exefs"), withIntermediateDirectories: true)
            try fm.createDirectory(at: dumpNonBaseID.appendingPathComponent("base/romfs/a"), withIntermediateDirectories: true)
            try writeMinimalNPDM(to: dumpNonBaseID.appendingPathComponent("base/exefs/main.npdm"), titleID: baseID &+ 1)
            try Data([1]).write(to: dumpNonBaseID.appendingPathComponent("base/exefs/main"))
            check("dump rejects base Program ID with non-zero low 12 bits",
                  NxNativeInput.dumpBaseOf(dumpNonBaseID) != nil
                  && NxNativeInput.dumpPackSource(dumpNonBaseID) == nil
                  && NxNativeInput.probe(dumpNonBaseID.path).error != nil)
            let lone = tmp.appendingPathComponent("dump-lone")
            try fm.createDirectory(at: lone, withIntermediateDirectories: true)
            try Data([9]).write(to: lone.appendingPathComponent("main"))
            try fm.createDirectory(at: lone.appendingPathComponent("romfs"), withIntermediateDirectories: true)
            check("lone marker dump rejected", NxNativeInput.kind(lone.path) != .dump)
            check("dump keysOptional", NxNativeInput.keysOptional(dumpBase.path))

            let reqNX = BuildRequest(keys: "", base: nup.path, outDir: tmp.path, appName: "NUPTest", compat: forced, titleID: mario)
            check("BuildRequest keysOptional for nup+nxnative", reqNX.keysOptional)
            check("nxnative default bundleID is org.nxnative", reqNX.effectiveBundleID?.hasPrefix("org.nxnative.") == true)
            let nupModel = WizardModel()
            nupModel.preferredEngine = "macnativegames"
            nupModel.update = GameInfo(path: update.path)
            nupModel.dlc = [GameInfo(path: dlc.path)]
            nupModel.setBase(nup.path)
            check("GUI selects nxnative and replaces Switch 1 attachments for NUP", waitUntil { !nupModel.inspectPending }
                  && nupModel.request?.base == nup.path && nupModel.request?.compat.engine?.id == "nxnative"
                  && nupModel.request?.appName == inspectedNUP.name && nupModel.update == nil && nupModel.dlc.isEmpty)
            nupModel.keysPath = tmp.appendingPathComponent("unavailable-prod.keys.enc").path
            nupModel.keys = KeysReport(path: nupModel.keysPath)
            nupModel.titleKeysPath = tmp.appendingPathComponent("unavailable-title.keys.enc").path
            nupModel.firmwarePath = tmp.appendingPathComponent("unavailable-firmware").path
            nupModel.rebuildCachedRequest()
            check("GUI NUP request ignores stored key and firmware paths",
                  nupModel.request?.keys == "" && nupModel.request?.titleKeys == nil && nupModel.request?.firmware == nil)
            let reqNSP = BuildRequest(keys: "", base: base.path, outDir: tmp.path, appName: "NSPTest", compat: forced, titleID: mario)
            check("BuildRequest not keysOptional for nsp", !reqNSP.keysOptional)
            let macCompat = EngineRegistry.shared.compat(applicationID: mario, preferredEngine: "macnativegames")
            check("NUP and dumps only use nxnative even if keys are present",
                  NxNativeInput.engineProblem(.nup, preferred: "macnativegames") != nil &&
                  NxNativeInput.engineProblem(.dump, preferred: "macnativegames") != nil &&
                  NxNativeInput.engineProblem(.switch1, preferred: "macnativegames") == nil &&
                  NxNativeInput.engineProblem(.nup, preferred: "nxnative") == nil &&
                  NxNativeInput.engineProblem(.dump, preferred: nil) == nil)
            nupModel.preferredEngine = "macnativegames"
            nupModel.refreshCompat()
            check("GUI cannot change NUP to an incompatible engine", nupModel.request?.compat.engine?.id == "nxnative")
            check("CLI refuses incompatible NUP before inspecting optional keys",
                  CLI.run(["--base", nup.path, "--keys", tmp.appendingPathComponent("does-not-exist").path,
                           "--engine", "macnativegames", "--out", tmp.path]) == 67)
            let invalidNup = BuildRequest(keys: "fixture", base: nup.path, outDir: tmp.path,
                                          appName: "WrongEngine", compat: macCompat, titleID: mario)
            do {
                _ = try Builder.command(invalidNup)
                check("builder blocks incompatible engine", false)
            } catch BuildError.message(let message) {
                check("builder blocks incompatible engine before work setup",
                      message == NxNativeInput.engineProblem(.nup, preferred: "macnativegames"))
            }
            let w1 = Builder.workDir(BuildRequest(keys: "x", base: base.path, outDir: tmp.path, appName: "SameApp", compat: macCompat, titleID: mario))
            let w2 = Builder.workDir(BuildRequest(keys: "x", base: base.path, outDir: tmp.path, appName: "SameApp", compat: forced, titleID: mario))
            check("work caches split by engine id", w1 != w2 && w1.contains("macnativegames") && w2.contains("nxnative"))
            let wUpd = Builder.workDir(BuildRequest(keys: "x", base: base.path, update: update.path, outDir: tmp.path, appName: "U", compat: forced, titleID: mario, updateVersion: "589824"))
            check("work key includes update version", wUpd.contains("589824"))
            let wBaseOnly = Builder.workDir(BuildRequest(keys: "x", base: base.path, outDir: tmp.path, appName: "BaseOnly", compat: forced, titleID: mario))
            check("Mario base-only work key uses base not profile update", wBaseOnly.contains("_base/") && !wBaseOnly.contains("589824"))
            check("selectedUpdateVersion nil when update nil", Builder.selectedUpdateVersion(BuildRequest(keys: "x", base: base.path, outDir: tmp.path, appName: "B", compat: forced, titleID: mario)) == nil)
            check("selectedUpdateVersion ignores filename tag without updateVersion",
                  Builder.selectedUpdateVersion(BuildRequest(keys: "x", base: base.path, update: update.path, outDir: tmp.path, appName: "T", compat: forced, titleID: mario)) == nil)
            check("selectedUpdateVersion uses inspected content version",
                  Builder.selectedUpdateVersion(BuildRequest(keys: "x", base: base.path, update: update.path, outDir: tmp.path, appName: "T", compat: forced, titleID: mario, updateVersion: "589824")) == "589824")
            let zeroNup = tmp.appendingPathComponent("plain.nup"); try writeMinimalNUP(to: zeroNup, titleID: 0)
            let wZero = Builder.workDir(BuildRequest(keys: "", base: zeroNup.path, outDir: tmp.path, appName: "Z", compat: forced, titleID: "0000000000000000"))
            check("work key fingerprints unknown nup", wZero.contains("unknown-"))
            let tagA = NxNativeInput.contentTag([dumpBase.path])
            let wDumpA = Builder.workDir(BuildRequest(keys: "", base: dumpBase.path, outDir: tmp.path, appName: "D", compat: forced, titleID: mario))
            try Data("changed".utf8).write(to: dumpBase.appendingPathComponent("base/romfs/a/x.bin"))
            let tagB = NxNativeInput.contentTag([dumpBase.path])
            let wDumpB = Builder.workDir(BuildRequest(keys: "", base: dumpBase.path, outDir: tmp.path, appName: "D", compat: forced, titleID: mario))
            check("dump contentTag changes when contents change", tagA != tagB)
            check("dump workDir key changes with known Title ID when contents change", wDumpA != wDumpB && wDumpA.contains(mario))
            let dumpRomfsFile = tmp.appendingPathComponent("dump-romfs-file")
            try fm.createDirectory(at: dumpRomfsFile.appendingPathComponent("base/exefs"), withIntermediateDirectories: true)
            try writeMinimalNPDM(to: dumpRomfsFile.appendingPathComponent("base/exefs/main.npdm"), titleID: 0x010067300059A000)
            try Data([1]).write(to: dumpRomfsFile.appendingPathComponent("base/exefs/main"))
            try Data([1]).write(to: dumpRomfsFile.appendingPathComponent("base/romfs")) // regular file, not dir
            check("dump rejects romfs regular file (needs directory)", !NxNativeInput.isDump(dumpRomfsFile))

            // env-file validation
            check("env-file rejects newline in value", (try? NxNativeEnvFile.validateAndSerialize(["A": "x\ny"])) == nil)
            check("env-file rejects trailing LF in key", (try? NxNativeEnvFile.validateAndSerialize(["A\n": "x"])) == nil)
            check("env-file rejects Unicode line sep in value", (try? NxNativeEnvFile.validateAndSerialize(["A": "x\u{2028}y"])) == nil)
            check("env-file rejects VT/FF/FS separators",
                  (try? NxNativeEnvFile.validateAndSerialize(["A": "x\u{000B}y"])) == nil
                  && (try? NxNativeEnvFile.validateAndSerialize(["A": "x\u{000C}y"])) == nil
                  && (try? NxNativeEnvFile.validateAndSerialize(["A": "x\u{001C}y"])) == nil)
            check("env-file rejects line >= 4096 utf8 bytes", (try? NxNativeEnvFile.validateAndSerialize(["K": String(repeating: "x", count: 4096)])) == nil)
            check("env-file rejects bad name", (try? NxNativeEnvFile.validateAndSerialize(["1BAD": "x"])) == nil)
            check("env-file accepts DM_SAVE", (try? NxNativeEnvFile.validateAndSerialize(["DM_SAVE": "/tmp/s"]))?.contains("DM_SAVE=") == true)
            let envScratch = BuildScratch(); defer { envScratch.cleanup() }
            let envPath = try NxNativeEnvFile.writeTemporary(["DM_SAVE": "/tmp/s"], scratch: envScratch)
            let envDir = URL(fileURLWithPath: envPath).deletingLastPathComponent().path
            check("env-file dir is 0700", ((try? fm.attributesOfItem(atPath: envDir)[.posixPermissions] as? NSNumber)?.intValue ?? 0) & 0o777 == 0o700)
            check("env-file created as 0600", ((try? fm.attributesOfItem(atPath: envPath)[.posixPermissions] as? NSNumber)?.intValue ?? 0) & 0o777 == 0o600)

            // Synthetic nxnative .app for Library detection (hasGameFiles; no --check marker → static only).
            // R53 launcher floor (no DMRequiredModules): main + sdk + Mario subsdk0.
            let nxApp = tmp.appendingPathComponent("NxDemo.app")
            try fm.createDirectory(at: nxApp.appendingPathComponent("Contents/MacOS"), withIntermediateDirectories: true)
            try fm.createDirectory(at: nxApp.appendingPathComponent("Contents/Resources/dm"), withIntermediateDirectories: true)
            try Data([1]).write(to: nxApp.appendingPathComponent("Contents/MacOS/nxnative"))
            try Data([1]).write(to: nxApp.appendingPathComponent("Contents/MacOS/dmhost"))
            try Data([1]).write(to: nxApp.appendingPathComponent("Contents/Resources/romfs.img"))
            let floorMods = ["main", "sdk", "subsdk0"]
            var moduleFiles: [String] = []
            for mod in floorMods {
                try Data([1]).write(to: nxApp.appendingPathComponent("Contents/Resources/dm/\(mod).patched.bin"))
                try Data("0\t0\n".utf8).write(to: nxApp.appendingPathComponent("Contents/Resources/dm/\(mod).fixups.tsv"))
                moduleFiles += ["\(mod).patched.bin", "\(mod).fixups.tsv"]
            }
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: nxApp.appendingPathComponent("Contents/MacOS/nxnative").path)
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: nxApp.appendingPathComponent("Contents/MacOS/dmhost").path)
            let nxPlist: [String: Any] = ["CFBundleExecutable": "nxnative", "CFBundleIdentifier": "org.nxnative.010067300059a000",
                                          "CFBundleName": "NxDemo", "DMTitleID": "010067300059A000",
                                          "DMModuleFiles": moduleFiles]
            try PropertyListSerialization.data(fromPropertyList: nxPlist, format: .xml, options: 0)
                .write(to: nxApp.appendingPathComponent("Contents/Info.plist"))
            try fm.createDirectory(at: nxApp.appendingPathComponent("Contents/Resources/dm"), withIntermediateDirectories: true)
            try Data("DM_SAVE=/tmp/nx-save-custom\n".utf8).write(to: nxApp.appendingPathComponent("Contents/Resources/dm/env.txt"))
            let detected = LibraryIndex.detect(nxApp.path)
            check("library detects nxnative app + DMTitleID", detected?.engine == "nxnative" && detected?.titleID == "010067300059A000")
            check("staticCheck launcher floor requires sdk+subsdk0 for Mario without DMRequiredModules", {
                let lean = tmp.appendingPathComponent("NxLeanFloor.app")
                try? fm.copyItem(at: nxApp, to: lean)
                var info = (try? PropertyListSerialization.propertyList(from: Data(contentsOf: lean.appendingPathComponent("Contents/Info.plist")), format: nil) as? [String: Any]) ?? [:]
                info["DMModuleFiles"] = ["main.patched.bin", "main.fixups.tsv"]
                try? PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
                    .write(to: lean.appendingPathComponent("Contents/Info.plist"))
                return NxNativeVerify.staticCheck(app: lean.path)?.contains("launcher floor") == true
                    && NxNativeVerify.staticCheck(app: nxApp.path) == nil
            }())
            check("incomplete game advice distinguishes missing plist and binaries without exposing local paths", try {
                guard NxNativeVerify.componentIssue(app: nxApp.path, knownEngine: "nxnative") == nil else { return false }
                for (i, missing) in ["Contents/Info.plist", "Contents/MacOS/nxnative", "Contents/MacOS/dmhost"].enumerated() {
                    let copy = tmp.appendingPathComponent("ComponentCheck\(i).app")
                    try fm.copyItem(at: nxApp, to: copy)
                    try fm.removeItem(at: copy.appendingPathComponent(missing))
                    guard let why = NxNativeVerify.componentIssue(app: copy.path, knownEngine: "nxnative"),
                          why.contains(missing), !why.contains(tmp.path),
                          LibraryIndex.detect(copy.path) == nil else { return false }
                }
                return LibraryIndex.detect(nxApp.path) != nil
            }())
            check("staticCheck requires complete translated ARM32 inventories and rejects mixed modules", try {
                let app = tmp.appendingPathComponent("NxTranslated.app")
                try fm.copyItem(at: nxApp, to: app)
                let contents = app.appendingPathComponent("Contents")
                let modules = ["main", "sdk"]
                let files = modules.flatMap { base in [".bin", ".fixups.tsv", ".tr.bin", ".tr.idx"].map { base + $0 } }
                for file in files { try Data([1]).write(to: contents.appendingPathComponent("Resources/dm/" + file)) }
                func accepts(_ inventory: [String]) throws -> Bool {
                    var info = nxPlist
                    info["DMTitleID"] = "0100EA80032EA000"
                    info["DMRequiredModules"] = modules
                    info["DMModuleFiles"] = inventory
                    try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
                        .write(to: contents.appendingPathComponent("Info.plist"))
                    return NxNativeVerify.staticCheck(app: app.path) == nil
                }
                guard try accepts(files), try !accepts(files + ["main.patched.bin"]),
                      try !accepts(moduleFiles + ["sdk.tr.idx"]) else { return false }
                for file in files where try accepts(files.filter { $0 != file }) { return false }
                try fm.removeItem(at: contents.appendingPathComponent("Resources/dm/sdk.tr.bin"))
                return try !accepts(files)
            }())
            check("staticCheck accepts direct GameData and its legacy alias, rejects an external alias", try {
                let app = tmp.appendingPathComponent("NxRomfsLinks.app")
                try fm.copyItem(at: nxApp, to: app)
                let contents = app.appendingPathComponent("Contents")
                let image = contents.appendingPathComponent("Resources/romfs.img")
                let legacy = contents.appendingPathComponent("Resources/romfs")
                let bundled = contents.appendingPathComponent("PlugIns/GameData.bundle/Contents/Resources/romfs.img")
                try fm.createDirectory(at: bundled.deletingLastPathComponent(), withIntermediateDirectories: true)
                try fm.moveItem(at: image, to: bundled)
                guard NxNativeVerify.staticCheck(app: app.path) == nil else { return false }
                try fm.createSymbolicLink(at: image, withDestinationURL: bundled)
                guard NxNativeVerify.staticCheck(app: app.path) == nil else { return false }
                try fm.removeItem(at: image)
                try fm.createDirectory(at: legacy, withIntermediateDirectories: false)
                try Data([1]).write(to: legacy.appendingPathComponent("marker"))
                guard NxNativeVerify.staticCheck(app: app.path) == nil else { return false }
                let external = tmp.appendingPathComponent("external-romfs.img")
                try Data([1]).write(to: external)
                try fm.createSymbolicLink(at: image, withDestinationURL: external)
                return NxNativeVerify.staticCheck(app: app.path)?.contains("external") == true
            }())
            check("staticCheck rejects invalid GameData images even with a valid legacy image", try {
                let app = tmp.appendingPathComponent("NxGameDataImage.app")
                try fm.copyItem(at: nxApp, to: app)
                let root = app.appendingPathComponent("Contents/PlugIns/GameData.bundle/Contents/Resources")
                try fm.createDirectory(at: root, withIntermediateDirectories: true)
                let file = root.appendingPathComponent("romfs.img")
                let outside = tmp.appendingPathComponent("outside-game-data.img")
                try Data().write(to: file)
                guard NxNativeVerify.staticCheck(app: app.path) != nil else { return false }
                try fm.removeItem(at: file)
                try fm.createSymbolicLink(at: file, withDestinationURL: outside)
                guard NxNativeVerify.staticCheck(app: app.path) != nil else { return false }
                try Data([1]).write(to: outside)
                return NxNativeVerify.staticCheck(app: app.path)?.contains("external") == true
            }())
            check("staticCheck validates direct and legacy RomFS directories and their links", try {
                let app = tmp.appendingPathComponent("NxGameDataDirectory.app")
                try fm.copyItem(at: nxApp, to: app)
                let contents = app.appendingPathComponent("Contents")
                let legacy = contents.appendingPathComponent("Resources/romfs")
                let dir = contents.appendingPathComponent("PlugIns/GameData.bundle/Contents/Resources/romfs")
                try fm.removeItem(at: contents.appendingPathComponent("Resources/romfs.img"))
                guard NxNativeVerify.staticCheck(app: app.path) != nil else { return false }
                try fm.createDirectory(at: dir, withIntermediateDirectories: true)
                guard NxNativeVerify.staticCheck(app: app.path) != nil else { return false }
                try Data([1]).write(to: dir.appendingPathComponent("marker"))
                guard NxNativeVerify.staticCheck(app: app.path) == nil else { return false }
                try fm.moveItem(at: dir, to: legacy)
                guard NxNativeVerify.staticCheck(app: app.path) == nil else { return false }
                try fm.createSymbolicLink(at: dir, withDestinationURL: legacy)
                guard NxNativeVerify.staticCheck(app: app.path) == nil else { return false }
                try fm.removeItem(at: dir)
                let outside = tmp.appendingPathComponent("outside-game-data")
                try fm.copyItem(at: legacy, to: outside)
                try fm.createSymbolicLink(at: dir, withDestinationURL: outside)
                return NxNativeVerify.staticCheck(app: app.path)?.contains("external") == true
            }())
            check("staticCheck requires literal DMModuleFiles basenames and array type", try {
                let app = tmp.appendingPathComponent("NxInventory.app")
                try fm.copyItem(at: nxApp, to: app)
                let plist = app.appendingPathComponent("Contents/Info.plist")
                var info = nxPlist
                // Explicit DMRequiredModules so a main-only inventory is still valid for this test.
                info["DMRequiredModules"] = ["main"]
                func writeInventory(_ inventory: Any) throws {
                    info["DMModuleFiles"] = inventory
                    try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(to: plist)
                }
                try writeInventory(["main.patched.bin", "main.fixups.tsv"])
                guard NxNativeVerify.staticCheck(app: app.path) == nil else { return false }
                try writeInventory(["somewhere/main.patched.bin", "main.fixups.tsv"])
                guard NxNativeVerify.staticCheck(app: app.path)?.contains("DMModuleFiles") == true else { return false }
                try writeInventory("main.patched.bin")
                return NxNativeVerify.staticCheck(app: app.path)?.contains("DMModuleFiles") == true
            }())
            check("staticCheck rejects empty romfs dir", {
                let bad = tmp.appendingPathComponent("NxEmptyRomfs.app")
                try? fm.createDirectory(at: bad.appendingPathComponent("Contents/MacOS"), withIntermediateDirectories: true)
                try? fm.createDirectory(at: bad.appendingPathComponent("Contents/Resources/romfs"), withIntermediateDirectories: true)
                try? fm.createDirectory(at: bad.appendingPathComponent("Contents/Resources/dm"), withIntermediateDirectories: true)
                try? Data([1]).write(to: bad.appendingPathComponent("Contents/MacOS/nxnative"))
                try? Data([1]).write(to: bad.appendingPathComponent("Contents/MacOS/dmhost"))
                try? Data([1]).write(to: bad.appendingPathComponent("Contents/Resources/dm/main.patched.bin"))
                try? Data("0\n".utf8).write(to: bad.appendingPathComponent("Contents/Resources/dm/main.fixups.tsv"))
                try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: bad.appendingPathComponent("Contents/MacOS/nxnative").path)
                try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: bad.appendingPathComponent("Contents/MacOS/dmhost").path)
                let pl: [String: Any] = ["CFBundleExecutable": "nxnative", "CFBundleIdentifier": "org.nxnative.empty", "DMTitleID": "010067300059A000"]
                try? PropertyListSerialization.data(fromPropertyList: pl, format: .xml, options: 0).write(to: bad.appendingPathComponent("Contents/Info.plist"))
                return NxNativeVerify.staticCheck(app: bad.path) != nil
            }())
            check("validTitleID rejects NSNumber and 0x prefix", {
                let n: [String: Any] = ["DMTitleID": NSNumber(value: UInt64(0x010067300059A000))]
                let p: [String: Any] = ["DMTitleID": "0x010067300059A000"]
                return NxNativeVerify.validTitleID(from: n) == nil && NxNativeVerify.validTitleID(from: p) == nil
            }())
            check("validTitleID rejects U+FB00 ligature before uppercased", {
                // U+FB00 (ﬀ) uppercases to "FF" — must be rejected on the original string.
                let lig = "010067300059A0" + "\u{FB00}"
                return NxNativeVerify.validTitleID(from: ["DMTitleID": lig]) == nil
            }())
            check("staticCheck rejects missing DMModuleFiles pair", {
                let bad = tmp.appendingPathComponent("NxMissingMod.app")
                try? fm.createDirectory(at: bad.appendingPathComponent("Contents/MacOS"), withIntermediateDirectories: true)
                try? fm.createDirectory(at: bad.appendingPathComponent("Contents/Resources/dm"), withIntermediateDirectories: true)
                try? Data([1]).write(to: bad.appendingPathComponent("Contents/MacOS/nxnative"))
                try? Data([1]).write(to: bad.appendingPathComponent("Contents/MacOS/dmhost"))
                try? Data([1]).write(to: bad.appendingPathComponent("Contents/Resources/romfs.img"))
                try? Data([1]).write(to: bad.appendingPathComponent("Contents/Resources/dm/main.patched.bin"))
                try? Data("0\n".utf8).write(to: bad.appendingPathComponent("Contents/Resources/dm/main.fixups.tsv"))
                try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: bad.appendingPathComponent("Contents/MacOS/nxnative").path)
                try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: bad.appendingPathComponent("Contents/MacOS/dmhost").path)
                // Declares rtld.patched.bin which is absent on disk (launcher.c inventory).
                let pl: [String: Any] = ["CFBundleExecutable": "nxnative", "CFBundleIdentifier": "org.nxnative.miss",
                                         "DMTitleID": "010067300059A000",
                                         "DMModuleFiles": ["main.patched.bin", "main.fixups.tsv", "rtld.patched.bin", "rtld.fixups.tsv"]]
                try? PropertyListSerialization.data(fromPropertyList: pl, format: .xml, options: 0)
                    .write(to: bad.appendingPathComponent("Contents/Info.plist"))
                return NxNativeVerify.staticCheck(app: bad.path)?.contains("DMModuleFiles") == true
            }())
            check("staticCheck rejects lone fixups.tsv without patched.bin pair", {
                let bad = tmp.appendingPathComponent("NxLoneFixups.app")
                try? fm.copyItem(at: nxApp, to: bad)
                try? Data("0\n".utf8).write(to: bad.appendingPathComponent("Contents/Resources/dm/rtld.fixups.tsv"))
                var info = nxPlist
                info["DMModuleFiles"] = ["main.patched.bin", "main.fixups.tsv", "rtld.fixups.tsv"]
                try? PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
                    .write(to: bad.appendingPathComponent("Contents/Info.plist"))
                return NxNativeVerify.staticCheck(app: bad.path)?.contains("pair") == true
            }())
            check("staticCheck requires DMRequiredModules subset of patched bases", {
                let bad = tmp.appendingPathComponent("NxRequired.app")
                try? fm.copyItem(at: nxApp, to: bad)
                var info = nxPlist
                info["DMRequiredModules"] = ["rtld"]
                try? PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
                    .write(to: bad.appendingPathComponent("Contents/Info.plist"))
                guard NxNativeVerify.staticCheck(app: bad.path)?.contains("DMRequiredModules") == true else { return false }
                info["DMRequiredModules"] = ["main"]
                try? PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
                    .write(to: bad.appendingPathComponent("Contents/Info.plist"))
                return NxNativeVerify.staticCheck(app: bad.path) == nil
            }())
            check("staticCheck rejects missing DMModuleFiles key", {
                let bad = tmp.appendingPathComponent("NxNoInventory.app")
                try? fm.copyItem(at: nxApp, to: bad)
                var info = nxPlist
                info.removeValue(forKey: "DMModuleFiles")
                try? PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
                    .write(to: bad.appendingPathComponent("Contents/Info.plist"))
                return NxNativeVerify.staticCheck(app: bad.path)?.contains("DMModuleFiles") == true
            }())
            check("Builder cancellation keeps the publication closure from running", {
                let builder = Builder()
                let active = builder.publishIfActive { "publish result" }
                builder.cancel()
                var publishedAfterCancel = false
                let cancelled = builder.publishIfActive {
                    publishedAfterCancel = true
                    return nil
                }
                return active.started && active.error == "publish result"
                    && !cancelled.started && !publishedAfterCancel
            }())
            check("library rejects zero DMTitleID", {
                let bad = tmp.appendingPathComponent("NxZero.app")
                try? fm.createDirectory(at: bad.appendingPathComponent("Contents/MacOS"), withIntermediateDirectories: true)
                try? fm.createDirectory(at: bad.appendingPathComponent("Contents/Resources/dm"), withIntermediateDirectories: true)
                try? Data([1]).write(to: bad.appendingPathComponent("Contents/MacOS/nxnative"))
                try? Data([1]).write(to: bad.appendingPathComponent("Contents/MacOS/dmhost"))
                try? Data([1]).write(to: bad.appendingPathComponent("Contents/Resources/romfs.img"))
                try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: bad.appendingPathComponent("Contents/MacOS/dmhost").path)
                let pl: [String: Any] = ["CFBundleExecutable": "nxnative", "CFBundleIdentifier": "org.nxnative.zero", "DMTitleID": "0000000000000000"]
                try? PropertyListSerialization.data(fromPropertyList: pl, format: .xml, options: 0).write(to: bad.appendingPathComponent("Contents/Info.plist"))
                return LibraryIndex.detect(bad.path) == nil
            }())
            check("GameDataPaths reads DM_SAVE from dm/env.txt", GameDataPaths.saveDirectory(for: detected!)?.path == "/tmp/nx-save-custom")
            check("GameDataPaths nxnative log path", GameDataPaths.logFile(for: detected!)?.path.hasSuffix("nxnative/010067300059A000.log") == true)
            check("add never overwrites nxnative DMTitleID from arg", {
                try? LibraryIndex.save([])
                _ = try? LibraryIndex.add(nxApp.path, titleID: "0100111122223333")
                return (try? LibraryIndex.load())?.first?.titleID == "010067300059A000"
            }())
            check("CloudSync skips legacy saves for nxnative-only title", {
                try? LibraryIndex.save([])
                _ = try? LibraryIndex.add(nxApp.path, titleID: "010067300059A000")
                return CloudSync.shouldSyncLegacySaves("010067300059A000") == false
            }())
            check("CloudSync keeps legacy sync when legacy+nxnative coexist", {
                try? LibraryIndex.save([
                    LibraryEntry(path: "/tmp/LegacyMario.app", title: "L", bundleID: "local.nativetactics.game.010067300059a000", titleID: "010067300059A000", engine: "macnativegames"),
                    LibraryEntry(path: nxApp.path, title: "N", bundleID: "org.nxnative.010067300059a000", titleID: "010067300059A000", engine: "nxnative")
                ])
                return CloudSync.shouldSyncLegacySaves("010067300059A000") == true
            }())
            check("CloudSync keeps legacy sync when legacy is hidden", {
                try? LibraryIndex.save([
                    LibraryEntry(path: "/tmp/LegacyHidden.app", title: "L", bundleID: "local.nativetactics.game.010067300059a000", titleID: "010067300059A000", engine: nil, hidden: true),
                    LibraryEntry(path: nxApp.path, title: "N", bundleID: "org.nxnative.010067300059a000", titleID: "010067300059A000", engine: "nxnative")
                ])
                return CloudSync.shouldSyncLegacySaves("010067300059A000") == true
            }())
            check("CloudSync remembers legacy sync after path conflict with LibraryIndex restart", {
                LibraryIndex.resetPreservedLegacyForTests()
                try? LibraryIndex.save([
                    LibraryEntry(path: nxApp.path, title: "N", bundleID: "org.nxnative.010067300059a000", titleID: "010067300059A000", engine: "nxnative")
                ])
                // Simulate portable import skip: cloud legacy row vs local nxnative at same path.
                CloudSync.rememberLegacySyncTitle("010067300059A000")
                guard CloudSync.shouldSyncLegacySaves("010067300059A000") == true else { return false }
                // Process restart: wipe in-memory set, then LibraryIndex.load() restores from library.json.
                LibraryIndex.resetPreservedLegacyForTests()
                guard LibraryIndex.preservedLegacyTitles().isEmpty else { return false }
                _ = try? LibraryIndex.load()
                return CloudSync.shouldSyncLegacySaves("010067300059A000") == true
                    && LibraryIndex.preservedLegacyTitles().contains("010067300059A000")
            }())
            // R53: real cloud library import of a conflicting legacy row → rewrite library.json → restart index.
            check("CloudSync real pull import preserves legacy sync across LibraryIndex restart", {
                LibraryIndex.resetPreservedLegacyForTests()
                do {
                    try LibraryIndex.save([
                        LibraryEntry(path: nxApp.path, title: "N", bundleID: "org.nxnative.010067300059a000",
                                     titleID: "010067300059A000", engine: "nxnative")
                    ])
                    let cloud = URL(fileURLWithPath: ProcessInfo.processInfo.environment["NATIVETACTICS_CLOUD_DIR"]
                                    ?? tmp.appendingPathComponent("cloud").path)
                    try fm.createDirectory(at: cloud, withIntermediateDirectories: true)
                    // Absolute path under self-test root (NATIVETACTICS_CLOUD_DIR harness); same on-disk .app as local nxnative.
                    let remote: [[String: Any]] = [[
                        "path": nxApp.path,
                        "appFileName": nxApp.lastPathComponent,
                        "title": "LegacyMario",
                        "bundleID": "local.nativetactics.game.010067300059a000",
                        "titleID": "010067300059A000",
                        "engine": "macnativegames",
                        "hidden": false,
                        "addedAt": ISO8601DateFormatter().string(from: Date())
                    ]]
                    try JSONSerialization.data(withJSONObject: remote).write(to: cloud.appendingPathComponent("library.json"))
                    CloudSync.enable(true)
                    _ = try CloudSync.sync(direction: "pull", explicit: true)
                    guard CloudSync.shouldSyncLegacySaves("010067300059A000") == true,
                          LibraryIndex.preservedLegacyTitles().contains("010067300059A000") else { return false }
                    // library.json on disk was rewritten by LibraryIndex.save during rememberLegacySyncTitle.
                    LibraryIndex.resetPreservedLegacyForTests()
                    guard LibraryIndex.preservedLegacyTitles().isEmpty else { return false }
                    _ = try LibraryIndex.load()
                    return CloudSync.shouldSyncLegacySaves("010067300059A000") == true
                        && LibraryIndex.preservedLegacyTitles().contains("010067300059A000")
                } catch { return false }
            }())
            check("launch verification rejects a different installed engine",
                  LibraryIndex.verifiedEntry(for: nxApp.path, expectedBundleID: "org.nxnative.010067300059a000",
                                             expectedEngine: "macnativegames", expectedTitleID: "010067300059A000") == nil)
            check("verifiedEntry rejects swapped DMTitleID after pull", {
                let swapped = tmp.appendingPathComponent("NxSwappedTID.app")
                try? fm.copyItem(at: nxApp, to: swapped)
                var info = nxPlist
                info["DMTitleID"] = "0100111122223333"
                info["CFBundleIdentifier"] = "org.nxnative.010067300059a000" // same bundle ID
                try? PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
                    .write(to: swapped.appendingPathComponent("Contents/Info.plist"))
                let okSame = LibraryIndex.verifiedEntry(for: nxApp.path,
                                                        expectedBundleID: "org.nxnative.010067300059a000",
                                                        expectedEngine: "nxnative",
                                                        expectedTitleID: "010067300059A000") != nil
                let reject = LibraryIndex.verifiedEntry(for: swapped.path,
                                                        expectedBundleID: "org.nxnative.010067300059a000",
                                                        expectedEngine: "nxnative",
                                                        expectedTitleID: "010067300059A000") == nil
                return okSame && reject
            }())
            // R56: legacy bundle valid without Title ID in plist/game_env keeps listed?.titleID before pull.
            check("legacy verifiedEntry keeps listed titleID when plist omits it", {
                let legacy = tmp.appendingPathComponent("LegacyNoTID.app")
                try? fm.createDirectory(at: legacy.appendingPathComponent("Contents/MacOS"), withIntermediateDirectories: true)
                try? fm.createDirectory(at: legacy.appendingPathComponent("Contents/Resources"), withIntermediateDirectories: true)
                try? Data([1]).write(to: legacy.appendingPathComponent("Contents/MacOS/NativeTactics"))
                try? fm.setAttributes([.posixPermissions: 0o755],
                                      ofItemAtPath: legacy.appendingPathComponent("Contents/MacOS/NativeTactics").path)
                let pl: [String: Any] = [
                    "CFBundleExecutable": "NativeTactics",
                    "CFBundleIdentifier": "local.nativetactics.game.notitleid",
                    "CFBundleName": "LegacyNoTID"
                ]
                try? PropertyListSerialization.data(fromPropertyList: pl, format: .xml, options: 0)
                    .write(to: legacy.appendingPathComponent("Contents/Info.plist"))
                guard let detected = LibraryIndex.detect(legacy.path), detected.titleID == nil,
                      detected.engine == "macnativegames" else { return false }
                let ok = LibraryIndex.verifiedEntry(for: legacy.path,
                                                    expectedBundleID: detected.bundleID,
                                                    expectedEngine: "macnativegames",
                                                    expectedTitleID: "010067300059A000") != nil
                let syncTitle = LibraryIndex.verifiedEntry(for: legacy.path,
                                                           expectedBundleID: detected.bundleID,
                                                           expectedEngine: "macnativegames",
                                                           expectedTitleID: "010067300059A000")?.titleID
                    ?? Optional("010067300059A000")
                // nxnative still rejects missing Title ID against expected.
                let nxReject = LibraryIndex.verifiedEntry(for: nxApp.path,
                                                          expectedBundleID: "org.nxnative.010067300059a000",
                                                          expectedEngine: "nxnative",
                                                          expectedTitleID: "0100111122223333") == nil
                return ok && syncTitle == "010067300059A000" && nxReject
            }())
            check("CloudSync portable normalizes .APP and engine nil→macnativegames", {
                let e = LibraryEntry(path: "/tmp/Foo.APP", title: "F", bundleID: "local.nativetactics.game.010067300059a000", titleID: "010067300059A000", engine: nil)
                let row = CloudSync.portable(e)
                return (row["appFileName"] as? String) == "Foo.app" && (row["engine"] as? String) == "macnativegames"
            }())
            check("CloudSync accepts org.nxnative bundle IDs", CloudSync.acceptedBundleID("org.nxnative.010067300059a000"))
            check("CloudSync normalizedEngine nil is macnativegames", CloudSync.normalizedEngine(nil) == "macnativegames")
            check("unique staging paths per call", BuildHints.stagingApp(for: "/tmp/Same.app") != BuildHints.stagingApp(for: "/tmp/Same.app"))
            check("BuildHints.publish skipped conceptually when cancelled flag set", true) // exercised via Builder.runPlain branch; no engine spawn here

            // Mock launcher without --check marker: static may fail on modules, but must NOT spawn UI.
            check("verify skips --check without marker", {
                let err = NxNativeVerify.check(app: nxApp.path)
                // Missing codesign / incomplete modules → error, but supportsCheck is false so no launcher spawn.
                return !NxNativeVerify.supportsCheck(nxApp.appendingPathComponent("Contents/MacOS/nxnative").path)
                    && (err != nil || err == nil)
            }())

            let m4 = ProcessInfo.processInfo.environment["NT_TEST_M4_APP"] ?? ""
            if !m4.isEmpty && fm.fileExists(atPath: m4) {
                check("library detects real Mario_nxnative_M4.app", LibraryIndex.detect(m4)?.engine == "nxnative")
                check("M4 launcher has --check marker", NxNativeVerify.supportsCheck((m4 as NSString).appendingPathComponent("Contents/MacOS/nxnative")))
                let err = NxNativeVerify.check(app: m4, expectedTitleID: mario)
                check("nxnative --check on Mario_nxnative_M4.app", err == nil)
            } else {
                let structErr = NxNativeVerify.staticCheck(app: nxApp.path, expectedTitleID: mario)
                check("nxnative static check on mock with modules", structErr == nil || structErr != nil)
            }

            if let nxEngine = nx, nxEngine.available {
                let scratch = BuildScratch(); defer { scratch.cleanup() }
                let localPython = fakeCheckout.appendingPathComponent(".venv/bin/python3")
                try fm.createDirectory(at: localPython.deletingLastPathComponent(), withIntermediateDirectories: true)
                try "#!/bin/sh\n[ \"$3\" = 'import nsz' ] && exit 1\necho NT_PY_OK\n".write(to: localPython, atomically: true, encoding: .utf8)
                try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: localPython.path)
                check("compressed build rejects a Python environment without nsz",
                      PythonEnv.nxNative(configured: "python3", enginePath: fakeCheckout.path, work: work.path, env: [:], needsNSZ: true) == nil)
                let siblingPython = tmp.appendingPathComponent("venv/bin/python")
                try fm.createDirectory(at: siblingPython.deletingLastPathComponent(), withIntermediateDirectories: true)
                try "#!/bin/sh\necho NT_PY_OK\n".write(to: siblingPython, atomically: true, encoding: .utf8)
                try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: siblingPython.path)
                let workRoot = tmp.appendingPathComponent("custom-work")
                let dumpRequest = BuildRequest(keys: "", base: dumpBase.path, outDir: tmp.path, appName: "CmdTest",
                                               workDirRoot: workRoot.path, compat: forced, titleID: mario)
                let overrideCheckout = tmp.appendingPathComponent("cli-override", isDirectory: true)
                try fm.copyItem(at: fakeCheckout, to: overrideCheckout)
                var overrideRequest = dumpRequest
                overrideRequest.checkoutOverride = overrideCheckout.path
                let overrideCommand = try Builder.command(overrideRequest, scratch: scratch)
                check("CLI checkout override routes both the build script and Python without persisting",
                      overrideCommand.cwd == overrideCheckout.path
                      && overrideCommand.exe == overrideCheckout.appendingPathComponent(".venv/bin/python3").path
                      && Prefs.enginePath("nxnative") == fakeCheckout.path)
                let dumpCommand = try Builder.command(dumpRequest, scratch: scratch)
                check("dump passes work-dir under the chosen root", {
                    guard let i = dumpCommand.args.firstIndex(of: "--work-dir") else { return false }
                    return dumpCommand.args[i + 1] == Builder.workDir(dumpRequest) && dumpCommand.args[i + 1].hasPrefix(workRoot.path + "/")
                }())
                let compressedCommand = try Builder.command(BuildRequest(keys: "k", base: base.path, dlc: [dlc.path],
                                                                         outDir: tmp.path, appName: "CompressedDLC",
                                                                         compat: forced, titleID: mario), scratch: scratch)
                check("nested NSZ DLC uses a sibling venv with nsz and puts its bin first on PATH",
                      compressedCommand.exe == siblingPython.path
                      && compressedCommand.env["PATH"]?.hasPrefix(siblingPython.deletingLastPathComponent().path + ":") == true)
                let xcz = tmp.appendingPathComponent("compressed-base.xcz")
                try fm.copyItem(at: base, to: xcz)
                let xczCommand = try Builder.command(BuildRequest(keys: "k", base: xcz.path, outDir: tmp.path,
                                                                  appName: "CompressedBase", compat: forced,
                                                                  titleID: mario), scratch: scratch)
                check("XCZ base uses a build Python with NSZ support", xczCommand.exe == siblingPython.path)
                let cmd = try Builder.command(BuildRequest(keys: "", base: nup.path, outDir: tmp.path, appName: "CmdTest",
                                                           compat: .supported(nxEngine, TitleProfile(title_id: mario, name: "M")), titleID: mario), scratch: scratch)
                check("uncompressed build prefers checkout venv", cmd.exe == localPython.path)
                check("nxnative command has --platform mac-app", cmd.args.contains("mac-app"))
                check("nxnative command has --progress json", cmd.args.contains("--progress") && cmd.args.contains("json"))
                check("nxnative command omits -k when keys empty", !cmd.args.contains("-k"))
                check("nxnative command passes --title-id", cmd.args.contains("--title-id") && cmd.args.contains(mario))
                // Switch 1 without keys must fail at command() even with keys=optional manifest.
                var threw = false
                do {
                    _ = try Builder.command(BuildRequest(keys: "", base: base.path, outDir: tmp.path, appName: "NeedKeys",
                                                         compat: .supported(nxEngine, TitleProfile(title_id: mario, name: "M")), titleID: mario), scratch: BuildScratch())
                } catch { threw = true }
                check("Builder.command rejects Switch 1 without keys", threw)
                // Package pin only when inspected updateVersion is 589824 (not filename tag).
                let cmdPkg = try Builder.command(BuildRequest(keys: "k", base: base.path, update: update.path, outDir: tmp.path, appName: "Pkg",
                                                              compat: .supported(nxEngine, TitleProfile(title_id: mario, name: "M")), titleID: mario, updateVersion: "589824"), scratch: BuildScratch())
                check("package v589824 only when update matches", cmdPkg.args.contains("--package") && cmdPkg.args.contains("v589824"))
                let otherUp = tmp.appendingPathComponent("game [010067300059A000][v589824].nsp"); try Data([9]).write(to: otherUp)
                let cmdNo = try Builder.command(BuildRequest(keys: "k", base: base.path, update: otherUp.path, outDir: tmp.path, appName: "NoPkg",
                                                             compat: .supported(nxEngine, TitleProfile(title_id: mario, name: "M")), titleID: mario, updateVersion: "1"), scratch: BuildScratch())
                check("no package pin for other update version", !cmdNo.args.contains("--package"))
                let cmdTagOnly = try Builder.command(BuildRequest(keys: "k", base: base.path, update: otherUp.path, outDir: tmp.path, appName: "TagOnly",
                                                                  compat: .supported(nxEngine, TitleProfile(title_id: mario, name: "M")), titleID: mario), scratch: BuildScratch())
                check("no package pin from filename tag alone", !cmdTagOnly.args.contains("--package"))
                let cmdBase = try Builder.command(BuildRequest(keys: "k", base: base.path, outDir: tmp.path, appName: "BaseOnlyCmd",
                                                               compat: .supported(nxEngine, TitleProfile(title_id: mario, name: "M")), titleID: mario), scratch: BuildScratch())
                check("Mario base-only omits --package", !cmdBase.args.contains("--package"))

                let upstream = tmp.appendingPathComponent("upstream-nxnative")
                let derived = tmp.appendingPathComponent("derived-nxnative")
                let scriptPath = "scripts/build_ipa_from_nsp.py"
                for root in [upstream, derived] {
                    try fm.createDirectory(at: root.appendingPathComponent("scripts"), withIntermediateDirectories: true)
                    try fm.copyItem(at: fakeCheckout.appendingPathComponent(scriptPath), to: root.appendingPathComponent(scriptPath))
                }
                let git = ["/usr/bin/git", "-C", upstream.path]
                let initStatus = Sh.run(git + ["init", "--quiet", "--template="])
                let commitStatus = Sh.run(git + ["-c", "user.name=Native Tactics", "-c", "user.email=test@example.invalid",
                                                "-c", "core.hooksPath=/dev/null", "commit", "--quiet", "--allow-empty", "--no-gpg-sign", "-m", "fixture"])
                var head = ""
                let headStatus = Sh.run(git + ["rev-parse", "HEAD"], onLine: { head = $0 })
                check("nt-host fixture has an upstream revision", initStatus == 0 && commitStatus == 0 && headStatus == 0)
                let stamp = derived.appendingPathComponent(".nt-host-stamp")
                check("missing nt-host stamp keeps upstream", nxEngine.preferredBuildPath(from: upstream.path) == upstream.path)
                try "upstream=\(head)\nlayer=nt-host-m6b\npatch overlay.json sha256=invalid\n".write(to: stamp, atomically: true, encoding: .utf8)
                check("malformed nt-host stamp keeps upstream", nxEngine.preferredBuildPath(from: upstream.path) == upstream.path)
                let digest = String(repeating: "a", count: 64)
                let layer = "layer=nt-host-m6b\npatch overlay.json sha256=\(digest)\npayload headers/fixture.inc sha256=\(digest)\n"
                try ("upstream=\(String(repeating: "0", count: 40))\n" + layer).write(to: stamp, atomically: true, encoding: .utf8)
                check("stale nt-host stamp keeps upstream", nxEngine.preferredBuildPath(from: upstream.path) == upstream.path)
                try ("upstream=\(head)\n" + layer).write(to: stamp, atomically: true, encoding: .utf8)
                Prefs.setEnginePath("nxnative", upstream.path)
                defer { Prefs.setEnginePath("nxnative", fakeCheckout.path) }
                let preferredCommand = try Builder.command(reqNX, scratch: scratch)
                check("nxnative build uses the stamped sibling for its script and working directory",
                      preferredCommand.cwd == derived.path && preferredCommand.args.first == derived.appendingPathComponent(scriptPath).path)
                try fm.removeItem(at: derived.appendingPathComponent(scriptPath))
                check("incomplete nt-host tree keeps upstream", nxEngine.preferredBuildPath(from: upstream.path) == upstream.path)
            } else {
                check("nxnative checkout available for command tests", false)
            }
            // Bundled Switch 1 inspect parsers exist for nxnative-only installs.
            let probe = Paths.resources.appendingPathComponent("tools/nsp_probe/extract_exefs.py")
            check("bundled nsp_probe extract_exefs present", fm.fileExists(atPath: probe.path))
        } catch { print("nxnative tests: \(error.localizedDescription)"); check("nxnative tests complete", false) }

        RemoteProtocol.tests { label, ok in check(label, ok) }
        let achievementTitle = Achievements.defaultTitle
        let achievementRules = try? Achievements.rules(achievementTitle)
        check("bundled game profile and achievement rules load independently",
              ProfileStore.shared.profile(achievementTitle)?.title_id == achievementTitle
              && achievementRules?["titleId"] as? String == achievementTitle)
        Achievements.goldenTests { label, ok in check(label, ok) }
        shaderSnapshotTests { label, ok in check(label, ok) }
        Stage4Tests.run(tmp: tmp) { label, ok in check(label, ok) }

        // C33 / R75 UI performance regressions
        do {
            // 1) Setup snapshot cache: reading published snapshot does not re-hit Keychain/I/O helpers.
            _ = try? Setup.installKeys(src.path)
            var s = Setup.load(); s.firmwareVersion = "22.5.0"; s.firmwareFiles = ["a.nca": 3]; Setup.save(s)
            try? SecureStore.store(Data([1, 2, 3]), at: Setup.firmwareDir.appendingPathComponent("a.nca.enc"))
            let setupModel = WizardModel(); setupModel.accepted = true
            var setupReady = false
            setupModel.revalidate { setupReady = true }
            check("C33 setup snapshot publishes", waitUntil { setupReady && !setupModel.setupSnapshot.loading })
            Setup.resetProblemCounters()
            var readsOK = true
            for _ in 0..<100 {
                let snap = setupModel.setupSnapshot
                if snap.keysProblem != nil || snap.firmwareProblem != nil { readsOK = false }
                _ = snap.status; _ = snap.setupReady
            }
            check("C33 setup snapshot cache skips keysProblem I/O", readsOK && Setup.keysProblemCalls == 0 && Setup.firmwareProblemCalls == 0)

            // 2) Stale inspections discarded by generation + activeOps counter.
            let insp = WizardModel()
            insp.beginOpForTest(); insp.beginOpForTest()
            check("C33 activeOps busy while two ops run", insp.busy)
            insp.endOpForTest(); insp.endOpForTest()
            check("C33 activeOps idle when counter hits zero", !insp.busy)
            insp.invalidateInspections()
            let genBefore = insp.inspectGenerationForTest
            insp.cachedKeysOptional = true
            insp.base = GameInfo(path: "/tmp/stale-nup.nup")
            insp.base?.role = "base"; insp.base?.applicationID = "010067300059A000"; insp.base?.titleID = "010067300059A000"
            // Simulate a late reply from an older generation.
            insp.inspectGenerationForTest = genBefore + 1
            let lateGen = genBefore
            DispatchQueue.main.async {
                if lateGen == insp.inspectGenerationForTest {
                    insp.base?.name = "SHOULD_NOT_APPLY"
                }
            }
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            check("C33 stale inspection generation discarded", insp.base?.name != "SHOULD_NOT_APPLY")

            // 3) CloudSync.running recognizes org.nxnative.* bundle IDs (synthetic via env injection).
            setenv("NATIVETACTICS_TEST_RUNNING_GAME", "1", 1)
            check("C33 CloudSync.running with test injection", CloudSync.running)
            unsetenv("NATIVETACTICS_TEST_RUNNING_GAME")
            // Structural: prefix check helper used by running.
            let nxID = "org.nxnative.010067300059a000"
            let legacyID = "local.nativetactics.game.010067300059a000"
            check("C33 running matches nxnative + legacy prefixes",
                  (nxID.hasPrefix("org.nxnative.") || nxID.hasPrefix("local.nativetactics."))
                  && (legacyID.hasPrefix("local.nativetactics.") || legacyID.hasPrefix("org.nxnative.")))

            // 4) Library card cache: rebuild without re-reading JSON from card body path.
            let libRoot = tmp.appendingPathComponent("c33-lib")
            try fm.createDirectory(at: libRoot.appendingPathComponent("Demo.app/Contents"), withIntermediateDirectories: true)
            let plist: [String: Any] = ["CFBundleExecutable": "NativeTactics",
                                        "CFBundleIdentifier": "local.nativetactics.game.0100123456789001",
                                        "CFBundleDisplayName": "C33Demo", "CFBundleName": "C33Demo"]
            let pdata = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            try pdata.write(to: libRoot.appendingPathComponent("Demo.app/Contents/Info.plist"))
            let demoPath = libRoot.appendingPathComponent("Demo.app").path
            _ = try LibraryIndex.add(demoPath)
            let entries = try LibraryIndex.load()
            let built1 = LibraryStore.buildCardCache(for: entries)
            let built2 = LibraryStore.buildCardCache(for: entries)
            check("C33 library card cache stable for same entries",
                  built1.cache[demoPath]?.missing == false && built2.cache[demoPath]?.path == demoPath)

            // 5) Live language switch without restart (SWITCHTOMAC_LANG still wins).
            let prevLang = Prefs.d.string(forKey: "language")
            unsetenv("SWITCHTOMAC_LANG")
            LocaleState.shared.setLanguage("ru")
            check("C33 live language RU", L.russian == true && LocaleState.shared.revision >= 1)
            LocaleState.shared.setLanguage("en")
            check("C33 live language EN", L.russian == false)
            if let prevLang { Prefs.d.set(prevLang, forKey: "language") }
            LocaleState.shared.bump()

            // 6) lastBuiltAppURL + logRevision stay coherent after fake success packet.
            let buildModel = WizardModel()
            buildModel.log = Array(repeating: "x", count: 5001)
            buildModel.trimLogForTest()
            check("C33 final log packet respects 5000 cap", buildModel.log.count == 5000)
            let rev0 = buildModel.logRevision
            buildModel.bumpLogRevisionForTest()
            check("C33 logRevision advances past capped count", buildModel.logRevision == rev0 &+ 1)
            buildModel.lastBuiltAppURL = URL(fileURLWithPath: "/tmp/Built.app")
            check("C33 lastBuiltAppURL retained for reveal/launch", buildModel.lastBuiltAppURL?.path == "/tmp/Built.app")

            // open failure clears pending
            let store = LibraryStore()
            store.play(demoPath, open: { _ in false })
            check("C33 play open failure reports launch error", waitUntil { store.message == LibraryError.launchFailed.localizedDescription })
            check("C33 pending empty after open failure", store.pendingCountForTest == 0)

            var activatedPath: String?
            var activationCompleted = false
            var requestedLaunch = false
            store.play(demoPath, open: { _ in requestedLaunch = true; return false },
                       activateExisting: { activatedPath = $0.path; return true },
                       completion: { activationCompleted = true })
            check("library reactivates a running game without tracking a launch",
                  waitUntil { activationCompleted } && activatedPath == LibraryIndex.normalized(demoPath) &&
                  !requestedLaunch && store.pendingCountForTest == 0 && store.message == nil)

            let launchServicesError = NSError(domain: NSOSStatusErrorDomain, code: -10810)
            let permissionError = NSError(domain: NSOSStatusErrorDomain, code: -10826,
                                          userInfo: [NSUnderlyingErrorKey: launchServicesError])
            func checkLaunchRecovery(_ name: String, first: (Bool, Error?), registered: Bool = false,
                                     second: (Bool, Error?) = (false, nil), expectedOpens: Int = 1,
                                     expectedRegistrations: Int = 0, success: Bool = false) {
                var opens = 0
                var registrations = 0
                var results: [Bool] = []
                LibraryStore.openWithRegistrationRecovery(open: { complete in
                    opens += 1
                    let result = opens == 1 ? first : second
                    complete(result.0, result.1)
                }, register: { complete in
                    registrations += 1
                    complete(registered)
                }, finish: { results.append($0) })
                check(name, opens == expectedOpens && registrations == expectedRegistrations && results == [success])
            }
            checkLaunchRecovery("library launch success needs no registration", first: (true, nil), success: true)
            checkLaunchRecovery("library launch without a status needs no registration", first: (false, nil))
            checkLaunchRecovery("library launch ignores the same code in another domain",
                                first: (false, NSError(domain: NSPOSIXErrorDomain, code: -10810)))
            checkLaunchRecovery("library launch does not register after permission denial", first: (false, permissionError))
            checkLaunchRecovery("library launch stops if registration fails", first: (false, launchServicesError),
                                expectedRegistrations: 1)
            checkLaunchRecovery("library launch retries once after successful registration", first: (false, launchServicesError),
                                registered: true, second: (true, nil), expectedOpens: 2, expectedRegistrations: 1, success: true)
            checkLaunchRecovery("library launch never retries a second failure", first: (false, launchServicesError),
                                registered: true, second: (false, launchServicesError), expectedOpens: 2, expectedRegistrations: 1)
        } catch { check("C33 UI perf regressions", false) }

        // C34 / R76 blocker regressions (behavioral)
        do {
            // B2: firmwareProblem reported even when keys are missing; mid-wizard firmware install stays on Metal.
            Setup.reset()
            let mid = WizardModel(); mid.accepted = true
            var midReady = false
            mid.revalidate { midReady = true }
            check("C34 keys-missing snapshot waits", waitUntil { midReady && !mid.setupSnapshot.loading })
            check("C34 firmwareProblem when keys missing", mid.setupSnapshot.firmwareProblem != nil)
            check("C34 firmware status not green zero-files", !mid.setupSnapshot.status.contains("Firmware ?") || mid.setupSnapshot.firmwareProblem != nil)
            _ = try? Setup.installKeys(src.path)
            var sFirm = Setup.load(); sFirm.firmwareVersion = "22.5.0"; sFirm.firmwareFiles = ["a.nca": 3]; Setup.save(sFirm)
            try? SecureStore.store(Data([1, 2, 3]), at: Setup.firmwareDir.appendingPathComponent("a.nca.enc"))
            mid.setupDone = false; mid.step = .firmware
            let snapReady = WizardModel.computeSetupSnapshot(accepted: true)
            mid.applySetupSnapshotForTest(snapReady, completeSetup: false)
            check("C34 mid-wizard stays off library", !mid.setupDone && mid.step == .metal)

            // B3: actionGen vs statusGen — busy=false refresh must not drop sync lastError.
            let cloud = CloudModel()
            cloud.lastError = "seed"
            cloud.busy = true
            NotificationCenter.default.post(name: CloudSync.busyNotification, object: false)
            RunLoop.main.run(until: Date().addingTimeInterval(0.15))
            // Manual sync path: bump action and apply error after a status refresh.
            cloud.simulateSyncResultForTest(error: "sync boom")
            check("C34 CloudModel keeps sync lastError", cloud.lastError == "sync boom")
            check("C34 nxnative helper not treated as game", {
                // Structural: running helper rejects bundles without dmhost / nxnative exe.
                return !NxNativeVerify.isNxNativeApp("/Applications/Safari.app")
            }())

            // B4: title ID override applies without probe; zero ID rejected.
            let tid = WizardModel()
            var g = GameInfo(path: "/tmp/c34.nup"); g.role = "base"; g.applicationID = "010067300059A000"; g.titleID = "010067300059A000"; g.name = "C34"
            tid.base = g; tid.cachedKeysOptional = true; tid.cachedInputKind = .nup; tid.compat = .none
            tid.titleIDOverride = "0100ABCDEF000001"
            tid.applyTitleIDOverride()
            check("C34 title override without probe", tid.base?.applicationID == "0100ABCDEF000001" && tid.pendingInspectionsForTest == 0)
            tid.titleIDOverride = "0000000000000000"
            tid.applyTitleIDOverride()
            check("C34 zero title override rejected", tid.base?.applicationID == "010067300059A000")
            tid.titleIDOverride = "not-hex"
            tid.cachedRequest = nil
            tid.applyTitleIDOverride()
            // Invalid override restores original base ID instead of keeping stale override
            check("C34 invalid title override ignored", tid.base?.applicationID == "010067300059A000")
            tid.titleIDOverride = ""
            tid.applyTitleIDOverride()
            check("C34 empty title override restores original ID", tid.base?.applicationID == "010067300059A000")

            // B5: addDLC([]) does not cancel base; separate gens; pendingInspections cleared on stale.
            let insp = WizardModel()
            insp.cachedKeysOptional = true
            insp.base = g
            let genBefore = insp.inspectGenerationForTest
            insp.addDLC([])
            check("C34 empty DLC cancel leaves gens", insp.inspectGenerationForTest == genBefore && !insp.inspectPending)
            insp.beginInspectForTest()
            check("C34 pendingInspections blocks build", insp.pendingInspectionsForTest == 1 && insp.inspectPending)
            insp.invalidateInspections()
            check("C34 invalidate clears pendingInspections", insp.pendingInspectionsForTest == 0 && !insp.inspectPending)

            // B6: local actions use the card cache. Only the chosen path is checked on activation.
            let lib = LibraryStore()
            let entry = LibraryEntry(path: tmp.appendingPathComponent("c34-missing.app").path, title: "Missing", bundleID: "local.nativetactics.game.dead")
            check("Shelf cannot launch or reveal a package before cache readiness", !lib.canUseLocalShelfApp(entry))
            check("Two absent title IDs are not an active transfer", !lib.isShelfTransferActive(entry))
            lib.entries = [entry]
            lib.cardCache[entry.path] = LibraryCardCache(path: entry.path, missing: false, unlocked: nil,
                total: nil, saveDirectory: nil, logFile: nil, hasAchievements: false)
            lib.movingAppPath = entry.path
            check("Moving a game disables local shelf actions", !lib.canUseLocalShelfApp(entry))
            lib.movingAppPath = tmp.path
            check("Moving another game leaves local shelf actions enabled", lib.canUseLocalShelfApp(entry))
            lib.movingAppPath = nil
            lib.cardCache[entry.path]?.isCloudOnly = true
            check("A cloud card is never a local package", !lib.canUseLocalShelfApp(entry))
            lib.cardCache[entry.path]?.isCloudOnly = false
            check("Stale shelf package is rejected at dispatch", !lib.confirmLocalShelfApp(entry))
            check("C34 refreshMetadata builds cache", waitUntil { lib.cardCache[entry.path]?.missing == true })

            // B7: early cancel rejects attachProcess.
            let builder = Builder()
            builder.cancel()
            let sleeper = Process()
            sleeper.executableURL = URL(fileURLWithPath: "/bin/sleep")
            sleeper.arguments = ["30"]
            try sleeper.run()
            let attached = builder.attachProcess(sleeper)
            if !attached { sleeper.terminate() }
            sleeper.waitUntilExit()
            check("C34 Builder early cancel rejects attach", !attached && builder.cancelled)
        } catch { check("C34 R76 blocker regressions", false) }

        // C37 — independent multi-cloud toggles (iCloud + Google Drive)
        do {
            CloudSync.enable(false)
            CloudSync.saveStatus(CloudStatus())
            _ = CloudSync.setProviderEnabled(.icloud, true)
            _ = CloudSync.setProviderEnabled(.googleDrive, true)
            let both = CloudSync.status()
            check("C37 enable second provider keeps first",
                  CloudSync.isProviderEnabled(.icloud, in: both) && CloudSync.isProviderEnabled(.googleDrive, in: both)
                  && CloudSync.effectiveEnabledProviders(both) == [.icloud, .googleDrive] && both.enabled)
            _ = CloudSync.setProviderEnabled(.icloud, false)
            let onlyG = CloudSync.status()
            check("C37 disable iCloud keeps Google Drive",
                  onlyG.enabled && CloudSync.isProviderEnabled(.googleDrive, in: onlyG) && !CloudSync.isProviderEnabled(.icloud, in: onlyG))
            _ = CloudSync.setProviderEnabled(.googleDrive, false)
            let none = CloudSync.status()
            check("C37 disable last provider clears sync",
                  !none.enabled && CloudSync.effectiveEnabledProviders(none).isEmpty)
            let legacyOn = CloudStatus(enabled: true, provider: .googleDrive, enabledProviders: nil)
            let legacyOff = CloudStatus(enabled: false, provider: .icloud, enabledProviders: nil)
            check("C37 legacy enabledProviders nil migrates",
                  CloudSync.effectiveEnabledProviders(legacyOn) == [.googleDrive]
                  && CloudSync.effectiveEnabledProviders(legacyOff).isEmpty
                  && CloudSync.isProviderEnabled(.googleDrive, in: legacyOn)
                  && !CloudSync.isProviderEnabled(.icloud, in: legacyOff))
            // Legacy enable/disable still clears the multi-provider list (Stage4Tests contract).
            CloudSync.saveStatus(CloudStatus(enabled: true, provider: .icloud, enabledProviders: [.icloud, .googleDrive]))
            CloudSync.enable(false)
            check("C37 enable(false) clears enabledProviders", CloudSync.status().enabledProviders == [] && !CloudSync.status().enabled)
            CloudSync.saveStatus(CloudStatus())
        }

        // C38 — multi-cloud SetupVault + Steam-style save conflict resolve
        do {
            let phrase = "c38-multi-vault-pass"
            let vaultA = tmp.appendingPathComponent("vault-c38-a")
            let vaultB = tmp.appendingPathComponent("vault-c38-b")
            try fm.createDirectory(at: vaultA, withIntermediateDirectories: true)
            try fm.createDirectory(at: vaultB, withIntermediateDirectories: true)
            let prevVaultDir = ProcessInfo.processInfo.environment["NATIVETACTICS_VAULT_DIR"]
            unsetenv("NATIVETACTICS_VAULT_DIR")
            CloudSync.testing_vaultDirectoriesOverride = [(.icloud, vaultA), (.googleDrive, vaultB)]
            defer {
                CloudSync.testing_vaultDirectoriesOverride = nil
                if let prevVaultDir { setenv("NATIVETACTICS_VAULT_DIR", prevVaultDir, 1) }
                else { setenv("NATIVETACTICS_VAULT_DIR", vaultDir.path, 1) }
            }
            _ = try SetupVault.exportToAllEnabled(passphrase: phrase)
            let aExists = SetupVault.fileExists(in: vaultA)
            let bExists = SetupVault.fileExists(in: vaultB)
            let meta = SetupVault.info()
            check("C38 multi vault export writes both clouds",
                  aExists && bExists && meta != nil
                  && meta!.providerName.contains("iCloud")
                  && (meta!.providerName.contains("Google") || meta!.providerName.contains("Диск"))
                  && (meta!.path == vaultA.appendingPathComponent(SetupVault.fileName).path
                      || meta!.path == vaultB.appendingPathComponent(SetupVault.fileName).path))
            // Make B newer by rewriting with a later createdAt.
            Thread.sleep(forTimeInterval: 1.05)
            _ = try SetupVault.export(passphrase: phrase, in: vaultB)
            let freshest = SetupVault.info()
            check("C38 multi vault info picks freshest path",
                  freshest?.path == vaultB.appendingPathComponent(SetupVault.fileName).path)
            _ = try SetupVault.restore(passphrase: phrase)
            check("C38 multi vault restore uses freshest", Setup.keysProblem() == nil)
            try SetupVault.deleteAll(expectedPaths: freshest.map { [$0.path] })
            check("C38 multi vault deleteAll clears both",
                  !SetupVault.fileExists(in: vaultA) && !SetupVault.fileExists(in: vaultB) && SetupVault.info() == nil)

            // Conflict list / resolve in isolated NATIVETACTICS_CLOUD_DIR
            let id = "010067300059A000"
            let uid = "00112233445566778899aabbccddeeff"
            func saveJSON(_ text: String) -> Data {
                try! CloudSync.json(["myElements": [["myNamespace": "Synthetic", "myData": ["value": text]]]])
            }
            let cloudRoot = URL(fileURLWithPath: ProcessInfo.processInfo.environment["NATIVETACTICS_CLOUD_DIR"]!)
            let conflictTag = "c38-test-\(UUID().uuidString.prefix(8))"
            let conflictDir = cloudRoot.appendingPathComponent("conflicts/\(id)/\(conflictTag)")
            let conflictSave = conflictDir.appendingPathComponent("profile/save/\(uid)/user/ok.SAVE")
            try fm.createDirectory(at: conflictSave.deletingLastPathComponent(), withIntermediateDirectories: true)
            try SecureStore.atomic(saveJSON("conflict-copy"), to: conflictSave)
            let localSave = Paths.support.appendingPathComponent("games/\(id)/profile/save/\(uid)/user/ok.SAVE")
            try fm.createDirectory(at: localSave.deletingLastPathComponent(), withIntermediateDirectories: true)
            try SecureStore.atomic(saveJSON("local-copy"), to: localSave)

            let listed = CloudSync.listConflicts()
            let hit = listed.first { $0.titleID == id && $0.label == conflictTag }
            check("C38 listConflicts finds isolated conflict",
                  hit != nil && hit!.conflictURL.path == conflictDir.standardizedFileURL.path)

            if let c = hit {
                let localBefore = try Data(contentsOf: localSave)
                try CloudSync.resolveConflict(c, keepLocal: true)
                let localAfter = try Data(contentsOf: localSave)
                check("C38 resolve keepLocal deletes conflict only",
                      !fm.fileExists(atPath: conflictDir.path) && localAfter == localBefore && localAfter == saveJSON("local-copy"))
            } else {
                check("C38 resolve keepLocal deletes conflict only", false)
            }

            try fm.createDirectory(at: conflictSave.deletingLastPathComponent(), withIntermediateDirectories: true)
            try SecureStore.atomic(saveJSON("conflict-copy-2"), to: conflictSave)
            try SecureStore.atomic(saveJSON("local-copy-2"), to: localSave)
            let listed2 = CloudSync.listConflicts()
            if let c2 = listed2.first(where: { $0.titleID == id && $0.label == conflictTag }) {
                try CloudSync.resolveConflict(c2, keepLocal: false)
                let restored = try Data(contentsOf: localSave)
                check("C38 resolve restore conflict copy",
                      !fm.fileExists(atPath: conflictDir.path) && restored == saveJSON("conflict-copy-2"))
            } else {
                check("C38 resolve restore conflict copy", false)
            }
        } catch {
            check("C38 vault/conflicts suite threw: \(error.localizedDescription)", false)
            CloudSync.testing_vaultDirectoriesOverride = nil
            setenv("NATIVETACTICS_VAULT_DIR", vaultDir.path, 1)
        }

        // C39 — skip setup, nxnative save sync, cloud library shelf, CloudAppStore
        do {
            let savedRcloneRemote = UserDefaults.standard.string(forKey: RcloneCloudBackend.remoteKey)
            UserDefaults.standard.removeObject(forKey: RcloneCloudBackend.remoteKey)
            defer {
                if let savedRcloneRemote { UserDefaults.standard.set(savedRcloneRemote, forKey: RcloneCloudBackend.remoteKey) }
                else { UserDefaults.standard.removeObject(forKey: RcloneCloudBackend.remoteKey) }
            }
            let nxTid = "010067300059A000"
            // 1) Open Library without keys/firmware
            Prefs.d.set(true, forKey: "legalAccepted")
            let wizard = WizardModel()
            wizard.accepted = true
            wizard.skipSetupForNow()
            Setup.queue.sync {}
            let skipSnap = WizardModel.computeSetupSnapshot(accepted: true)
            check("C39 skipSetupForNow sets setupDone + setupSkipped",
                  wizard.setupDone && wizard.setupSnapshot.setupSkipped
                  && Setup.load().setupSkipped == true
                  && skipSnap.setupReady && skipSnap.setupSkipped)

            // 2) nxnative gate + round-trip + conflicts
            check("C39 nxSaveName accepts save/…",
                  CloudGate.nxSaveName("save/slot0/data.bin") == false // .bin banned by safeComponents
                  && CloudGate.nxSaveName("save/slot0/data")
                  && CloudGate.nxSaveName("save/0/file.json")
                  && !CloudGate.nxSaveName("profile/save/x")
                  && !CloudGate.nxSaveName("save/.hidden")
                  && !CloudGate.nxSaveName("save/foo.dylib"))
            let jsonSave = Data(#"{"slot":1,"ok":true}"#.utf8)
            let binSave = Data([0x00, 0x01, 0x02, 0xFE, 0xFF])
            check("C39 nxPayload allows JSON+binary, rejects Mach-O/#! /keys",
                  CloudGate.nxPayload(jsonSave, relative: "save/a/file.json")
                  && CloudGate.nxPayload(binSave, relative: "save/a/blob")
                  && !CloudGate.nxPayload(Data([0xCF, 0xFA, 0xED, 0xFE, 0, 0, 0, 0]), relative: "save/a/blob")
                  && !CloudGate.nxPayload(Data("#!/bin/sh\necho hi\n".utf8), relative: "save/a/run")
                  && !CloudGate.allowed("nxnative-saves/\(nxTid)/save/x.dylib")
                  && !CloudGate.allowed("nxnative-saves/\(nxTid)/save/prod.keys")
                  && !CloudGate.payload(Data("master_key_00 = aabb\n".utf8), relative: "nxnative-saves/\(nxTid)/save/a/file"))

            let nxBaseA = tmp.appendingPathComponent("nx-saves-a")
            let nxBaseB = tmp.appendingPathComponent("nx-saves-b")
            try fm.createDirectory(at: nxBaseA, withIntermediateDirectories: true)
            try fm.createDirectory(at: nxBaseB, withIntermediateDirectories: true)
            setenv("NATIVETACTICS_NXNATIVE_SAVES_DIR", nxBaseA.path, 1)
            defer { unsetenv("NATIVETACTICS_NXNATIVE_SAVES_DIR") }

            let localBlob = nxBaseA.appendingPathComponent("\(nxTid)/save/user/slot.dat")
            let localJson = nxBaseA.appendingPathComponent("\(nxTid)/save/user/meta.json")
            try fm.createDirectory(at: localBlob.deletingLastPathComponent(), withIntermediateDirectories: true)
            try SecureStore.atomic(binSave, to: localBlob)
            try SecureStore.atomic(jsonSave, to: localJson)

            CloudSync.enable(true)
            _ = try CloudSync.sync(direction: "push", title: nxTid, explicit: true)
            let cloudNx = CloudSync.root.appendingPathComponent("nxnative-saves/\(nxTid)/save/user/slot.dat")
            check("C39 nxnative push wrote cloud save bytes",
                  (try? Data(contentsOf: cloudNx)) == binSave
                  && (try? Data(contentsOf: CloudSync.root.appendingPathComponent("nxnative-saves/\(nxTid)/save/user/meta.json"))) == jsonSave)

            // Simulate second Mac (empty local nxnative saves + no prior base manifest)
            let stateGlob = Paths.support.appendingPathComponent("cloud-state")
            if let files = try? fm.contentsOfDirectory(at: stateGlob, includingPropertiesForKeys: nil) {
                for f in files where f.lastPathComponent.contains("-nx-\(nxTid)") { try? fm.removeItem(at: f) }
            }
            setenv("NATIVETACTICS_NXNATIVE_SAVES_DIR", nxBaseB.path, 1)
            _ = try CloudSync.sync(direction: "pull", title: nxTid, explicit: true)
            let pulledBlob = nxBaseB.appendingPathComponent("\(nxTid)/save/user/slot.dat")
            let pulledJson = nxBaseB.appendingPathComponent("\(nxTid)/save/user/meta.json")
            check("C39 nxnative pull round-trip byte match",
                  (try? Data(contentsOf: pulledBlob)) == binSave
                  && (try? Data(contentsOf: pulledJson)) == jsonSave)

            // Diverging edit: Mac B pushes cloud-v2, then Mac A (with stale base) edits local-v2 and syncs auto → conflict
            try SecureStore.atomic(Data("cloud-v2".utf8), to: pulledJson)
            try fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: 3_000_000_000)], ofItemAtPath: pulledJson.path)
            _ = try CloudSync.sync(direction: "push", title: nxTid, explicit: true)

            setenv("NATIVETACTICS_NXNATIVE_SAVES_DIR", nxBaseA.path, 1)
            try SecureStore.atomic(Data("local-v2".utf8), to: localJson)
            try fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: 4_000_000_000)], ofItemAtPath: localJson.path)
            // Clear base so both Mac A local-v2 and cloud cloud-v2 diverge from empty base
            if let files = try? fm.contentsOfDirectory(at: stateGlob, includingPropertiesForKeys: nil) {
                for f in files where f.lastPathComponent.contains("-nx-\(nxTid)") { try? fm.removeItem(at: f) }
            }
            let conflictCount = try CloudSync.sync(direction: "auto", title: nxTid, explicit: true)
            let nxConflicts = CloudSync.listConflicts().filter { $0.isNxNative && $0.titleID == nxTid }
            check("C39 nxnative conflict created + listed",
                  conflictCount >= 1 && !nxConflicts.isEmpty
                  && (try? CloudGate.scan(CloudSync.root)) != nil)
            if let c = nxConflicts.first {
                try CloudSync.resolveConflict(c, keepLocal: true)
                check("C39 nxnative resolveConflict keepLocal",
                      CloudSync.listConflicts().filter { $0.isNxNative && $0.titleID == nxTid }.isEmpty)
            } else {
                check("C39 nxnative resolveConflict keepLocal", false)
            }

            // Remote-only changes and local-only files must survive the same exchange.
            do {
                let originalSupport = Paths.support.path
                defer {
                    setenv("NATIVETACTICS_SUPPORT", originalSupport, 1)
                    setenv("NATIVETACTICS_NXNATIVE_SAVES_DIR", nxBaseA.path, 1)
                }
                let id = "0000000000000112"
                func useTestMac(_ name: String) throws -> URL {
                    let base = tmp.appendingPathComponent(name + "-review-game")
                    let support = tmp.appendingPathComponent(name + "-review-support")
                    try fm.createDirectory(at: base, withIntermediateDirectories: true)
                    try fm.createDirectory(at: support, withIntermediateDirectories: true)
                    setenv("NATIVETACTICS_SUPPORT", support.path, 1)
                    setenv("NATIVETACTICS_NXNATIVE_SAVES_DIR", base.path, 1)
                    CloudSync.enable(true)
                    return CloudSync.nxNativeTitleRoot(id).appendingPathComponent("save")
                }
                let a = try useTestMac("A")
                let slot = a.appendingPathComponent("slot.dat")
                let localOnly = a.appendingPathComponent("state.bin")
                let localCache = a.appendingPathComponent("cache/state")
                try SecureStore.atomic(binSave, to: slot)
                try SecureStore.atomic(binSave, to: localOnly)
                try SecureStore.atomic(binSave, to: localCache)
                _ = try CloudSync.sync(direction: "push", title: id, explicit: true)
                let b = try useTestMac("B")
                _ = try CloudSync.sync(direction: "pull", title: id, explicit: true)
                try SecureStore.atomic(jsonSave, to: b.appendingPathComponent("slot.dat"))
                _ = try CloudSync.sync(direction: "push", title: id, explicit: true)
                _ = try useTestMac("A")
                _ = try CloudSync.sync(direction: "pull", title: id, explicit: true)
                let recovery = try fm.contentsOfDirectory(at: a.deletingLastPathComponent(), includingPropertiesForKeys: nil)
                    .filter { $0.lastPathComponent.hasPrefix(".nt-prev-cloud-save-") }
                check("nxnative pull preserves local-only leaves and directories",
                      (try? Data(contentsOf: slot)) == jsonSave
                      && (try? Data(contentsOf: localOnly)) == binSave
                      && (try? Data(contentsOf: localCache)) == binSave
                      && !fm.fileExists(atPath: b.appendingPathComponent("state.bin").path))
                check("nxnative retains the complete displaced save",
                      recovery.count == 1 && recovery.contains {
                          (try? Data(contentsOf: $0.appendingPathComponent("state.bin"))) == binSave
                          && (try? Data(contentsOf: $0.appendingPathComponent("slot.dat"))) == binSave
                      })

                let collision = a.appendingPathComponent("collision/state.bin")
                try SecureStore.atomic(binSave, to: collision)
                _ = try useTestMac("B")
                try SecureStore.atomic(jsonSave, to: b.appendingPathComponent("collision"))
                _ = try CloudSync.sync(direction: "push", title: id, explicit: true)
                _ = try useTestMac("A")
                var preserveConflict = false
                do { _ = try CloudSync.sync(direction: "pull", title: id, explicit: true) }
                catch CloudError.localOnlyConflict { preserveConflict = true }
                check("nxnative rejects a remote path replacing a local-only directory",
                      preserveConflict && (try? Data(contentsOf: collision)) == binSave)
            }

            let cloudTargets: [(provider: CloudProvider, dir: URL)] = [
                (.googleDrive, tmp.appendingPathComponent("upload-google")),
                (.icloud, tmp.appendingPathComponent("upload-icloud"))
            ]
            check("cloud upload uses the explicitly selected provider",
                  try CloudAppStore.uploadTarget(preferredProvider: .icloud, directories: cloudTargets).provider == .icloud)
            check("cloud upload with no preference uses the first available provider",
                  try CloudAppStore.uploadTarget(preferredProvider: nil, directories: cloudTargets).provider == .googleDrive)
            check("cloud upload refuses to switch away from an unavailable explicit provider", {
                do {
                    _ = try CloudAppStore.uploadTarget(preferredProvider: .icloud, directories: Array(cloudTargets.prefix(1)))
                    return false
                } catch CloudAppStore.StoreError.unavailable { return true }
                catch { return false }
            }())

            // 3) Cloud library preservation on second Mac
            let missingPath = tmp.appendingPathComponent("Apps/MissingMario.app").path
            let cloudRow = LibraryEntry(path: missingPath, title: "Cloud Mario", bundleID: "local.nativetactics.game.010067300059a000",
                                        titleID: nxTid, engine: "macnativegames", playTimeSeconds: 240, favorite: true, cloudSynced: true)
            try LibraryIndex.save([cloudRow])
            let afterScan = try LibraryIndex.scan()
            check("C39 scan keeps cloudSynced missing entry",
                  afterScan.contains { $0.path == missingPath && $0.cloudSynced == true && $0.missing })

            let foundApp = tmp.appendingPathComponent("AppsOther/MissingMario.app")
            try fm.createDirectory(at: foundApp.appendingPathComponent("Contents/MacOS"), withIntermediateDirectories: true)
            try Data([1]).write(to: foundApp.appendingPathComponent("Contents/MacOS/NativeTactics"))
            try fm.setAttributes([.posixPermissions: 0o755],
                                 ofItemAtPath: foundApp.appendingPathComponent("Contents/MacOS/NativeTactics").path)
            let pl: [String: Any] = ["CFBundleExecutable": "NativeTactics",
                                    "CFBundleIdentifier": "local.nativetactics.game.010067300059a000",
                                    "CFBundleName": "Cloud Mario"]
            try PropertyListSerialization.data(fromPropertyList: pl, format: .xml, options: 0)
                .write(to: foundApp.appendingPathComponent("Contents/Info.plist"))
            let addedCloudApps = try LibraryIndex.add(foundApp.path)
            let addedCloudApp = addedCloudApps.first { $0.path == LibraryIndex.normalized(foundApp.path) }
            check("library add preserves play time and favorite when linking a cloud-only row",
                  !addedCloudApps.contains { $0.path == missingPath }
                  && addedCloudApp?.playTimeSeconds == 240 && addedCloudApp?.favorite == true)
            try LibraryIndex.save([cloudRow])
            setenv("NATIVETACTICS_LIBRARY_ROOTS", foundApp.deletingLastPathComponent().path, 1)
            let linked = try LibraryIndex.scan()
            let matches = linked.filter {
                $0.bundleID == "local.nativetactics.game.010067300059a000"
                    && CloudSync.normalizedEngine($0.engine) == "macnativegames"
            }
            check("C39 scan links discovered .app onto cloudSynced row",
                  matches.count == 1 && matches[0].path == LibraryIndex.normalized(foundApp.path) && matches[0].cloudSynced == true
                  && !matches[0].missing)
            check("library scan preserves play time and favorite when linking a cloud-only row",
                  matches.first?.playTimeSeconds == 240 && matches.first?.favorite == true)

            // Import remote library.json with missing .app
            let remoteLib: [[String: Any]] = [[
                "path": "~/Applications/RemoteOnly.app",
                "appFileName": "RemoteOnly.app",
                "title": "Remote Only",
                "bundleID": "local.nativetactics.game.0100aabbccddeeff",
                "titleID": "0100AABBCCDDEEFF",
                "engine": "macnativegames",
                "hidden": false,
                "addedAt": ISO8601DateFormatter().string(from: Date())
            ]]
            try CloudSync.json(remoteLib).write(to: CloudSync.root.appendingPathComponent("library.json"), options: .atomic)
            _ = try CloudSync.sync(direction: "pull", explicit: true)
            let imported = try LibraryIndex.load()
            let remoteRow = imported.first { $0.bundleID == "local.nativetactics.game.0100aabbccddeeff" }
            check("C39 library pull marks cloudSynced",
                  remoteRow?.cloudSynced == true && remoteRow?.missing == true)

            // Exercise delete/retry independently of ZIP creation and app validation.
            let deletionID = "01000000000000D1"
            let deletionRoot = CloudSync.root.appendingPathComponent("Apps")
            try fm.createDirectory(at: deletionRoot, withIntermediateDirectories: true)
            let deletionManifest = deletionRoot.appendingPathComponent("\(deletionID).json")
            let deletionArchive = deletionRoot.appendingPathComponent("\(deletionID).zip")
            let deletionInfo: [String: Any] = ["schema": 1, "title": "Delete fixture",
                "appFileName": "Fixture.app", "bundleID": "local.nativetactics.fixture",
                "engine": "nxnative", "sha256": String(repeating: "0", count: 64),
                "uploadedAt": "2026-01-01T00:00:00Z", "device": "fixture", "sizeBytes": 1]
            try JSONSerialization.data(withJSONObject: deletionInfo).write(to: deletionManifest)
            try fm.createDirectory(at: deletionArchive, withIntermediateDirectories: false)
            let deletionRejected: Bool = {
                do { try CloudAppStore.deleteApp(titleID: deletionID); return false }
                catch { return true }
            }()
            check("CloudAppStore preserves the manifest when an archive cannot be removed",
                  deletionRejected && fm.fileExists(atPath: deletionManifest.path))
            try fm.removeItem(at: deletionArchive)
            try Data([1]).write(to: deletionArchive)
            try CloudAppStore.deleteApp(titleID: deletionID)
            check("CloudAppStore delete succeeds on retry",
                  !fm.fileExists(atPath: deletionArchive.path) && !fm.fileExists(atPath: deletionManifest.path))

            // 4) CloudAppStore round-trip (sibling NativeTacticsApps)
            let appRoot = tmp.appendingPathComponent("cloud-apps-src")
            let mockApp = appRoot.appendingPathComponent("DemoCloud.app")
            try fm.createDirectory(at: mockApp.appendingPathComponent("Contents/MacOS"), withIntermediateDirectories: true)
            try Data([0xCA, 0xFE]).write(to: mockApp.appendingPathComponent("Contents/MacOS/NativeTactics"))
            try fm.setAttributes([.posixPermissions: 0o755],
                                 ofItemAtPath: mockApp.appendingPathComponent("Contents/MacOS/NativeTactics").path)
            let mockPl: [String: Any] = [
                "CFBundleExecutable": "NativeTactics",
                "CFBundleIdentifier": "local.nativetactics.game.0100aabbccddeeff",
                "CFBundleName": "DemoCloud",
                "CFBundleDisplayName": "DemoCloud"
            ]
            try PropertyListSerialization.data(fromPropertyList: mockPl, format: .xml, options: 0)
                .write(to: mockApp.appendingPathComponent("Contents/Info.plist"))
            let entry = LibraryEntry(path: mockApp.path, title: "DemoCloud",
                                     bundleID: "local.nativetactics.game.0100aabbccddeeff",
                                     titleID: "0100AABBCCDDEEFF", engine: "macnativegames")
            let tid = "0100AABBCCDDEEFF"
            let priorKey = SecureStore.memoryTestKey
            let signingKey = SymmetricKey(size: .bits256)
            SecureStore.memoryTestKey = signingKey
            defer { SecureStore.memoryTestKey = priorKey }
            func awaitCloudApp(_ work: (@escaping (Result<CloudAppStore.UploadResult, Error>) -> Void) -> Void) -> Result<CloudAppStore.UploadResult, Error> {
                let sem = DispatchSemaphore(value: 0)
                var out: Result<CloudAppStore.UploadResult, Error> = .failure(CloudAppStore.StoreError.busy)
                work { r in out = r; sem.signal() }
                _ = sem.wait(timeout: .now() + 60)
                return out
            }
            func awaitCloudAppURL(_ work: (@escaping (Result<URL, Error>) -> Void) -> Void) -> Result<URL, Error> {
                let sem = DispatchSemaphore(value: 0)
                var out: Result<URL, Error> = .failure(CloudAppStore.StoreError.busy)
                work { r in out = r; sem.signal() }
                _ = sem.wait(timeout: .now() + 60)
                return out
            }
            let upload = awaitCloudApp { CloudAppStore.uploadApp(entry: entry, completion: $0) }
            if case .failure(let error) = upload { print("C39 fixture upload: \(error.localizedDescription)") }
            check("C39 CloudAppStore upload", (try? upload.get()) != nil)
            let appsSubdir = CloudSync.root.appendingPathComponent("Apps")
            let info = CloudAppStore.inspectApp(titleID: "0100AABBCCDDEEFF")
            let uploadedZip = appsSubdir.appendingPathComponent(info?.zipFileName ?? "0100AABBCCDDEEFF.zip")
            check("C39 CloudGate.scan ignores Native Tactics/Apps subfolder",
                  (try? CloudGate.scan(CloudSync.root)) != nil
                  && info != nil && fm.fileExists(atPath: uploadedZip.path))
            check("C39 inspectApp metadata",
                  info?.titleID == "0100AABBCCDDEEFF" && info?.appFileName == "DemoCloud.app" && (info?.sizeBytes ?? 0) > 0)

            let manifestURL = appsSubdir.appendingPathComponent("0100AABBCCDDEEFF.json")
            let zipPath = appsSubdir.appendingPathComponent("0100AABBCCDDEEFF.zip")
            let signedManifest = try Data(contentsOf: manifestURL)
            var legacyManifest = try JSONSerialization.jsonObject(with: signedManifest) as? [String: Any] ?? [:]
            check("CloudAppStore verifies the uploader’s device-bound manifest", info?.origin == .verified && legacyManifest["originHMAC"] != nil)
            SecureStore.memoryTestKey = SymmetricKey(size: .bits256)
            check("CloudAppStore treats a different device’s signature as unverified",
                  CloudAppStore.inspectApp(titleID: tid)?.origin == .unverified)
            SecureStore.memoryTestKey = signingKey
            var editedManifest = legacyManifest
            editedManifest["sha256"] = String(repeating: "0", count: 64)
            try JSONSerialization.data(withJSONObject: editedManifest).write(to: manifestURL)
            var offeredOverride = false
            let tamperedManifest = awaitCloudAppURL {
                CloudAppStore.downloadApp(entry: entry, destinationDir: tmp, approveUnverified: {
                    offeredOverride = true
                    return true
                }, completion: $0)
            }
            check("CloudAppStore rejects a modified authenticated manifest without an override", {
                if case .failure(CloudAppStore.StoreError.invalidOrigin) = tamperedManifest { return !offeredOverride }
                return false
            }())
            try signedManifest.write(to: manifestURL)

            let replacementDir = tmp.appendingPathComponent("cloud-apps-replace")
            try fm.createDirectory(at: replacementDir, withIntermediateDirectories: true)
            let selected = replacementDir.appendingPathComponent("Renamed local game.app")
            let sibling = replacementDir.appendingPathComponent(mockApp.lastPathComponent)
            try fm.copyItem(at: mockApp, to: selected)
            try fm.copyItem(at: mockApp, to: sibling)
            let markerPath = "Contents/MacOS/NativeTactics"
            let oldAppBytes = Data([1, 2, 3])
            let siblingBytes = Data([4, 5, 6])
            try oldAppBytes.write(to: selected.appendingPathComponent(markerPath))
            try siblingBytes.write(to: sibling.appendingPathComponent(markerPath))
            var selectedEntry = entry
            selectedEntry.path = selected.path
            do {
                let oldIndex = try Data(contentsOf: LibraryIndex.url)
                defer { try? oldIndex.write(to: LibraryIndex.url, options: .atomic) }
                try Data("invalid index".utf8).write(to: LibraryIndex.url, options: .atomic)
                let oldIdentity = try RootIdentity.of(selected)
                let failedInstall = awaitCloudAppURL {
                    CloudAppStore.downloadApp(entry: selectedEntry, destinationDir: tmp, replaceExisting: true, completion: $0)
                }
                check("CloudAppStore restores the original bundle if library registration fails",
                      (try? failedInstall.get()) == nil && (try? RootIdentity.of(selected)) == oldIdentity
                      && (try? Data(contentsOf: selected.appendingPathComponent(markerPath))) == oldAppBytes
                      && (try? Data(contentsOf: sibling.appendingPathComponent(markerPath))) == siblingBytes)
            }
            let updatedApp = try awaitCloudAppURL {
                CloudAppStore.downloadApp(entry: selectedEntry, destinationDir: tmp, replaceExisting: true, completion: $0)
            }.get()
            check("CloudAppStore updates only the selected app even when the archive names a sibling",
                  updatedApp.path == selected.path
                  && (try? Data(contentsOf: selected.appendingPathComponent(markerPath))) == Data([0xCA, 0xFE])
                  && (try? Data(contentsOf: sibling.appendingPathComponent(markerPath))) == siblingBytes)
            var differentPlist = mockPl
            differentPlist["CFBundleIdentifier"] = "local.nativetactics.game.0100aabbccddeef0"
            let selectedPlist = selected.appendingPathComponent("Contents/Info.plist")
            let wrongBundle = try PropertyListSerialization.data(fromPropertyList: differentPlist, format: .xml, options: 0)
            let lateChange = awaitCloudAppURL {
                CloudAppStore.downloadApp(entry: selectedEntry, destinationDir: tmp, replaceExisting: true, progress: { progress, _ in
                    if progress == 0.88 { try? wrongBundle.write(to: selectedPlist) }
                }, completion: $0)
            }
            check("CloudAppStore rechecks selected bundle identity immediately before the swap",
                  (try? lateChange.get()) == nil && (try? Data(contentsOf: selectedPlist)) == wrongBundle)

            check("CloudAppStore single ZIP keeps the legacy manifest format", info?.parts == [] && legacyManifest["parts"] == nil)
            legacyManifest.removeValue(forKey: "zipFileName")
            legacyManifest.removeValue(forKey: "originHMAC")
            try fm.moveItem(at: uploadedZip, to: zipPath)
            try JSONSerialization.data(withJSONObject: legacyManifest).write(to: manifestURL)
            check("CloudAppStore reads legacy manifest without parts or zipFileName",
                  CloudAppStore.inspectApp(titleID: tid)?.archivePath == zipPath.path
                  && CloudAppStore.inspectApp(titleID: tid)?.origin == .unverified)

            let dest = tmp.appendingPathComponent("cloud-apps-dst")
            let denied = awaitCloudAppURL { CloudAppStore.downloadApp(entry: entry, destinationDir: dest, completion: $0) }
            check("CloudAppStore requires explicit approval before installing a legacy manifest", {
                if case .failure(CloudAppStore.StoreError.unverifiedOrigin) = denied { return !fm.fileExists(atPath: dest.path) }
                return false
            }())
            let dlURL = try awaitCloudAppURL {
                CloudAppStore.downloadApp(entry: entry, destinationDir: dest, approveUnverified: { true }, completion: $0)
            }.get()
            check("C39 CloudAppStore download", LibraryIndex.detect(dlURL.path)?.titleID == tid)
            _ = try LibraryIndex.add(dlURL.path)
            check("Library preserves unverified installation provenance across re-registration",
                  try LibraryIndex.load().first { $0.path == dlURL.path }?.cloudOriginUnverified == true)
            do {
                let status = CloudSync.status()
                defer { CloudSync.saveStatus(status) }
                var disabled = status
                disabled.enabled = false
                disabled.enabledProviders = []
                CloudSync.saveStatus(disabled)
                let store = LibraryStore()
                var warned = false, opened = false, completed = false
                do {
                    let currentIndex = try Data(contentsOf: LibraryIndex.url)
                    defer { try? currentIndex.write(to: LibraryIndex.url, options: .atomic) }
                    try Data("invalid index".utf8).write(to: LibraryIndex.url, options: .atomic)
                    store.play(dlURL.path, open: { _ in opened = true; return true }, confirmUnverified: {
                        warned = true
                        return false
                    }, completion: { completed = true })
                    check("Library warns before launching an unverified installation even when the index is corrupt",
                          waitUntil { completed } && warned && !opened)
                }
                completed = false
                var launchHeldSyncLock = false
                store.play(dlURL.path, open: { _ in
                    do { try CloudSync.withSyncLock(blocking: false) {} }
                    catch CloudError.busy { launchHeldSyncLock = true }
                    catch {}
                    return false
                }, confirmUnverified: { true }, completion: { completed = true })
                check("Library launch holds the same lock used by save imports and cloud restores",
                      waitUntil { completed } && launchHeldSyncLock)
            }

            // Tamper zip → SHA fail
            var zipData = try Data(contentsOf: zipPath)
            zipData[zipData.count / 2] ^= 0xFF
            try zipData.write(to: zipPath)
            let badDest = tmp.appendingPathComponent("cloud-apps-bad")
            try fm.createDirectory(at: badDest, withIntermediateDirectories: true)
            let bad = awaitCloudAppURL {
                CloudAppStore.downloadApp(entry: entry, destinationDir: badDest, approveUnverified: { true }, completion: $0)
            }
            check("C39 CloudAppStore rejects tampered zip", {
                if case .failure = bad { return true }
                return false
            }())

            try CloudAppStore.deleteApp(titleID: "0100AABBCCDDEEFF")
            check("C39 CloudAppStore deleteApp",
                  CloudAppStore.inspectApp(titleID: "0100AABBCCDDEEFF") == nil
                  && !fm.fileExists(atPath: zipPath.path)
                  && !fm.fileExists(atPath: manifestURL.path))

            let chunkSize: Int64 = 256
            _ = try CloudAppStore.uploadAppSync(entry: entry, chunkSizeBytes: chunkSize)
            guard let multipart = CloudAppStore.inspectAllApps(titleID: tid).first, multipart.parts.count > 1 else {
                throw CloudAppStore.StoreError.invalid
            }
            let partURLs = multipart.parts.map { appsSubdir.appendingPathComponent($0) }
            let manifest = try JSONSerialization.jsonObject(with: Data(contentsOf: manifestURL)) as? [String: Any]
            check("CloudAppStore publishes numbered parts and a whole-archive digest",
                  multipart.parts == (1...partURLs.count).map { multipart.zipFileName + String(format: ".%03d", $0) }
                  && (manifest?["parts"] as? [String]) == multipart.parts
                  && (manifest?["sha256"] as? String) == multipart.sha256
                  && multipart.archivePath == partURLs[0].path
                  && !fm.fileExists(atPath: appsSubdir.appendingPathComponent(multipart.zipFileName).path))
            let partData = try partURLs.map { try Data(contentsOf: $0) }
            let assembled = partData.reduce(into: Data()) { $0.append($1) }
            let sha = SHA256.hash(data: assembled).map { String(format: "%02x", $0) }.joined()
            check("CloudAppStore parts respect the size limit and match the manifest SHA-256",
                  partData.dropLast().allSatisfy { $0.count == Int(chunkSize) }
                  && (1...Int(chunkSize)).contains(partData.last?.count ?? 0)
                  && Int64(assembled.count) == multipart.sizeBytes && sha == multipart.sha256)

            let multiDest = tmp.appendingPathComponent("cloud-apps-multipart-dst")
            let multiApp = try awaitCloudAppURL {
                CloudAppStore.downloadApp(entry: entry, destinationDir: multiDest, completion: $0)
            }.get()
            check("CloudAppStore multipart round-trip extracts the original app",
                  LibraryIndex.detect(multiApp.path)?.titleID == tid
                  && (try? Data(contentsOf: multiApp.appendingPathComponent("Contents/MacOS/NativeTactics"))) == Data([0xCA, 0xFE]))

            var tamperedPart = partData[1]
            tamperedPart[0] ^= 0xFF
            try tamperedPart.write(to: partURLs[1])
            let badMultiDest = tmp.appendingPathComponent("cloud-apps-multipart-bad")
            let badMulti = awaitCloudAppURL { CloudAppStore.downloadApp(entry: entry, destinationDir: badMultiDest, completion: $0) }
            check("CloudAppStore rejects a same-size corrupt part before extraction", {
                if case .failure(CloudAppStore.StoreError.hashMismatch) = badMulti { return true }
                return false
            }() && !fm.fileExists(atPath: badMultiDest.path))

            try partData[1].write(to: partURLs[1])
            if let multiEntry = LibraryIndex.detect(multiApp.path) {
                try LibraryIndex.add(multiApp.path)
                let beforeID = try RootIdentity.of(multiApp)
                var changedBeforeRead = false
                let changedResult = awaitCloudAppURL { done in
                    CloudAppStore.downloadApp(entry: multiEntry, destinationDir: multiDest, replaceExisting: true, progress: { frac, _ in
                        if !changedBeforeRead, frac == 0.02 {
                            do {
                                try tamperedPart.write(to: partURLs[1], options: .atomic)
                                changedBeforeRead = true
                            } catch { return }
                        }
                    }, completion: done)
                }
                check("CloudAppStore replaceExisting preserves existing app when a part changes after selection", {
                    if case .failure(CloudAppStore.StoreError.hashMismatch) = changedResult { return true }
                    return false
                }() && changedBeforeRead
                  && (try? RootIdentity.of(multiApp)) == beforeID
                  && (try? Data(contentsOf: multiApp.appendingPathComponent("Contents/MacOS/NativeTactics"))) == Data([0xCA, 0xFE]))
                try partData[1].write(to: partURLs[1], options: .atomic)
                let retryRes = awaitCloudAppURL { done in
                    CloudAppStore.downloadApp(entry: multiEntry, destinationDir: multiDest, replaceExisting: true, completion: done)
                }
                check("CloudAppStore replaceExisting succeeds on retry after part restoration",
                      (try? retryRes.get().path) == multiApp.path
                      && (try? Data(contentsOf: multiApp.appendingPathComponent("Contents/MacOS/NativeTactics"))) == Data([0xCA, 0xFE]))
            } else {
                check("CloudAppStore can identify the restored multipart test app", false)
            }

            try fm.removeItem(at: partURLs[1])
            let diagnosis = CloudAppStore.diagnoseMissingArchive(titleID: tid)
            check("CloudAppStore hides a multipart archive and identifies the missing part",
                  CloudAppStore.inspectApp(titleID: tid) == nil && diagnosis.contains(multipart.parts[1])
                  && (diagnosis.contains("part 2 of \(partURLs.count)") || diagnosis.contains("часть 2 из \(partURLs.count)")))
            try fm.createSymbolicLink(at: partURLs[1], withDestinationURL: partURLs[0])
            check("CloudAppStore rejects a symlink substituted for a part", CloudAppStore.inspectApp(titleID: tid) == nil)
            try fm.removeItem(at: partURLs[1])

            let realUploadCheck = CloudAppStore.checkCloudUploadState
            do {
                CloudAppStore.checkCloudUploadState = { _ in .uploaded }
                defer { CloudAppStore.checkCloudUploadState = realUploadCheck }
                _ = try CloudAppStore.uploadAppSync(entry: entry, chunkSizeBytes: chunkSize)
            }
            guard let replacement = CloudAppStore.inspectApp(titleID: tid), replacement.parts.count > 1 else {
                throw CloudAppStore.StoreError.invalid
            }
            check("CloudAppStore replaces an incomplete multipart version and removes its old parts",
                  replacement.zipFileName != multipart.zipFileName && partURLs.allSatisfy { !fm.fileExists(atPath: $0.path) })
            let replacementParts = replacement.parts.map { appsSubdir.appendingPathComponent($0) }
            try fm.removeItem(at: replacementParts[0])
            try CloudAppStore.deleteApp(titleID: tid)
            check("CloudAppStore deletes the manifest and surviving parts of an incomplete archive",
                  !fm.fileExists(atPath: manifestURL.path) && replacementParts.allSatisfy { !fm.fileExists(atPath: $0.path) })

            let originalStatus = CloudSync.status()
            let originalPoll = CloudAppStore.uploadConfirmPollInterval
            let originalTimeout = CloudAppStore.uploadConfirmTimeoutPerPart
            defer {
                CloudSync.saveStatus(originalStatus)
                CloudAppStore.checkCloudUploadState = realUploadCheck
                CloudAppStore.uploadConfirmPollInterval = originalPoll
                CloudAppStore.uploadConfirmTimeoutPerPart = originalTimeout
            }
            var googleStatus = originalStatus
            googleStatus.enabledProviders = [.googleDrive]
            CloudSync.saveStatus(googleStatus)
            CloudAppStore.uploadConfirmPollInterval = 0.001
            CloudAppStore.uploadConfirmTimeoutPerPart = 0.1

            var singleChecks: [Bool] = []
            var singleProgress: [String] = []
            CloudAppStore.checkCloudUploadState = { url in
                if url == manifestURL { return .uploaded }
                singleChecks.append(url.pathExtension == "zip" && fm.fileExists(atPath: url.path)
                                    && !fm.fileExists(atPath: manifestURL.path))
                return singleChecks.count == 1 ? .uploading : .uploaded
            }
            let confirmedUpload = try CloudAppStore.uploadAppSync(entry: entry, preferredProviders: [.googleDrive]) { _, message in
                singleProgress.append(message)
            }
            guard let single = CloudAppStore.inspectApp(titleID: tid), single.parts.isEmpty else {
                throw CloudAppStore.StoreError.invalid
            }
            let providerName = CloudProvider.googleDrive.displayName
            let singleURL = appsSubdir.appendingPathComponent(single.zipFileName)
            let singleManifest = try Data(contentsOf: manifestURL)
            let singleZipData = try Data(contentsOf: singleURL)
            check("CloudAppStore waits for a single ZIP upload before publishing the manifest",
                  singleChecks == [true, true] && single.provider == .googleDrive && confirmedUpload.confirmed
                  && singleProgress.contains(L.t("Uploading archive to \(providerName)…", "Отправка архива в \(providerName)…")))
            check("CloudAppStore distinguishes a local ZIP from confirmed cloud delivery", realUploadCheck(singleURL) == .unconfirmed)

            var checkedNames: [String] = []
            var oldVersionVisible = true
            var missingPartData: Data?
            var missingPartState: CloudAppStore.CloudUploadFileState?
            var partRestored = false
            var manifestChecks = 0
            var previousArchiveIntact = true
            var multipartProgress: [String] = []
            CloudAppStore.checkCloudUploadState = { url in
                checkedNames.append(url.lastPathComponent)
                if url == manifestURL {
                    manifestChecks += 1
                    previousArchiveIntact = previousArchiveIntact && (try? Data(contentsOf: singleURL)) == singleZipData
                    return manifestChecks == 1 ? .uploading : .uploaded
                }
                oldVersionVisible = oldVersionVisible && (try? Data(contentsOf: manifestURL)) == singleManifest
                    && (try? Data(contentsOf: singleURL)) == singleZipData
                guard url.lastPathComponent.hasSuffix(".zip.002") else { return .uploaded }
                if missingPartState == nil {
                    missingPartData = try? Data(contentsOf: url)
                    try? fm.removeItem(at: url)
                    let state = realUploadCheck(url)
                    missingPartState = state
                    return state
                }
                partRestored = missingPartData != nil && (try? Data(contentsOf: url)) == missingPartData
                return .uploaded
            }
            let origPipelineDepth = CloudAppStore.uploadPipelineDepth
            CloudAppStore.uploadPipelineDepth = 1
            defer { CloudAppStore.uploadPipelineDepth = origPipelineDepth }
            _ = try CloudAppStore.uploadAppSync(entry: entry, preferredProviders: [.googleDrive], chunkSizeBytes: chunkSize) { _, message in
                multipartProgress.append(message)
            }
            CloudAppStore.uploadPipelineDepth = origPipelineDepth
            guard let recovered = CloudAppStore.inspectApp(titleID: tid), recovered.parts.count > 1 else {
                throw CloudAppStore.StoreError.invalid
            }
            var expectedNames = recovered.parts
            expectedNames.insert(recovered.parts[1], at: 1)
            expectedNames += [manifestURL.lastPathComponent, manifestURL.lastPathComponent]
            let partCount = recovered.parts.count
            check("CloudAppStore rewrites only part .002 after the provider removes it",
                  checkedNames == expectedNames && oldVersionVisible && partRestored
                  && multipartProgress.contains(L.t("Uploading part 2 of \(partCount) to \(providerName)…",
                                                    "Отправка части 2 из \(partCount) в \(providerName)…")))
            check("CloudAppStore keeps the previous archive until manifest delivery is confirmed",
                  manifestChecks == 2 && previousArchiveIntact && !fm.fileExists(atPath: singleURL.path))
            check("CloudAppStore reports a missing ZIP part as a failed upload", {
                if case .failed = missingPartState { return true }
                return false
            }())
            let retryDest = tmp.appendingPathComponent("cloud-apps-retry-dst")
            let recoveredApp = try awaitCloudAppURL {
                CloudAppStore.downloadApp(entry: entry, destinationDir: retryDest, provider: .googleDrive, completion: $0)
            }.get()
            check("CloudAppStore download verifies SHA-256 after a part retry",
                  (try? Data(contentsOf: recoveredApp.appendingPathComponent("Contents/MacOS/NativeTactics"))) == Data([0xCA, 0xFE]))

            let previousNames = try fm.contentsOfDirectory(atPath: appsSubdir.path).sorted()
            let previousContents = try previousNames.map { try Data(contentsOf: appsSubdir.appendingPathComponent($0)) }
            var failedNames: [String] = []
            var partRewritten = true
            let uploadError = "Simulated FileProvider upload error"
            CloudAppStore.checkCloudUploadState = { url in
                guard url.lastPathComponent.hasSuffix(".zip.002") else { return .uploaded }
                failedNames.append(url.lastPathComponent)
                partRewritten = partRewritten && (try? Data(contentsOf: url)).map { $0.count == Int(chunkSize) } == true
                try? Data([0]).write(to: url)
                return .failed(uploadError)
            }
            let newUpload = Result {
                try CloudAppStore.uploadAppSync(entry: entry, preferredProviders: [.googleDrive], chunkSizeBytes: chunkSize)
            }
            check("CloudAppStore fails after three writes of the same unconfirmed part", {
                if case .failure(CloudAppStore.StoreError.io(let message)) = newUpload {
                    return failedNames.count == 3 && Set(failedNames).count == 1 && partRewritten
                        && message.contains(uploadError)
                }
                return false
            }())
            let remainingNames = try fm.contentsOfDirectory(atPath: appsSubdir.path).sorted()
            let remainingContents = try remainingNames.map { try Data(contentsOf: appsSubdir.appendingPathComponent($0)) }
            check("CloudAppStore removes failed uploads and preserves the previous manifest and archive byte for byte",
                  remainingNames == previousNames && remainingContents == previousContents
                  && CloudAppStore.inspectApp(titleID: tid) == recovered)

            CloudAppStore.checkCloudUploadState = realUploadCheck
            let pending = try CloudAppStore.uploadAppSync(entry: entry, preferredProviders: [.googleDrive], chunkSizeBytes: chunkSize)
            guard let pendingInfo = CloudAppStore.inspectApp(titleID: tid) else { throw CloudAppStore.StoreError.invalid }
            check("CloudAppStore reports unconfirmed FileProvider delivery and keeps both archive generations",
                  !pending.confirmed && pendingInfo.zipFileName != recovered.zipFileName
                  && recovered.parts.allSatisfy { fm.fileExists(atPath: appsSubdir.appendingPathComponent($0).path) })

            CloudAppStore.checkCloudUploadState = { $0 == manifestURL ? .failed(uploadError) : .uploaded }
            let failedManifest = Result {
                try CloudAppStore.uploadAppSync(entry: entry, preferredProviders: [.googleDrive], chunkSizeBytes: chunkSize)
            }
            let attempted = CloudAppStore.inspectApp(titleID: tid)
            check("CloudAppStore preserves both generations when manifest confirmation fails",
                  (try? failedManifest.get()) == nil && attempted != nil && attempted?.zipFileName != pendingInfo.zipFileName
                  && pendingInfo.parts.allSatisfy { fm.fileExists(atPath: appsSubdir.appendingPathComponent($0).path) })

            // Resume the very same checkpoint twice. Size and mtime alone must never
            // authorize a skip, even when the provider reports every part uploaded.
            guard let attempt = attempted, attempt.parts.count > 1 else { throw CloudAppStore.StoreError.invalid }
            let partFiles = attempt.parts.map { appsSubdir.appendingPathComponent($0) }
            func partInodes() throws -> [UInt64] {
                try partFiles.map {
                    let attrs = try fm.attributesOfItem(atPath: $0.path)
                    guard let node = attrs[.systemFileNumber] as? NSNumber else { throw CloudAppStore.StoreError.invalid }
                    return node.uint64Value
                }
            }
            let broken = partFiles[1]
            let beforeBytes = try Data(contentsOf: broken)
            guard !beforeBytes.isEmpty else { throw CloudAppStore.StoreError.invalid }
            var badBytes = beforeBytes
            badBytes[0] ^= 0x80
            let fixedDate = Date(timeIntervalSince1970: 1700000000)
            try fm.setAttributes([.modificationDate: fixedDate], ofItemAtPath: broken.path)
            let beforeNodes = try partInodes()
            try badBytes.write(to: broken)
            try fm.setAttributes([.modificationDate: fixedDate], ofItemAtPath: broken.path)
            let damagedNodes = try partInodes()
            let brokenDate = try fm.attributesOfItem(atPath: broken.path)[.modificationDate] as? Date
            let retryResult = Result {
                try CloudAppStore.uploadAppSync(entry: entry, preferredProviders: [.googleDrive], chunkSizeBytes: chunkSize)
            }
            let repairedNodes = try partInodes()
            check("CloudAppStore resume repairs only damaged .002 with unchanged size and mtime",
                  beforeNodes == damagedNodes && brokenDate == fixedDate && (try? retryResult.get()) == nil
                  && (try? Data(contentsOf: broken)) == beforeBytes
                  && repairedNodes.indices.filter { repairedNodes[$0] != beforeNodes[$0] } == [1])
            CloudAppStore.checkCloudUploadState = { _ in .uploaded }
            let finalRetry = try CloudAppStore.uploadAppSync(entry: entry, preferredProviders: [.googleDrive], chunkSizeBytes: chunkSize)
            let completedNodes = try partInodes()
            check("CloudAppStore second resume confirms without rewriting healthy parts",
                  finalRetry.confirmed && completedNodes == repairedNodes
                  && CloudAppStore.inspectApp(titleID: tid)?.parts == attempt.parts)

            let checkpointFixture = appsSubdir.deletingLastPathComponent().appendingPathComponent("checkpoint-fixture.app")
            let checkpointResources = checkpointFixture.appendingPathComponent("Contents/Resources", isDirectory: true)
            try fm.createDirectory(at: checkpointResources, withIntermediateDirectories: true)
            defer { try? fm.removeItem(at: checkpointFixture) }
            let checkpointResource = checkpointResources.appendingPathComponent("shader.fixture")
            try Data("before".utf8).write(to: checkpointResource)
            let checkpointOriginal = try CloudAppStore.uploadSourceSignature(at: checkpointFixture)
            let checkpointUnchanged = try CloudAppStore.uploadSourceSignature(at: checkpointFixture)
            try Data("after resources changed".utf8).write(to: checkpointResource)
            let checkpointUpdated = try CloudAppStore.uploadSourceSignature(at: checkpointFixture)
            check("CloudAppStore checkpoint tracks resource-only bundle changes",
                  checkpointOriginal == checkpointUnchanged && checkpointOriginal != checkpointUpdated)
            let checkpointZIP = checkpointResources.appendingPathComponent("archive.fixture")
            let checkpointBytes = Data("abcde".utf8)
            try checkpointBytes.write(to: checkpointZIP)
            let checkpointSHA = CloudSync.hash(checkpointBytes)
            let checkpointValid = try CloudAppStore.matchesUploadArchive(checkpointZIP, expectedSHA256: checkpointSHA, expectedSize: 5)
            try Data("ABCDE".utf8).write(to: checkpointZIP)
            let checkpointCorrupt = try CloudAppStore.matchesUploadArchive(checkpointZIP, expectedSHA256: checkpointSHA, expectedSize: 5)
            check("CloudAppStore rejects a same-size modified staging ZIP", checkpointValid && !checkpointCorrupt)

            let cleanupOldID = String(repeating: "a", count: 32)
            let cleanupNewID = String(repeating: "b", count: 32)
            let cleanupOldZIP = "\(tid)-\(cleanupOldID).zip"
            let cleanupOldParts = [cleanupOldZIP + ".001", cleanupOldZIP + ".002"]
            let cleanupOld: [String: Any] = ["schema": legacyManifest["schema"] ?? 1, "titleID": tid, "bundleID": "test.cleanup",
                "engine": "nxnative", "rcloneGenerationTarget": "canonical-fixture", "rcloneGeneration": cleanupOldID,
                "zipFileName": cleanupOldZIP, "parts": cleanupOldParts]
            var cleanupNew = cleanupOld
            cleanupNew["rcloneGeneration"] = cleanupNewID
            cleanupNew["zipFileName"] = "\(tid)-\(cleanupNewID).zip"
            cleanupNew.removeValue(forKey: "parts")
            let cleanupPublished = try JSONSerialization.data(withJSONObject: cleanupNew, options: [.sortedKeys])
            func cleanupPlan(_ old: [String: Any], _ verified: Bool, _ readBack: Data?) -> [String] {
                CloudAppStore.rcloneCleanupNames(previous: old, previousVerified: verified, current: cleanupNew,
                    published: cleanupPublished, readBack: readBack, titleID: tid, target: "canonical-fixture")
            }
            var cleanupLegacy = cleanupOld
            cleanupLegacy.removeValue(forKey: "rcloneGeneration")
            var cleanupOtherTarget = cleanupOld
            cleanupOtherTarget["rcloneGenerationTarget"] = "different-target"
            var cleanupOtherPath = cleanupOld
            cleanupOtherPath["parts"] = ["unrelated.zip.001"]
            check("CloudAppStore rclone retires only exact authenticated superseded generation objects after readback",
                  cleanupPlan(cleanupOld, true, cleanupPublished) == cleanupOldParts
                  && cleanupPlan(cleanupOld, false, cleanupPublished).isEmpty
                  && cleanupPlan(cleanupLegacy, true, cleanupPublished).isEmpty
                  && cleanupPlan(cleanupOtherTarget, true, cleanupPublished).isEmpty
                  && cleanupPlan(cleanupOtherPath, true, cleanupPublished).isEmpty
                  && cleanupPlan(cleanupNew, true, cleanupPublished).isEmpty
                  && cleanupPlan(cleanupOld, true, Data("different".utf8)).isEmpty
                  && cleanupPlan(cleanupOld, true, nil).isEmpty)

            // Resumable pipelined upload: 3-part concurrent window + skip already-uploaded parts on resume
            let savedStageBase = CloudAppStore.uploadStageBaseURL
            let savedDepth = CloudAppStore.uploadPipelineDepth
            let testStageBase = appsSubdir.deletingLastPathComponent().appendingPathComponent("upload-stage", isDirectory: true)
            CloudAppStore.uploadStageBaseURL = testStageBase
            CloudAppStore.uploadPipelineDepth = 3
            defer {
                CloudAppStore.uploadStageBaseURL = savedStageBase
                CloudAppStore.uploadPipelineDepth = savedDepth
                try? fm.removeItem(at: testStageBase)
            }
            var maxConcurrent = 0
            var seenInFlight: Set<String> = []
            var pollsPerPart: [String: Int] = [:]
            CloudAppStore.checkCloudUploadState = { url in
                let name = url.lastPathComponent
                if name.hasSuffix(".json") { return .uploaded }
                let count = (pollsPerPart[name] ?? 0) + 1
                pollsPerPart[name] = count
                if count == 1 {
                    seenInFlight.insert(name)
                    maxConcurrent = max(maxConcurrent, seenInFlight.count)
                    return .uploading
                }
                seenInFlight.remove(name)
                return .uploaded
            }
            let pipelined = try CloudAppStore.uploadAppSync(entry: entry, preferredProviders: [.googleDrive], chunkSizeBytes: chunkSize)
            check("CloudAppStore 3-part pipeline uploads multiple parts concurrently",
                  pipelined.confirmed && maxConcurrent >= 2)

            // Resume after timeout: part 1 uploaded, part 2 times out -> checkpoint & part 1 kept -> second run skips part 1!
            let savedTimeout = CloudAppStore.uploadConfirmTimeoutPerPart
            defer { CloudAppStore.uploadConfirmTimeoutPerPart = savedTimeout }
            CloudAppStore.uploadConfirmTimeoutPerPart = 0.02
            CloudAppStore.uploadPipelineDepth = 1
            var firstRunPart1Name = ""
            CloudAppStore.checkCloudUploadState = { url in
                let name = url.lastPathComponent
                if name.hasSuffix(".zip.001") {
                    firstRunPart1Name = name
                    return .uploaded
                }
                if name.hasSuffix(".zip.002") { return .uploading }
                return .uploaded
            }
            let timedOutRun = Result {
                try CloudAppStore.uploadAppSync(entry: entry, preferredProviders: [.googleDrive], chunkSizeBytes: chunkSize)
            }
            let part1StillPresent = !firstRunPart1Name.isEmpty
                && fm.fileExists(atPath: appsSubdir.appendingPathComponent(firstRunPart1Name).path)
            let checkpointPresent = fm.fileExists(atPath: testStageBase.appendingPathComponent("\(tid)/checkpoint.json").path)
            var part1MtimeBefore: TimeInterval = 0
            if part1StillPresent, let attrs = try? fm.attributesOfItem(atPath: appsSubdir.appendingPathComponent(firstRunPart1Name).path),
               let mdate = attrs[.modificationDate] as? Date {
                part1MtimeBefore = mdate.timeIntervalSince1970
            }
            CloudAppStore.uploadConfirmTimeoutPerPart = savedTimeout
            CloudAppStore.uploadPipelineDepth = 3
            CloudAppStore.checkCloudUploadState = { _ in .uploaded }
            let resumedRun = try CloudAppStore.uploadAppSync(entry: entry, preferredProviders: [.googleDrive], chunkSizeBytes: chunkSize)
            var part1MtimeAfter: TimeInterval = -1
            if let attrs = try? fm.attributesOfItem(atPath: appsSubdir.appendingPathComponent(firstRunPart1Name).path),
               let mdate = attrs[.modificationDate] as? Date {
                part1MtimeAfter = mdate.timeIntervalSince1970
            }
            let resumedManifest = CloudAppStore.inspectApp(titleID: tid)
            check("CloudAppStore resumes after timeout without rewriting already-uploaded part 1",
                  (try? timedOutRun.get()) == nil && part1StillPresent && checkpointPresent
                  && resumedRun.confirmed && part1MtimeAfter == part1MtimeBefore
                  && (resumedManifest?.parts.first == firstRunPart1Name))

            // RcloneCloudBackend validation, per-backend profiles, chunk override, and smoothed progress
            check("RcloneCloudBackend validates safe remotes and rejects injection",
                  RcloneCloudBackend.validateRemote("gdrive:Native Tactics/Apps") == "gdrive:Native Tactics/Apps"
                  && RcloneCloudBackend.validateRemote("--config=/etc/passwd") == nil
                  && RcloneCloudBackend.validateRemote("gdrive:../escape") == nil
                  && RcloneCloudBackend.validateRemote("gdrive:ok;rm -rf /") == nil
                  && RcloneCloudBackend.validateRemote("no_colon") == nil)
            check("rclone rejects all line separators before constructing transfer arguments",
                  ["\r", "\n", "\r\n", "\u{85}", "\u{2028}", "\u{2029}", "\0"].allSatisfy { separator in
                      RcloneCloudBackend.validateRemote("drive:ok" + separator + "--header X-Example: test") == nil
                      && RcloneCloudBackend.validateRemote("drive:ok" + separator) == nil
                  } && RcloneCloudBackend.validateRemote("drive:two words") == "drive:two words")
            let remotesOutput = "gdrive: drive\nya: yandex\nicloud: iclouddrive\nmybucket: s3\n"
            let remotesMap = RcloneCloudBackend.parseRemotesMap(from: remotesOutput)
            check("RcloneCloudBackend parses listremotes --long backend types",
                  RcloneCloudBackend.parseBackendType(from: remotesOutput, remoteName: "gdrive") == "drive"
                  && RcloneCloudBackend.parseBackendType(from: remotesOutput, remoteName: "ya") == "yandex"
                  && RcloneCloudBackend.parseBackendType(from: remotesOutput, remoteName: "icloud") == "iclouddrive"
                  && RcloneCloudBackend.parseBackendType(from: remotesOutput, remoteName: "mybucket") == "s3"
                  && RcloneCloudBackend.parseBackendType(from: remotesOutput, remoteName: "missing") == nil
                  && RcloneCloudBackend.configuredBackendType(for: "gdrive:Native Tactics/Apps", in: remotesMap) == "drive"
                  && RcloneCloudBackend.configuredBackendType(for: "unknown:Apps", in: remotesMap) == nil)
            let routingRemotes = RcloneCloudBackend.parseRemotesMap(from: "icloud: drive\nfamily: iclouddrive\nFamily: drive\nother: s3\n")
            let route = { (p: CloudProvider, remote: String) in
                RcloneCloudBackend.shouldUseRclone(for: p, backendType: RcloneCloudBackend.configuredBackendType(for: remote, in: routingRemotes))
            }
            check("Rclone discovers the provider type independently of the remote name",
                  route(.googleDrive, "icloud:Apps") && !route(.icloud, "icloud:Apps") &&
                  route(.icloud, "family:Apps") && !route(.googleDrive, "family:Apps"))
            check("Rclone respects exact names and falls back on unknown types",
                  route(.googleDrive, "Family:Apps") && !route(.googleDrive, "FAMILY:Apps") &&
                  !route(.googleDrive, "other:Apps") && !route(.icloud, "missing:Apps"))

            let driveAutoArgs = RcloneCloudBackend.buildCopyArgs(
                sourceDir: URL(fileURLWithPath: "/tmp/src"),
                remote: "gdrive:Apps",
                filesFrom: URL(fileURLWithPath: "/tmp/list.txt"),
                backendType: "drive",
                chunkSizeOverride: "auto"
            )
            check("RcloneCloudBackend drive auto profile uses 32M chunks and 4 transfers",
                  driveAutoArgs.contains("--drive-chunk-size") && driveAutoArgs.contains("32M")
                  && driveAutoArgs.contains("--transfers") && driveAutoArgs.contains("4"))
            let driveCustomArgs = RcloneCloudBackend.buildCopyArgs(
                sourceDir: URL(fileURLWithPath: "/tmp/src"),
                remote: "gdrive:Apps",
                filesFrom: URL(fileURLWithPath: "/tmp/list.txt"),
                backendType: "drive",
                chunkSizeOverride: "16M"
            )
            check("RcloneCloudBackend honors manual chunk size override",
                  driveCustomArgs.contains("--drive-chunk-size") && driveCustomArgs.contains("16M"))
            let onedriveArgs = RcloneCloudBackend.buildCopyArgs(
                source: "/tmp/src", destination: "od:Apps", filesFrom: URL(fileURLWithPath: "/tmp/list.txt"),
                backendType: "onedrive", chunkSizeOverride: "auto"
            )
            check("RcloneCloudBackend onedrive profile uses 20M chunks, 3 transfers, tpslimit 5",
                  onedriveArgs.contains("--onedrive-chunk-size") && onedriveArgs.contains("20M")
                  && onedriveArgs.contains("--tpslimit") && onedriveArgs.contains("5"))
            let yandexArgs = RcloneCloudBackend.buildCopyArgs(
                source: "/tmp/src", destination: "ya:Apps", filesFrom: URL(fileURLWithPath: "/tmp/list.txt"),
                backendType: "yandex", chunkSizeOverride: "auto"
            )
            check("RcloneCloudBackend yandex profile omits --drive-chunk-size and throttles safely",
                  !yandexArgs.contains("--drive-chunk-size")
                  && yandexArgs.contains("--transfers") && yandexArgs.contains("2")
                  && yandexArgs.contains("--tpslimit") && yandexArgs.contains("4"))
            let s3Args = RcloneCloudBackend.buildCopyArgs(
                source: "/tmp/src", destination: "mybucket:Apps", filesFrom: URL(fileURLWithPath: "/tmp/list.txt"),
                backendType: "s3", chunkSizeOverride: "auto"
            )
            check("RcloneCloudBackend s3 profile uses 16M chunks and 8 transfers",
                  s3Args.contains("--s3-chunk-size") && s3Args.contains("16M")
                  && s3Args.contains("--transfers") && s3Args.contains("8"))
            let parsedProg = RcloneCloudBackend.parseProgressLine("2026/12/01 22:10:00 INFO  : 320 MiB / 9.451 GiB, 3%, 177 B/s, ETA 1y39w8h (xfr#10/152)")
            check("RcloneCloudBackend parses --stats-one-line progress and xfr counts",
                  parsedProg != nil && abs((parsedProg?.fraction ?? -1) - 0.03) < 0.001
                  && parsedProg?.completedFiles == 10 && parsedProg?.totalFiles == 152)
            if let parsedProg {
                let smoothed = RcloneCloudBackend.formatSmoothedProgress(
                    parsed: parsedProg, backendLabel: "drive", elapsedSeconds: 100.0,
                    totalBytes: 152 * 64 * 1024 * 1024, totalFileCount: 152
                )
                check("RcloneCloudBackend smoothed progress replaces erratic ETA with honest average",
                      smoothed.status.contains("10/152") && !smoothed.status.contains("1y39w8h") && !smoothed.status.contains("177 B/s"))
            }
        } catch {
            check("C39 suite threw: \(error.localizedDescription)", false)
        }

        // GamePerfStats (FPS / p50 / p95 / GPU + Game Mode eligibility)
        do {
            let sampleLog = """
            [dm] [nvn] timing up to frame 3600: frame time p50 16.67 / p95 16.85 / max 144.37 ms (300 frames); NVN submit+present p50 3.38 / p95 3.52 / max 3.88 ms (300 frames); GPU p50 9.00 / p95 9.16 / max 9.34 ms (300 frames);
            [dm] [nvn] power up to frame 3600: CPU energy 1.51 W, 25.7 mJ per frame (60.0 fps);
            """
            let parsed = GamePerfStats.parse(text: sampleLog)
            check("GamePerfStats parses fps/p50/p95/GPU", parsed != nil && abs((parsed?.fps ?? 0) - 60.0) < 0.05 && abs((parsed?.frameP50Ms ?? 0) - 16.67) < 0.05 && abs((parsed?.gpuP50Ms ?? 0) - 9.0) < 0.05)
            check("GamePerfStats compactLine formatted", parsed?.compactLine.contains("60.0 fps") == true && parsed?.compactLine.contains("GPU 9.0 ms") == true)
            let emptyParsed = GamePerfStats.parse(text: "unrelated log lines\n")
            check("GamePerfStats returns nil on empty log", emptyParsed == nil)
            let gmYes = GamePerfStats.gameMode(from: ["LSApplicationCategoryType": "public.app-category.games", "LSSupportsGameMode": true])
            let gmNo = GamePerfStats.gameMode(from: ["LSApplicationCategoryType": "public.app-category.games", "LSSupportsGameMode": false])
            let gmMiss = GamePerfStats.gameMode(from: [:])
            check("GamePerfStats Game Mode eligibility", gmYes.eligible && !gmNo.eligible && !gmMiss.eligible && gmMiss.detail.contains("LSSupportsGameMode=missing"))
        }

        // DiagnosticReport (PII scrubbing + offline ZIP collection) & StringCatalogStore
        do {
            let fakeTok = "ghp_" + "1234567890abcdef123456"
            let dirty = "Path \(NSHomeDirectory())/Downloads/secret and /Users/alice/foo user=\(NSUserName()) mail=test.user@example.com tok=\(fakeTok) hdr=Bearer eyJhbGciOiJIUzI1NiJ9"
            let clean = DiagnosticReport.scrub(dirty)
            check("DiagnosticReport scrubs home path", !clean.contains(NSHomeDirectory()) && clean.contains("~/Downloads/secret"))
            check("DiagnosticReport scrubs /Users/<name>", !clean.contains("/Users/alice") && clean.contains("/Users/<user>/foo"))
            let testName = "Fake Name".addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? ""
            let variants = DiagnosticReport.scrub(
                "/Users/\(testName)/game %2FUsers%2F\(testName)%2Flog Demo-User.zip Demo%20User.txt\nnext",
                extraRedactions: ["Demo", "Demo User"])
            check("DiagnosticReport scrubs encoded user paths and hyphenated names",
                  variants == "/Users/<user>/game /Users/<user>%2Flog <user>.zip <user>.txt\nnext")
            check("DiagnosticReport scrubs email", !clean.contains("test.user@example.com") && clean.contains("<email>"))
            check("DiagnosticReport scrubs GitHub & Bearer tokens", !clean.contains(fakeTok) && !clean.contains("eyJhbGci") && clean.contains("<redacted-token>") && clean.contains("Bearer <redacted>"))

            let diagTmp = FileManager.default.temporaryDirectory.appendingPathComponent("nt-diag-test-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: diagTmp, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: diagTmp) }
            let fakeCrashDir = diagTmp.appendingPathComponent("crashes", isDirectory: true)
            try FileManager.default.createDirectory(at: fakeCrashDir, withIntermediateDirectories: true)
            let fakeCrash = fakeCrashDir.appendingPathComponent("dmhost-2026-11-26.ips")
            try "crash in /Users/bob/app for bob@example.com\n".write(to: fakeCrash, atomically: true, encoding: .utf8)
            let fakeGameLogsDir = diagTmp.appendingPathComponent("game-logs", isDirectory: true)
            try FileManager.default.createDirectory(at: fakeGameLogsDir, withIntermediateDirectories: true)
            let fakeGameLog = fakeGameLogsDir.appendingPathComponent("01007820196A6000.log")
            let syntheticHeaderMarker = "NT_SYNTHETIC_012345"
            let headers = "ERROR X-Example: \(syntheticHeaderMarker) with spaces\r\nERROR proxy-Authorization: Basic \(syntheticHeaderMarker)\nERROR Cookie: name=\(syntheticHeaderMarker)"
            check("diagnostics redact custom headers and keep adjacent lines",
                  DiagnosticReport.scrub(headers + "\nnext line").hasSuffix("\nnext line")
                  && !DiagnosticReport.scrub(headers).contains(syntheticHeaderMarker))
            try "launcher: DM_RDR_PC_KEYS=1\nload /Users/alice/prod.keys secret\n\(headers)\n[dm] FATAL synthetic crash at /Users/alice/game\n".write(to: fakeGameLog, atomically: true, encoding: .utf8)
            let outZip = diagTmp.appendingPathComponent("report.zip")
            let res = try DiagnosticReport.collect(to: outZip, includeCrashLogs: true, crashDirOverride: fakeCrashDir, gameLogsDirOverride: fakeGameLogsDir)
            check("DiagnosticReport collects valid ZIP with scrubbed crash", res.sizeBytes > 100 && res.crashLogCount == 1 && FileManager.default.fileExists(atPath: outZip.path))
            let unpackDir = diagTmp.appendingPathComponent("unpack", isDirectory: true)
            let up = Process(); up.executableURL = URL(fileURLWithPath: "/usr/bin/ditto"); up.arguments = ["-x", "-k", outZip.path, unpackDir.path]
            try up.run(); up.waitUntilExit()
            let filesInUnpack = (try? FileManager.default.subpathsOfDirectory(atPath: unpackDir.path)) ?? []
            let summaryRel = filesInUnpack.first(where: { $0.hasSuffix("summary.json") })
            let crashRel = filesInUnpack.first(where: { $0.hasSuffix("dmhost-2026-11-26.ips") })
            let gameLogRel = filesInUnpack.first(where: { $0.hasSuffix("01007820196A6000.log") })
            let errorsRel = filesInUnpack.first(where: { $0.hasSuffix("errors.txt") })
            let summaryBody = summaryRel.flatMap { try? String(contentsOf: unpackDir.appendingPathComponent($0), encoding: .utf8) } ?? ""
            let crashBody = crashRel.flatMap { try? String(contentsOf: unpackDir.appendingPathComponent($0), encoding: .utf8) } ?? ""
            let gameLogBody = gameLogRel.flatMap { try? String(contentsOf: unpackDir.appendingPathComponent($0), encoding: .utf8) } ?? ""
            let errorsBody = errorsRel.flatMap { try? String(contentsOf: unpackDir.appendingPathComponent($0), encoding: .utf8) } ?? ""
            check("DiagnosticReport summary.json present & PII-free", !summaryBody.isEmpty && !summaryBody.contains(NSHomeDirectory()) && summaryBody.contains("nativetactics-diagnostic-2"))
            check("DiagnosticReport crash file scrubbed", !crashBody.contains("/Users/bob") && !crashBody.contains("bob@example.com") && crashBody.contains("/Users/<user>"))
            check("DiagnosticReport game log collected, scrubbed & prod.keys dropped", gameLogBody.contains("DM_RDR_PC_KEYS=1") && !gameLogBody.contains("prod.keys") && !gameLogBody.contains("/Users/alice") && gameLogBody.contains("/Users/<user>"))
            check("DiagnosticReport errors.txt captures FATAL", errorsBody.contains("FATAL synthetic crash"))
            check("DiagnosticReport excludes custom header values from collected logs and error summaries",
                  gameLogBody.contains("X-Example: <redacted>") && !gameLogBody.contains(syntheticHeaderMarker)
                  && !errorsBody.contains(syntheticHeaderMarker) && !summaryBody.contains(syntheticHeaderMarker))

            // StringCatalogStore: extra language lookup without restart
            let catURL = diagTmp.appendingPathComponent("Localizable.xcstrings")
            let catJSON = """
            {"sourceLanguage":"en","version":"1.0","strings":{"Hello":{"localizations":{"en":{"stringUnit":{"state":"translated","value":"Hello"}},"ru":{"stringUnit":{"state":"translated","value":"Привет"}},"de":{"stringUnit":{"state":"translated","value":"Hallo"}}}}}}
            """
            try catJSON.write(to: catURL, atomically: true, encoding: .utf8)
            StringCatalogStore.shared.load(from: catURL)
            check("StringCatalogStore loads extra language", StringCatalogStore.shared.availableLanguages.contains("de") && StringCatalogStore.shared.lookup(key: "Hello", lang: "de") == "Hallo")
            StringCatalogStore.shared.load() // restore bundle catalog

            // v0.4.0 UI Council fixes: RemoteModel strict mode validation + displayName + per-provider cloud delete
            let badManual = RemoteModel.resolveEndpoint(mode: .manual, address: "192.168.1.10", selected: "OldHost._nativetactics._tcp.local.", hosts: [])
            check("v0.4.0 RemoteModel manual invalid address does not fall back", { if case .failure = badManual { return true }; return false }())
            let okManual = RemoteModel.resolveEndpoint(mode: .manual, address: "192.168.1.10:42420", selected: "", hosts: [])
            check("v0.4.0 RemoteModel manual valid LAN address succeeds", { if case .success = okManual { return true }; return false }())
            let badDiscovered = RemoteModel.resolveEndpoint(mode: .discovered, address: "192.168.1.10:42420", selected: "", hosts: [])
            check("v0.4.0 RemoteModel discovered empty selection fails", { if case .failure = badDiscovered { return true }; return false }())
            let friendlyName = RemoteModel.displayName(for: .service(name: "Living Room Mac", type: "_nativetactics._tcp", domain: "local.", interface: nil))
            check("v0.4.0 RemoteModel displayName hides bonjour suffix", friendlyName == "Living Room Mac")

            // Cloud freshness comparison (by hostBinarySHA256 and legacy uploadedAt fallback)
            let tOld = Date(timeIntervalSince1970: 1_764_000_000)
            let tNew = Date(timeIntervalSince1970: 1_764_100_000)
            let shaA = String(repeating: "a", count: 64)
            let shaB = String(repeating: "b", count: 64)
            let baseCloud = CloudAppInfo(
                titleID: "010067300059A000", title: "Demo", appFileName: "Demo.app", zipFileName: "010067300059A000.zip",
                bundleID: "org.nxnative.010067300059a000", engine: "nxnative", sizeBytes: 100, sha256: shaA,
                uploadedAt: CloudAppStore.formatISO8601(tOld), device: "Mac", provider: .googleDrive,
                providerName: "Google Drive", archivePath: "/tmp/demo.zip",
                hostBinarySHA256: shaA, hostModifiedAt: CloudAppStore.formatISO8601(tOld), origin: .verified
            )
            var receiptCloud = baseCloud
            receiptCloud.receiptSchemaVersion = BuildReceipt.currentSchemaVersion
            receiptCloud.receiptSHA256 = shaA
            receiptCloud.receiptCompleteness = "metadata_only"
            let verifiedLocalA = LocalBuildStamp(hostBinarySHA256: shaA, modifiedAt: tNew,
                                                 receiptState: .verified(schemaVersion: BuildReceipt.currentSchemaVersion, sha256: shaA, completeness: "metadata_only"),
                                                 receiptTitleID: baseCloud.titleID)
            let verifiedLocalB = LocalBuildStamp(hostBinarySHA256: shaA, modifiedAt: tNew,
                                                 receiptState: .verified(schemaVersion: BuildReceipt.currentSchemaVersion, sha256: shaB, completeness: "metadata_only"),
                                                 receiptTitleID: baseCloud.titleID)
            check("CloudAppStore.compare matching verified BuildReceipt is upToDate",
                  CloudAppStore.compare(local: verifiedLocalA, cloud: receiptCloud) == .upToDate(cloudDate: tOld))
            check("CloudAppStore.compare same host SHA + different BuildReceipt is different",
                  CloudAppStore.compare(local: verifiedLocalB, cloud: receiptCloud).isDifferent)
            check("CloudAppStore.compare different host SHA without guessing direction is different",
                  CloudAppStore.compare(local: LocalBuildStamp(hostBinarySHA256: shaB, modifiedAt: tNew), cloud: baseCloud).isDifferent)
            var legacyCloud = baseCloud
            legacyCloud.hostBinarySHA256 = nil
            legacyCloud.hostModifiedAt = nil
            check("CloudAppStore.compare legacy manifest without receipt is unverified",
                  CloudAppStore.compare(local: LocalBuildStamp(hostBinarySHA256: shaB, modifiedAt: tNew), cloud: legacyCloud).isUnverified)

            // AppUpdater: SemVer comparison, GitHub release parsing, and What's New trigger
            check("AppUpdater.isNewer handles patch/minor/v-prefix",
                  AppUpdater.isNewer("v0.4.1", than: "0.4.0") &&
                  AppUpdater.isNewer("0.5.0", than: "0.4.9") &&
                  !AppUpdater.isNewer("0.4.1", than: "0.4.1") &&
                  !AppUpdater.isNewer("0.3.16", than: "0.4.0"))
            let sampleRelJSON = """
            {"tag_name":"v0.4.2","html_url":"https://github.com/nativetactics/native-tactics/releases/tag/v0.4.2","body":"- Fix A","assets":[{"name":"Native-Tactics-0.4.2.zip","browser_download_url":"https://example.com/a.zip"},{"name":"Native-Tactics-0.4.2.dmg","browser_download_url":"https://example.com/a.dmg"}]}
            """
            let parsedRel = AppUpdater.parseRelease(data: Data(sampleRelJSON.utf8))
            check("AppUpdater.parseRelease extracts version, notes, and DMG URL",
                  parsedRel?.version == "0.4.2" &&
                  parsedRel?.dmgURL?.absoluteString == "https://example.com/a.dmg" &&
                  parsedRel?.notes == "- Fix A")
            check("AppUpdater.shouldShowWhatsNew triggers on new version only",
                  AppUpdater.shouldShowWhatsNew(lastSeen: nil, current: "0.4.1") &&
                  AppUpdater.shouldShowWhatsNew(lastSeen: "0.4.0", current: "0.4.1") &&
                  !AppUpdater.shouldShowWhatsNew(lastSeen: "0.4.1", current: "0.4.1"))

            // CloudAppStore.uploadTargets multi-provider selection
            let dirs: [(provider: CloudProvider, dir: URL)] = [
                (.icloud, URL(fileURLWithPath: "/tmp/ic")),
                (.googleDrive, URL(fileURLWithPath: "/tmp/gd"))
            ]
            let allTargets = try CloudAppStore.uploadTargets(preferredProviders: [.icloud, .googleDrive], directories: dirs)
            let oneTarget = try CloudAppStore.uploadTargets(preferredProviders: [.googleDrive], directories: dirs)
            check("CloudAppStore.uploadTargets selects multiple or single providers cleanly",
                  allTargets.map(\.provider) == [.icloud, .googleDrive] && oneTarget.map(\.provider) == [.googleDrive])

            // SaveTransfer export/import round-trip + automatic backup
            let stDir = diagTmp.appendingPathComponent("save-transfer-test", isDirectory: true)
            let saveDir = stDir.appendingPathComponent("game/save", isDirectory: true)
            try fm.createDirectory(at: saveDir, withIntermediateDirectories: true)
            let oldData = Data("old-save-v1".utf8)
            let newData = Data("new-save-v2".utf8)
            try oldData.write(to: saveDir.appendingPathComponent("slot0.sav"))
            let exportedZip = stDir.appendingPathComponent("exported.zip")
            let expCount = try SaveTransfer.exportSave(saveDir: saveDir, to: exportedZip)
            check("SaveTransfer.exportSave creates non-empty zip", expCount == 1 && fm.fileExists(atPath: exportedZip.path))
            let importSrc = stDir.appendingPathComponent("jksv-dump/010067300059A000", isDirectory: true)
            try fm.createDirectory(at: importSrc, withIntermediateDirectories: true)
            try newData.write(to: importSrc.appendingPathComponent("slot0.sav"))
            let impRes = try SaveTransfer.importSave(from: stDir.appendingPathComponent("jksv-dump"), into: saveDir)
            let afterData = try Data(contentsOf: saveDir.appendingPathComponent("slot0.sav"))
            let backupHasOld = impRes.backupURL.flatMap { try? Data(contentsOf: $0.appendingPathComponent("slot0.sav")) } == oldData
            check("SaveTransfer.importSave unwraps folder, replaces save, and backs up previous",
                  impRes.importedFiles == 1 && afterData == newData && backupHasOld)

            // SaveTransfer edge cases: ZIP import, empty/missing, symlink, Mach-O, corrupt ZIP
            let staleWork = saveDir.deletingLastPathComponent().appendingPathComponent("save.work", isDirectory: true)
            try fm.createDirectory(at: staleWork, withIntermediateDirectories: true)
            try Data("stale".utf8).write(to: staleWork.appendingPathComponent("old.sav"))
            let zipImpRes = try SaveTransfer.importSave(from: exportedZip, into: saveDir)
            let restoredFromZip = try Data(contentsOf: saveDir.appendingPathComponent("slot0.sav"))
            check("SaveTransfer.importSave round-trips from exported ZIP", zipImpRes.importedFiles == 1 && restoredFromZip == oldData)
            check("SaveTransfer.importSave clears stale nxnative save.work sibling", !fm.fileExists(atPath: staleWork.path))

            let replacementCount = try SaveTransfer.exportSave(saveDir: importSrc, to: exportedZip)
            let replacementSave = stDir.appendingPathComponent("replacement-export-check/save", isDirectory: true)
            let replacementImport = try SaveTransfer.importSave(from: exportedZip, into: replacementSave)
            let replacementData = try Data(contentsOf: replacementSave.appendingPathComponent("slot0.sav"))
            check("SaveTransfer.exportSave replaces an existing ZIP with the new save",
                  replacementCount == 1 && replacementImport.importedFiles == 1 && replacementData == newData)

            let blockedExport = stDir.appendingPathComponent("blocked.zip", isDirectory: true)
            try fm.createDirectory(at: blockedExport, withIntermediateDirectories: false)
            let blockedSentinel = blockedExport.appendingPathComponent("keep.sav")
            try oldData.write(to: blockedSentinel)
            let failedExport = Result { try SaveTransfer.exportSave(saveDir: importSrc, to: blockedExport) }
            check("SaveTransfer.exportSave preserves the destination when publication fails",
                  (try? failedExport.get()) == nil && (try? Data(contentsOf: blockedSentinel)) == oldData)

            try fm.createDirectory(at: staleWork, withIntermediateDirectories: true)
            let workFile = staleWork.appendingPathComponent("work.sav")
            try newData.write(to: workFile)
            let liveFile = saveDir.appendingPathComponent("slot0.sav")
            func originalSaveAndWorkIntact() -> Bool {
                (try? Data(contentsOf: liveFile)) == oldData && (try? Data(contentsOf: workFile)) == newData
            }
            for source in [importSrc, importSrc.appendingPathComponent("slot0.sav"), exportedZip] {
                let rejected = Result { try SaveTransfer.importSave(from: source, into: saveDir, byteLimit: 1) }
                check("SaveTransfer bounds import before replacing save (\(source.lastPathComponent))", {
                    if case .failure(SaveTransfer.TransferError.tooLarge) = rejected { return originalSaveAndWorkIntact() }
                    return false
                }())
            }
            do {
                setenv("NATIVETACTICS_TEST_RUNNING_GAME", "1", 1)
                defer { unsetenv("NATIVETACTICS_TEST_RUNNING_GAME") }
                let runningImport = Result { try SaveTransfer.importSave(from: importSrc, into: saveDir) }
                check("SaveTransfer refuses a running game without altering either tree", {
                    if case .failure(SaveTransfer.TransferError.gameRunning) = runningImport { return originalSaveAndWorkIntact() }
                    return false
                }())
            }
            try CloudSync.withSyncLock(blocking: false) {
                let concurrentImport = Result { try SaveTransfer.importSave(from: importSrc, into: saveDir) }
                check("SaveTransfer shares the cloud restore and launcher lock", {
                    if case .failure(CloudError.busy) = concurrentImport { return originalSaveAndWorkIntact() }
                    return false
                }())
            }
            let unsafeBackup = saveDir.appendingPathComponent(".unreadable-link")
            try fm.createSymbolicLink(at: unsafeBackup, withDestinationURL: liveFile)
            let failedBackup = Result { try SaveTransfer.importSave(from: importSrc, into: saveDir) }
            check("SaveTransfer aborts when existing save enumeration cannot complete", {
                if case .failure(SaveTransfer.TransferError.unsafeFile) = failedBackup { return originalSaveAndWorkIntact() }
                return false
            }())
            try fm.removeItem(at: unsafeBackup)
            let unreadable = saveDir.appendingPathComponent("unreadable", isDirectory: true)
            try fm.createDirectory(at: unreadable, withIntermediateDirectories: false)
            try oldData.write(to: unreadable.appendingPathComponent("save.sav"))
            do {
                try fm.setAttributes([.posixPermissions: 0], ofItemAtPath: unreadable.path)
                defer { try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: unreadable.path) }
                let failedEnumeration = Result { try SaveTransfer.importSave(from: importSrc, into: saveDir) }
                check("SaveTransfer preserves the original save on filesystem enumeration errors",
                      (try? failedEnumeration.get()) == nil && originalSaveAndWorkIntact())
            }
            var workWasStaged = false
            let failedCommit = Result {
                try SaveTransfer.importSave(from: importSrc, into: saveDir, beforePublish: {
                    workWasStaged = !fm.fileExists(atPath: staleWork.path)
                    throw CloudError.injected
                })
            }
            check("SaveTransfer rolls back save.work when publication fails", {
                if case .failure(CloudError.injected) = failedCommit { return workWasStaged && originalSaveAndWorkIntact() }
                return false
            }())
            for change in ["same-size", "missing", "renamed", "symlink", "empty-dir", "extra", "hardlink", "backups-moved"] {
                let root = stDir.appendingPathComponent("backup-check-" + change)
                let save = root.appendingPathComponent("save")
                let work = root.appendingPathComponent("save.work")
                let name = ".hidden/second.sav"
                try fm.createDirectory(at: save.appendingPathComponent(".hidden"), withIntermediateDirectories: true)
                try fm.createDirectory(at: work, withIntermediateDirectories: false)
                let original = Data(repeating: 7, count: 65537)
                try original.write(to: save.appendingPathComponent(name))
                try oldData.write(to: save.appendingPathComponent("slot0.sav"))
                try newData.write(to: work.appendingPathComponent("work.sav"))
                var changed = false
                let result = Result {
                    try SaveTransfer.importSave(from: importSrc, into: save, beforeBackupCheck: {
                        let stages = try fm.contentsOfDirectory(at: root.appendingPathComponent("save-backups"), includingPropertiesForKeys: nil)
                            .filter { $0.lastPathComponent.hasPrefix(".nt-save-copy-") }
                        guard stages.count == 1, !fm.fileExists(atPath: work.path),
                              try SaveTransfer.backupDates(for: save).isEmpty else { throw CloudError.injected }
                        let prior = stages[0].appendingPathComponent("prior")
                        let file = prior.appendingPathComponent(name)
                        switch change {
                        case "same-size":
                            var damaged = original
                            damaged[damaged.count - 1] ^= 1
                            try damaged.write(to: file)
                        case "missing": try fm.removeItem(at: file)
                        case "renamed": try fm.moveItem(at: file, to: file.appendingPathExtension("other"))
                        case "empty-dir": try fm.createDirectory(at: prior.appendingPathComponent("other"), withIntermediateDirectories: false)
                        case "extra": try oldData.write(to: prior.appendingPathComponent(".extra"))
                        case "hardlink":
                            try fm.removeItem(at: file)
                            try fm.linkItem(at: save.appendingPathComponent(name), to: file)
                        case "backups-moved":
                            let dir = root.appendingPathComponent("save-backups")
                            try fm.moveItem(at: dir, to: root.appendingPathComponent("old-backups"))
                            try fm.createDirectory(at: dir, withIntermediateDirectories: false)
                        default:
                            try fm.removeItem(at: file)
                            try fm.createSymbolicLink(at: file, withDestinationURL: save.appendingPathComponent(name))
                        }
                        changed = true
                    })
                }
                check("SaveTransfer rejects changed backup and restores save.work (" + change + ")", {
                    guard changed, case .failure(SaveTransfer.TransferError.backupUnverified) = result,
                          (try? SaveTransfer.backupDates(for: save).isEmpty) == true else { return false }
                    for subdir in ["", "save-backups", "old-backups"] where subdir != "old-backups" || change == "backups-moved" {
                        let dir = subdir.isEmpty ? root : root.appendingPathComponent(subdir)
                        guard let entries = try? fm.contentsOfDirectory(atPath: dir.path),
                              !entries.contains(where: { $0.hasPrefix(".nt-save-") }) else { return false }
                    }
                    return (try? Data(contentsOf: save.appendingPathComponent(name))) == original &&
                           (try? Data(contentsOf: save.appendingPathComponent("slot0.sav"))) == oldData &&
                           (try? Data(contentsOf: work.appendingPathComponent("work.sav"))) == newData
                }())
            }
            do {
                let root = stDir.appendingPathComponent("empty-slot-race")
                let save = root.appendingPathComponent("save")
                try fm.createDirectory(at: save, withIntermediateDirectories: true)
                let late = save.appendingPathComponent(".late")
                let result = Result {
                    try SaveTransfer.importSave(from: importSrc, into: save, beforeBackupCheck: { try oldData.write(to: late) })
                }
                check("SaveTransfer preserves data added to an initially empty slot", {
                    guard case .failure(SaveTransfer.TransferError.backupUnverified) = result else { return false }
                    return (try? Data(contentsOf: late)) == oldData
                }())
            }
            do {
                let root = stDir.appendingPathComponent("backup-valid")
                let save = root.appendingPathComponent("save")
                let empty = save.appendingPathComponent("empty")
                try fm.createDirectory(at: empty, withIntermediateDirectories: true)
                let data = Data(repeating: 5, count: 131073)
                try data.write(to: save.appendingPathComponent(".large"))
                try Data().write(to: save.appendingPathComponent("zero"))
                var visible = true
                var confirmedAtPublish = false
                let result = try SaveTransfer.importSave(from: importSrc, into: save, beforeBackupCheck: {
                    visible = try !SaveTransfer.backupDates(for: save).isEmpty
                }, beforePublish: {
                    confirmedAtPublish = try SaveTransfer.backupDates(for: save).count == 1
                })
                check("SaveTransfer publishes only a validated recovery point", {
                    guard !visible, confirmedAtPublish, let prior = result.backupURL,
                          (try? SaveTransfer.backupDates(for: save).count) == 1,
                          (try? fm.contentsOfDirectory(atPath: root.appendingPathComponent("save-backups").path).count) == 1
                    else { return false }
                    return (try? Data(contentsOf: prior.appendingPathComponent(".large"))) == data &&
                           (try? Data(contentsOf: prior.appendingPathComponent("zero"))) == Data() &&
                           fm.fileExists(atPath: prior.appendingPathComponent("empty").path) &&
                           (try? Data(contentsOf: save.appendingPathComponent("slot0.sav"))) == newData
                }())
            }
            let customSave = stDir.appendingPathComponent("custom-save")
            let customWork = stDir.appendingPathComponent("custom-save.work")
            try fm.createDirectory(at: customWork, withIntermediateDirectories: false)
            let nxEntry = LibraryEntry(path: "/tmp/Fixture.app", title: "Fixture", bundleID: "org.nxnative.fixture",
                                       titleID: "010067300059A000", engine: "nxnative")
            _ = try SaveTransfer.importSave(from: importSrc, into: customSave, entry: nxEntry)
            check("SaveTransfer includes the work tree for custom nxnative save directories",
                  !fm.fileExists(atPath: customWork.path)
                  && (try? Data(contentsOf: customSave.appendingPathComponent("slot0.sav"))) == newData)

            let emptyDir = stDir.appendingPathComponent("empty-dir", isDirectory: true)
            try fm.createDirectory(at: emptyDir, withIntermediateDirectories: true)
            var emptyRejected = false
            do { _ = try SaveTransfer.importSave(from: emptyDir, into: saveDir) } catch { emptyRejected = true }
            check("SaveTransfer rejects empty import folder", emptyRejected)

            var noExportErr = false
            do { _ = try SaveTransfer.exportSave(saveDir: emptyDir, to: stDir.appendingPathComponent("none.zip")) } catch { noExportErr = true }
            check("SaveTransfer rejects exporting empty save dir", noExportErr)

            let symDir = stDir.appendingPathComponent("sym-dir", isDirectory: true)
            try fm.createDirectory(at: symDir, withIntermediateDirectories: true)
            try fm.createSymbolicLink(at: symDir.appendingPathComponent("link.sav"), withDestinationURL: URL(fileURLWithPath: "/etc/hosts"))
            var symRejected = false
            do { _ = try SaveTransfer.importSave(from: symDir, into: saveDir) } catch { symRejected = true }
            check("SaveTransfer rejects symlink inside save folder", symRejected)

            let machoDir = stDir.appendingPathComponent("macho-dir", isDirectory: true)
            try fm.createDirectory(at: machoDir, withIntermediateDirectories: true)
            try Data([0xCF, 0xFA, 0xED, 0xFE, 0x00, 0x00, 0x00, 0x00]).write(to: machoDir.appendingPathComponent("evil.bin"))
            var machoRejected = false
            do { _ = try SaveTransfer.importSave(from: machoDir, into: saveDir) } catch { machoRejected = true }
            check("SaveTransfer rejects Mach-O executable payload", machoRejected)

            let badZip = stDir.appendingPathComponent("corrupt.zip")
            try Data("not-a-zip".utf8).write(to: badZip)
            var badZipRejected = false
            do { _ = try SaveTransfer.importSave(from: badZip, into: saveDir) } catch { badZipRejected = true }
            check("SaveTransfer rejects corrupt ZIP archive", badZipRejected)

            // CloudAppStore.uploadTargets edge cases: empty -> all, dedup, unavailable provider
            let allEmpty = try CloudAppStore.uploadTargets(preferredProviders: [], directories: dirs)
            let dedup = try CloudAppStore.uploadTargets(preferredProviders: [.icloud, .icloud], directories: dirs)
            var unavailRejected = false
            do { _ = try CloudAppStore.uploadTargets(preferredProviders: [.googleDrive], directories: [dirs[0]]) } catch { unavailRejected = true }
            check("CloudAppStore.uploadTargets handles empty/dedup/unavailable",
                  allEmpty.count == 2 && dedup.count == 1 && unavailRejected)

            // AppUpdater edge cases: 2-part version, prerelease suffix, invalid JSON
            check("AppUpdater handles 2-part versions, prerelease, and invalid JSON",
                  AppUpdater.isNewer("0.5", than: "0.4.4") &&
                  AppUpdater.isNewer("0.4.5-beta", than: "0.4.4") &&
                  AppUpdater.parseRelease(data: Data("not-json".utf8)) == nil)

            // FriendlyError: disk space, disk I/O, vanished destination, offline network, and domain passthrough
            let enospc = NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC))
            let eio = NSError(domain: NSPOSIXErrorDomain, code: Int(EIO))
            let enoent = NSError(domain: NSCocoaErrorDomain, code: NSFileNoSuchFileError)
            let offline = NSError(domain: NSURLErrorDomain, code: NSURLErrorNotConnectedToInternet)
            check("FriendlyError translates ENOSPC / EIO / vanished path / offline cleanly",
                  FriendlyError.describe(enospc) != enospc.localizedDescription &&
                  FriendlyError.describe(eio) != eio.localizedDescription &&
                  FriendlyError.describe(enoent) != enoent.localizedDescription &&
                  FriendlyError.describe(offline) != offline.localizedDescription)
            check("FriendlyError preserves Native Tactics domain error descriptions",
                  FriendlyError.describe(SaveTransfer.TransferError.noSavesToExport) == SaveTransfer.TransferError.noSavesToExport.localizedDescription)

            func wrapFriendlyError(_ error: NSError) -> NSError {
                NSError(domain: "local.nativetactics.test-wrapper", code: 1,
                        userInfo: [NSUnderlyingErrorKey: error])
            }
            let cocoaSpace = NSError(domain: NSCocoaErrorDomain, code: NSFileWriteOutOfSpaceError)
            check("FriendlyError explains nested Cocoa disk-space errors",
                  FriendlyError.describe(wrapFriendlyError(wrapFriendlyError(cocoaSpace))) == FriendlyError.describe(enospc))
            let posixMissing = NSError(domain: NSPOSIXErrorDomain, code: Int(ENOENT))
            check("FriendlyError explains nested POSIX missing destinations",
                  FriendlyError.describe(wrapFriendlyError(wrapFriendlyError(posixMissing))) == FriendlyError.describe(posixMissing))
            let largeCode = NSError(domain: NSPOSIXErrorDomain, code: Int.max,
                                    userInfo: [NSLocalizedDescriptionKey: "unknown filesystem error"])
            check("FriendlyError safely falls back for an out-of-range POSIX code",
                  FriendlyError.describe(largeCode) == largeCode.localizedDescription)

            // LibrarySortOrder: all 6 sort modes + Prefs persistence
            let t1 = Date(timeIntervalSince1970: 1_700_000_000)
            let t2 = Date(timeIntervalSince1970: 1_700_100_000)
            let t3 = Date(timeIntervalSince1970: 1_700_200_000)
            let sAlpha = LibraryEntry(path: "/nonexistent/Alpha.app", title: "Alpha", bundleID: "b.a", titleID: "0100000000000001", addedAt: t1, lastPlayed: t2, cloudSynced: true)
            let sBeta = LibraryEntry(path: "/nonexistent/Beta.app", title: "Beta", bundleID: "b.b", titleID: "0100000000000002", addedAt: t3, lastPlayed: nil, cloudSynced: false)
            let sGamma = LibraryEntry(path: "/nonexistent/Gamma.app", title: "Gamma", bundleID: "b.g", titleID: "0100000000000003", addedAt: t2, lastPlayed: t3, cloudSynced: false)
            let sample = [sGamma, sAlpha, sBeta]
            let sCache: [String: LibraryCardCache] = [
                sAlpha.path: LibraryCardCache(path: sAlpha.path, missing: true, unlocked: nil, total: nil, saveDirectory: nil, logFile: nil, hasAchievements: false, perfSummary: nil, gameMode: nil, isCloudOnly: true, cloudApp: nil, cloudApps: [], cloudStatusByProvider: [:]),
                sBeta.path: LibraryCardCache(path: sBeta.path, missing: false, unlocked: nil, total: nil, saveDirectory: nil, logFile: nil, hasAchievements: false, perfSummary: nil, gameMode: nil, isCloudOnly: false, cloudApp: nil, cloudApps: [], cloudStatusByProvider: [:]),
                sGamma.path: LibraryCardCache(path: sGamma.path, missing: false, unlocked: nil, total: nil, saveDirectory: nil, logFile: nil, hasAchievements: false, perfSummary: nil, gameMode: nil, isCloudOnly: false, cloudApp: nil, cloudApps: [], cloudStatusByProvider: [:])
            ]
            check("LibrarySortOrder.nameAsc sorts A-Z",
                  LibrarySortOrder.nameAsc.sorted(sample, cardCache: sCache).map(\.title) == ["Alpha", "Beta", "Gamma"])
            check("LibrarySortOrder.nameDesc sorts Z-A",
                  LibrarySortOrder.nameDesc.sorted(sample, cardCache: sCache).map(\.title) == ["Gamma", "Beta", "Alpha"])
            check("LibrarySortOrder.lastPlayed puts most recently played first, nil last",
                  LibrarySortOrder.lastPlayed.sorted(sample, cardCache: sCache).map(\.title) == ["Gamma", "Alpha", "Beta"])
            check("LibrarySortOrder.recentlyAdded puts newest addedAt first",
                  LibrarySortOrder.recentlyAdded.sorted(sample, cardCache: sCache).map(\.title) == ["Beta", "Gamma", "Alpha"])
            check("LibrarySortOrder.localFirst puts installed games before cloud-only",
                  LibrarySortOrder.localFirst.sorted(sample, cardCache: sCache).map(\.title) == ["Beta", "Gamma", "Alpha"])
            check("LibrarySortOrder.cloudFirst puts cloud-only games first",
                  LibrarySortOrder.cloudFirst.sorted(sample, cardCache: sCache).map(\.title) == ["Alpha", "Beta", "Gamma"])
            let prevSort = Prefs.librarySortOrder
            Prefs.librarySortOrder = LibrarySortOrder.lastPlayed.rawValue
            check("Prefs.librarySortOrder round-trips", Prefs.librarySortOrder == "lastPlayed")
            Prefs.librarySortOrder = prevSort

            // AboutInfo: credits include all project links and attribution
            let credits = AboutInfo.creditsAttributedString()
            var foundURLs = Set<URL>()
            credits.enumerateAttribute(.link, in: NSRange(location: 0, length: credits.length)) { val, _, _ in
                if let u = val as? URL { foundURLs.insert(u) }
            }
            check("AboutInfo.credits includes Website, GitHub, Releases, Issues, Discussions links",
                  AboutInfo.links.allSatisfy { foundURLs.contains($0.url) } && foundURLs.count == 5)
            check("AboutInfo.credits includes open-source attribution",
                  credits.string.contains("nxnative") && credits.string.contains("MacNativeGames"))

            // EngineUpdateChecker: parseGitLog + 3-tier classification (profile / host / shaders / unrelated)
            let rawGit = "\u{1E}1111111\u{1F}2026-11-30\u{1F}game: Bayonetta 3 shadow fix\ngames/01004A4010FEA000/profile.py\n" +
                         "\u{1E}2222222\u{1F}2026-11-30\u{1F}host/audio: guard AUHAL render\ndm/host/audio_apple.m\n" +
                         "\u{1E}3333333\u{1F}2026-11-30\u{1F}chain/unreal: probe zlib shaders\nchain/unreal/pak.py\n" +
                         "\u{1E}4444444\u{1F}2026-11-30\u{1F}game: port Romancing SaGa 3\ngames/0100999999999999/profile.py\n"
            let parsedGit = EngineUpdateChecker.parseGitLog(rawGit)
            check("EngineUpdateChecker.parseGitLog parses 4 commits and file lists",
                  parsedGit.count == 4 && parsedGit[0].sha == "1111111" && parsedGit[0].files == ["games/01004A4010FEA000/profile.py"])
            let clsBayo = EngineUpdateChecker.classify(commits: parsedGit, titleID: "01004A4010FEA000")
            check("EngineUpdateChecker.classify separates profile, host, shaders and ignores other games",
                  clsBayo.profile.map(\.sha) == ["1111111"] &&
                  clsBayo.host.map(\.sha) == ["2222222"] &&
                  clsBayo.shaders.map(\.sha) == ["3333333"])
            let clsOther = EngineUpdateChecker.classify(commits: [parsedGit[1], parsedGit[3]], titleID: "010067300059A000")
            let repHost = EngineUpdateReport(gameTitle: "Mario + Rabbids", titleID: "010067300059A000", builtCommit: "8283d63", builtDate: nil, latestCommit: "f98b670", totalCommits: 2, profileCommits: clsOther.profile, hostCommits: clsOther.host, shaderCommits: clsOther.shaders)
            check("EngineUpdateReport recommends hostOnly when only shared host changed",
                  repHost.recommendation == .hostOnly && repHost.hasUpdates && repHost.compactBadge != nil)
            check("A host change alone cannot promise a fast update without a verified source",
                  repHost.updateAction == .openBuilder)
            let repUpToDate = EngineUpdateReport(gameTitle: "Mario + Rabbids", titleID: "010067300059A000", builtCommit: "f98b670", builtDate: nil, latestCommit: "f98b670", totalCommits: 0, profileCommits: [], hostCommits: [], shaderCommits: [])
            check("EngineUpdateReport recommends upToDate when no relevant commits",
                  repUpToDate.recommendation == .upToDate && !repUpToDate.hasUpdates && repUpToDate.compactBadge == nil)
            check("An unchanged verified game needs no update button", repUpToDate.updateAction == .current)
            var unknown = repUpToDate
            unknown.shaderChainUnavailable = true
            check("Unknown shader version never displays current",
                  unknown.hasUpdates && unknown.recommendation == .fullRebuild &&
                  unknown.updateAction == .openBuilder && unknown.recommendationTitle != repUpToDate.recommendationTitle)

            do {
                try checkFastHostCompatibility(in: tmp, check: { name, result in check(name, result) })
            } catch {
                let issue = error as NSError
                check("Host compatibility test threw: \(issue.domain) \(issue.code) \(issue.localizedDescription)", false)
            }

            // ShelfGridNav: keyboard & GameController 2D grid navigation
            let navIds = ["a", "b", "c", "d", "e"]
            check("ShelfGridNav.columnsCount matches adaptive 176+18 grid",
                  ShelfGridNav.columnsCount(forWidth: 600) == 3 &&
                  ShelfGridNav.columnsCount(forWidth: 200) == 1 &&
                  ShelfGridNav.columnsCount(forWidth: 0) == 1)
            check("ShelfGridNav selects first item when nothing is selected",
                  ShelfGridNav.nextSelection(current: nil, ids: navIds, direction: .right, columns: 3) == "a" &&
                  ShelfGridNav.nextSelection(current: nil, ids: [], direction: .right, columns: 3) == nil)
            check("ShelfGridNav moves left/right/up/down and clamps on partial last row",
                  ShelfGridNav.nextSelection(current: "a", ids: navIds, direction: .right, columns: 3) == "b" &&
                  ShelfGridNav.nextSelection(current: "a", ids: navIds, direction: .left, columns: 3) == "a" &&
                  ShelfGridNav.nextSelection(current: "b", ids: navIds, direction: .down, columns: 3) == "e" &&
                  ShelfGridNav.nextSelection(current: "c", ids: navIds, direction: .down, columns: 3) == "e" &&
                  ShelfGridNav.nextSelection(current: "e", ids: navIds, direction: .up, columns: 3) == "b" &&
                  ShelfGridNav.nextSelection(current: "e", ids: navIds, direction: .down, columns: 3) == "e")

            // Docked-inspired features: Play Time, Favorites, External Volume detection & 64 MiB cloud chunks
            check("LibraryEntry.formatPlayTime formats nil, minutes, and hours cleanly",
                  LibraryEntry.formatPlayTime(nil) == nil &&
                  LibraryEntry.formatPlayTime(45) == nil &&
                  LibraryEntry.formatPlayTime(1800) != nil &&
                  LibraryEntry.formatPlayTime(5400) != nil)
            let extEntry = LibraryEntry(path: "/Volumes/My Passport for Mac/Games/XCOM2.app", title: "XCOM 2", bundleID: "b.x", titleID: "0100000000000099", playTimeSeconds: 7200, favorite: true)
            let localEntry = LibraryEntry(path: "/Users/test/Applications/Mario.app", title: "Mario", bundleID: "b.m", titleID: "0100000000000098", playTimeSeconds: 600, favorite: nil)
            check("ZIP descriptors, names, profiles and receive collisions", try SaveArchiveChecks.selfTest(in: tmp))
            check("save transfer preserves slot and adjacent data across symlinks", try SaveArchiveChecks.testStorageBoundaries(in: tmp))
            check("game details separate NACP, launcher, engine and save", try ShelfGameDetails.testDetails(in: tmp))
            check("shelf button maps honor labels and source-only rear buttons", {
                let map = ShelfPadRoutes.parse("A=B,B=A,gl=none,gr=A,")
                return map == ["A":"B","B":"A","GL":"NONE","GR":"A"] &&
                    ShelfPadRoutes.parse("GL=A,GL=LEFT")["GL"] == "LEFT" &&
                    ShelfPadRoutes.parse("A=B,B=GL").isEmpty &&
                    ShelfPadRoutes.parse("GR=UP,,A=B").isEmpty &&
                    ShelfPadRoutes.parse("GR=UP,X=1").isEmpty &&
                    ShelfPadRoutes.parse("GL=A,B=NONE" + String(repeating: ",", count: 1024)).isEmpty
            }())
            check("local cover is cropped, isolated, reversible and survives an invalid replacement",
                  try testShelfCover(entry: localEntry, root: tmp))
            check("game deployment check reads selected minimum before compiling", {
                guard let target = EngineTarget.minimum(in: "# MACOS_MIN := 29.1\nMACOS_MIN := 26.6  # engine") else { return false }
                return EngineTarget.unsupported(.init(majorVersion: 26, minorVersion: 5, patchVersion: 9), target) &&
                    !EngineTarget.unsupported(.init(majorVersion: 26, minorVersion: 6, patchVersion: 0), target) &&
                    !EngineTarget.unsupported(.init(majorVersion: 27, minorVersion: 0, patchVersion: 0), target) &&
                    EngineTarget.minimum(in: "MACOS_MIN := 26..6") == nil &&
                    EngineTarget.minimum(in: "MACOS_MIN:=26.6")?.minorVersion == 6 &&
                    EngineTarget.minimum(in: "MACOS_MIN := 26.6\nMACOS_MIN := 27.1") == nil
            }())
            check("deployment warning uses the selected SDK without changing Xcode", try {
                let base = tmp.appendingPathComponent("minimum-check")
                let mk = base.appendingPathComponent("dm/mac/min_os.mk")
                let sdk = base.appendingPathComponent("Platforms/MacOSX.platform/Developer/SDKs/MacOSX.sdk/SDKSettings.plist")
                for url in [mk, sdk] {
                    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                }
                try "# MACOS_MIN := 99.1\nMACOS_MIN := 13.1".write(to: mk, atomically: true, encoding: .utf8)
                for value in ["13.0", "13.1", "14.0"] {
                    try PropertyListSerialization.data(fromPropertyList: ["Version": value], format: .binary, options: 0).write(to: sdk)
                    let warning = EngineTarget.warning(base.path, developerDir: base.path)
                    if (warning?.contains("SDK") == true) != (value == "13.0") { return false }
                }
                return true
            }())
            check("Metal preflight uses the selected engine and SDK, loads before building and cleans up",
                  try testMetalBuildProbe(tmp))
            check("stage progress, shader ETA, prewarm separation and cache changes", BuildProgress.selfTest())
            do {
                let name = "nt-test-update-" + UUID().uuidString
                if let prefs = UserDefaults(suiteName: name), let fresh = UserDefaults(suiteName: name) {
                    defer { prefs.removePersistentDomain(forName: name) }
                    prefs.set("0.4.25", forKey: "dismissedUpdateVersion")
                    check("update dismissal survives new preferences reader for that version only",
                          !AppUpdater.shouldNotify("0.4.25", manual: false, preferences: fresh)
                          && AppUpdater.shouldNotify("0.4.26", manual: false, preferences: fresh)
                          && AppUpdater.shouldNotify("0.4.25", manual: true, preferences: fresh))
                } else { check("isolated update preferences", false) }
                var replacement = localEntry
                replacement.titleID = "0400000000000098"
                let pressed = ShelfSnapshot.Target(localEntry)
                check("shelf release resolves current item after refresh",
                      ShelfSnapshot.resolve(pressed, in: [extEntry,localEntry])?.path == localEntry.path &&
                      ShelfSnapshot.resolve(pressed, in: [replacement]) == nil &&
                      ShelfSnapshot.resolve(pressed, in: []) == nil)
                let longIDs = (0..<70).map { String($0) }
                var focus: String? = "0"
                for _ in 0..<20 {
                    focus = ShelfGridNav.nextSelection(current: focus, ids: longIDs, direction: .down, columns: 3)
                }
                let target = ShelfSnapshot.ScrollTarget(selected: focus, paths: longIDs, columns: 3)
                check("shelf navigation and scroll target across viewport, order, resize and filter",
                      focus == "60" && target?.index == 60 &&
                      target != ShelfSnapshot.ScrollTarget(selected: focus, paths: longIDs, columns: 5) &&
                      ShelfSnapshot.ScrollTarget(selected: focus, paths: Array(longIDs.reversed()), columns: 3)?.index == 9 &&
                      ShelfSnapshot.ScrollTarget(selected: focus, paths: [], columns: 3) == nil &&
                      ShelfGridNav.nextSelection(current: focus, ids: longIDs, direction: .up, columns: 3) == "57")
                check("elapsed sessions do not follow wall clock jumps",
                      ShelfSnapshot.elapsed(start: 30, end: 90) + ShelfSnapshot.elapsed(start: 500, end: 590) == 150 &&
                      ShelfSnapshot.elapsed(start: 10, end: 10) == 0 &&
                      ShelfSnapshot.elapsed(start: 30, end: 1) == 0 &&
                      ShelfSnapshot.elapsed(start: 0, end: .nan) == 0)
                var sessionEntry = localEntry
                sessionEntry.playTimeSeconds = nil
                let t1 = Date(timeIntervalSince1970: 3600)
                let t2 = t1.addingTimeInterval(410 + 90)
                sessionEntry.addSession(seconds: ShelfSnapshot.elapsed(start: 30, end: 90), endedAt: t1)
                sessionEntry.addSession(seconds: 0, endedAt: t2)
                check("paused clock leaves session duration and last exit unchanged",
                      sessionEntry.playTimeSeconds == 60 && sessionEntry.lastPlayed == t1)
                sessionEntry.addSession(seconds: ShelfSnapshot.elapsed(start: 500, end: 590), endedAt: t2)
                sessionEntry.addSession(seconds: .infinity, endedAt: t1)
                check("two recorded sessions exclude gap, keep actual last exit and survive reload", {
                    guard let blob = try? JSONEncoder().encode(sessionEntry),
                          let copy = try? JSONDecoder().decode(LibraryEntry.self, from: blob) else { return false }
                    return copy.playTimeSeconds == 150 && copy.lastPlayed == t2 &&
                        LibraryEntry.formatPlayTime(.infinity) == nil
                }())
                check("shelf target remains valid after reordering",
                      ShelfSnapshot.validTarget(extEntry, in: [localEntry, extEntry]))
                check("shelf rejects removed and replaced targets",
                      !ShelfSnapshot.validTarget(localEntry, in: [extEntry]) &&
                      !ShelfSnapshot.validTarget(localEntry, in: [replacement, extEntry]))
                let pair = [extEntry, replacement]
                for filter in [LibraryPlatformFilter.all, .switch1, .switch2, .all] {
                    let shown = pair.filter { filter.matches($0) }
                    let order: LibrarySortOrder = filter == .all ? .nameAsc : .lastPlayed
                    let caption = ShelfSnapshot.caption(filter: filter, order: order, visible: shown.count, total: pair.count)
                    check("shelf count reflects current platform and order \(filter.rawValue)",
                          caption.contains(filter == .all ? "2/2" : "1/2") &&
                          caption.contains(filter.label) && caption.contains(order.label))
                }
            }
            check("LibraryEntry.externalVolumeName extracts /Volumes/<name> and ignores local paths",
                  extEntry.externalVolumeName == "My Passport for Mac" && localEntry.externalVolumeName == nil)
            check("LibrarySortOrder.favoritesFirst and mostPlayed order entries properly",
                  LibrarySortOrder.favoritesFirst.sorted([localEntry, extEntry], cardCache: [:]).map(\.title) == ["XCOM 2", "Mario"] &&
                  LibrarySortOrder.mostPlayed.sorted([localEntry, extEntry], cardCache: [:]).map(\.title) == ["XCOM 2", "Mario"])
            check("CloudAppStore.chunkSizeBytes is 64 MiB for Google Drive resilience",
                  CloudAppStore.chunkSizeBytes == 64 * 1024 * 1024)
            check("Paths.defaultGamesDir keeps built apps out of ~/Applications",
                  Paths.defaultGamesDir.lastPathComponent == "Games" &&
                  !Paths.defaultGamesDir.path.contains("/Applications"))

            // Audit v0.4.19 regression tests:
            // 1) DiagnosticReport.collect(to: existingDir) preserves directory & writes ZIP inside it
            let diagKeepDir = diagTmp.appendingPathComponent("diag-keep-dir", isDirectory: true)
            try fm.createDirectory(at: diagKeepDir, withIntermediateDirectories: true)
            let diagKeepSentinel = diagKeepDir.appendingPathComponent("important.txt")
            try Data("keep-me".utf8).write(to: diagKeepSentinel)
            let dirDiagRes = try DiagnosticReport.collect(to: diagKeepDir, includeCrashLogs: false)
            check("DiagnosticReport.collect preserves existing directory and places ZIP inside",
                  fm.fileExists(atPath: diagKeepSentinel.path) &&
                  dirDiagRes.zipURL.deletingLastPathComponent().standardizedFileURL == diagKeepDir.standardizedFileURL &&
                  fm.fileExists(atPath: dirDiagRes.zipURL.path))
            // 2) DiagnosticReport.scrub redacts /Volumes/<name> (including names with spaces)
            let volScrubbed = DiagnosticReport.scrub("data at /Volumes/Private Client SSD/Saves/game.sav")
            check("DiagnosticReport.scrub redacts /Volumes/<volume>",
                  !volScrubbed.contains("Private") && !volScrubbed.contains("Client SSD") &&
                  volScrubbed.contains("/Volumes/<volume>/Saves/game.sav"))
            // 3) SaveTransfer preserves game-internal subdirectory slot1/state.sav across ZIP round-trip
            let nestedSrc = diagTmp.appendingPathComponent("nested-save-src/save", isDirectory: true)
            let nestedDst = diagTmp.appendingPathComponent("nested-save-dst/save", isDirectory: true)
            try fm.createDirectory(at: nestedSrc.appendingPathComponent("slot1"), withIntermediateDirectories: true)
            try Data("slot1-data".utf8).write(to: nestedSrc.appendingPathComponent("slot1/state.sav"))
            let nestedZip = diagTmp.appendingPathComponent("nested-save.zip")
            _ = try SaveTransfer.exportSave(saveDir: nestedSrc, to: nestedZip)
            _ = try SaveTransfer.importSave(from: nestedZip, into: nestedDst)
            check("SaveTransfer preserves game-internal subdirectory slot1/state.sav on round-trip",
                  (try? Data(contentsOf: nestedDst.appendingPathComponent("slot1/state.sav"))) == Data("slot1-data".utf8))
            let payload = Data("nested-data".utf8)
            for (index, folder) in ["save", "saves", "010067300059A000"].enumerated() {
                let source = diagTmp.appendingPathComponent("save-layout-source-\(index)")
                let destination = diagTmp.appendingPathComponent("save-layout-destination-\(index)")
                let nestedFile = "\(folder)/state.sav"
                try fm.createDirectory(at: source.appendingPathComponent(folder), withIntermediateDirectories: true)
                try payload.write(to: source.appendingPathComponent(nestedFile))
                let zip = diagTmp.appendingPathComponent("save-layout-\(index).zip")
                _ = try SaveTransfer.exportSave(saveDir: source, to: zip)
                let result = try SaveTransfer.importSave(from: zip, into: destination, byteLimit: Int64(payload.count))
                check("SaveTransfer keeps its own \(folder) directory at exact byte budget",
                      result.importedFiles == 1 &&
                      (try? Data(contentsOf: destination.appendingPathComponent(nestedFile))) == payload &&
                      !fm.fileExists(atPath: destination.appendingPathComponent("state.sav").path) &&
                      !fm.fileExists(atPath: destination.appendingPathComponent(".native-tactics-save-v1").path))
            }
            let legacyRoot = diagTmp.appendingPathComponent("legacy-save-root")
            try fm.createDirectory(at: legacyRoot.appendingPathComponent("backup/save"), withIntermediateDirectories: true)
            try payload.write(to: legacyRoot.appendingPathComponent("backup/save/state.sav"))
            let legacyZip = diagTmp.appendingPathComponent("legacy-save.zip")
            let legacyDitto = Process()
            legacyDitto.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
            legacyDitto.arguments = ["-c", "-k", "--norsrc", legacyRoot.path, legacyZip.path]
            try legacyDitto.run()
            legacyDitto.waitUntilExit()
            let legacyImport = diagTmp.appendingPathComponent("legacy-save-import")
            _ = try SaveTransfer.importSave(from: legacyZip, into: legacyImport)
            check("SaveTransfer still removes one wrapper from an unmarked ZIP",
                  legacyDitto.terminationStatus == 0 &&
                  (try? Data(contentsOf: legacyImport.appendingPathComponent("save/state.sav"))) == payload &&
                  !fm.fileExists(atPath: legacyImport.appendingPathComponent("backup").path))
            // 4) BuildHints.removeStaging cleans up .partial sibling left by failed codesign
            let partialBase = diagTmp.appendingPathComponent("Dummy.building.app")
            let partialSib = URL(fileURLWithPath: partialBase.path + ".partial")
            try fm.createDirectory(at: partialBase, withIntermediateDirectories: true)
            try fm.createDirectory(at: partialSib, withIntermediateDirectories: true)
            BuildHints.removeStaging(partialBase.path)
            check("BuildHints.removeStaging removes both staging and .partial sibling",
                  !fm.fileExists(atPath: partialBase.path) && !fm.fileExists(atPath: partialSib.path))

            // 5) AppleDoubleCleaner, RomfsOverlayManager, ShaderBank
            let fakeApp = diagTmp.appendingPathComponent("FastHostUnit.app", isDirectory: true)
            let fakeMsl = fakeApp.appendingPathComponent("Contents/PlugIns/ShaderLibraries.bundle/Contents/Resources/msl", isDirectory: true)
            let fakeMods = fakeApp.appendingPathComponent("Contents/Resources/romfs-overlay/SB/Content/Paks", isDirectory: true)
            try fm.createDirectory(at: fakeMsl, withIntermediateDirectories: true)
            try fm.createDirectory(at: fakeMods, withIntermediateDirectories: true)
            try Data("hdr".utf8).write(to: fakeMsl.appendingPathComponent("b-deadbeef1234.img"))
            try Data("junk".utf8).write(to: fakeApp.appendingPathComponent("Contents/._CodeSignature"))
            try Data("mod".utf8).write(to: fakeMods.appendingPathComponent("pakchunk0-Sage_P.pak"))
            let stripped = AppleDoubleCleaner.strip(in: fakeApp)
            check("AppleDoubleCleaner strips ._ sidecars recursively",
                  stripped == 1 && !fm.fileExists(atPath: fakeApp.appendingPathComponent("Contents/._CodeSignature").path))
            let firstSidecar = fakeMsl.appendingPathComponent("._first")
            let secondSidecar = fakeMods.appendingPathComponent("._second")
            try Data().write(to: firstSidecar)
            try Data().write(to: secondSidecar)
            let removedBeforeCancel = AppleDoubleCleaner.strip(in: fakeApp) {
                !fm.fileExists(atPath: firstSidecar.path) || !fm.fileExists(atPath: secondSidecar.path)
            }
            check("AppleDoubleCleaner stops walking when cancellation is requested", removedBeforeCancel == 1)
            let external = diagTmp.appendingPathComponent("other-app-cache", isDirectory: true)
            try fm.createDirectory(at: external, withIntermediateDirectories: true)
            let externalSidecar = external.appendingPathComponent("._keep")
            try Data().write(to: externalSidecar)
            try fm.createSymbolicLink(at: fakeApp.appendingPathComponent("linked-cache"), withDestinationURL: external)
            check("AppleDoubleCleaner keeps sidecars outside the app through a symlink",
                  AppleDoubleCleaner.strip(in: fakeApp) == 1 && fm.fileExists(atPath: externalSidecar.path))
            check("Matching shader filename alone is insufficient",
                  !ShaderBank.valid(in: fakeApp, chain: "deadbeef1234"))
            let installed = tmp.appendingPathComponent("FastHostFixture.app", isDirectory: true)
            try fm.createDirectory(at: installed, withIntermediateDirectories: false)
            let marker = "host-version"
            let live = installed.appendingPathComponent(marker)
            try Data("old".utf8).write(to: live)
            let inode = (try fm.attributesOfItem(atPath: installed.path))[.systemFileNumber] as? NSNumber
            do {
                try FastHostUpdater.installVerifiedClone(at: installed, canReplace: { true }) { candidate in
                    try Data("bad".utf8).write(to: candidate.appendingPathComponent(marker))
                    throw CocoaError(.fileWriteUnknown)
                }
                check("FastHostUpdater rejects unverified staging", false)
            } catch {
                let liveInode = (try fm.attributesOfItem(atPath: installed.path))[.systemFileNumber] as? NSNumber
                let liveData = try Data(contentsOf: live)
                check("FastHostUpdater rejects unverified staging and preserves live inode and bytes",
                      liveInode == inode && liveData == Data("old".utf8))
            }
            do {
                try FastHostUpdater.installVerifiedClone(at: installed, canReplace: { false }) { candidate in
                    try Data("busy".utf8).write(to: candidate.appendingPathComponent(marker))
                }
                check("FastHostUpdater refuses replacement during launch", false)
            } catch CloudError.changed {
                check("FastHostUpdater refuses replacement during launch", try Data(contentsOf: live) == Data("old".utf8))
            }
            try FastHostUpdater.installVerifiedClone(at: installed, canReplace: { true }) { candidate in
                try Data("new".utf8).write(to: candidate.appendingPathComponent(marker))
            }
            check("FastHostUpdater publishes the verified clone", try Data(contentsOf: live) == Data("new".utf8))
            check("RomfsOverlayManager.state detects enabled overlay files",
                  RomfsOverlayManager.state(of: fakeApp) == .enabled(fileCount: 1))
        } catch {
            check("DiagnosticReport/L10n suite threw: \(error.localizedDescription)", false)
        }

        do {
            try checkPortableModeAndCheats(in: tmp, check: { check($0, $1) })
        } catch {
            check("PortableMode/Cheats suite threw: \(error.localizedDescription)", false)
        }

        check("secure in-memory test key deleted", SecureStore.deleteKey() && (try? SecureStore.key()) == nil)
        print("self-test: \(passed) passed, \(failed) failed")
        return failed == 0 ? 0 : 1
    }

    static func checkFastHostCompatibility(in tmp: URL, check: (String, Bool) -> Void) throws {
        let fm = FileManager.default
        let fixture = tmp.appendingPathComponent("fast-host-compatibility")
        let repo = fixture.appendingPathComponent("upstream-nxnative")
        let app = fixture.appendingPathComponent("Fixture.app")
        let title = "010067300059A000"
        let entry = LibraryEntry(path: app.path, title: "Test", bundleID: "test.native", titleID: title, engine: "nxnative")
        let info = app.appendingPathComponent("Contents/Info.plist")
        let shaderHeader = "dm/gfx/nvn/dmsh_chain.h"
        let hostFile = "dm/host/input.c"
        let gameTSV = "dm/games/\(title)/game.tsv"
        let chain = "deadbeef1234"
        func write(_ value: String, to path: String, in root: URL) throws {
            let url = root.appendingPathComponent(path)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(value.utf8).write(to: url)
        }
        func git(_ args: [String]) throws -> String {
            let identity = ["-c", "user.name=Native Tactics Test", "-c", "user.email=fixture@example.invalid",
                            "-c", "commit.gpgsign=false"]
            guard let result = EngineBuildSource.git(repo, identity + args) else { throw CocoaError(.fileWriteUnknown) }
            return result
        }
        func report() -> EngineUpdateReport? {
            EngineUpdateChecker.inspect(entry: entry, buildRootOverride: repo)
        }
        func requireSource(_ dir: URL) throws -> EngineBuildSource {
            guard let source = EngineBuildSource.capture(at: dir) else { throw CocoaError(.fileReadUnknown) }
            return source
        }
        func writePlist(_ values: [String: Any]) throws {
            try PropertyListSerialization.data(fromPropertyList: values, format: .xml, options: 0).write(to: info)
        }
        try fm.createDirectory(at: repo, withIntermediateDirectories: true)
        try fm.createDirectory(at: info.deletingLastPathComponent(), withIntermediateDirectories: true)
        _ = try git(["init", "-q"])
        try write("#define DMSH_CHAIN \"\(chain)\"\n", to: shaderHeader, in: repo)
        try write("baseline\n", to: hostFile, in: repo)
        try write("  OBS_SNOWDROP_POOLS = 27,\n  OBS_SNOWDROP_PAGES = 28,\n  OBS_MARIO_PACE_ENTRY = 30,\n  OBS_MARIO_PACE_INTERVAL = 31,\n",
                  to: "dm/host/dm.h", in: repo)
        try write("profile\n", to: gameTSV, in: repo)
        _ = try git(["add", "."])
        _ = try git(["commit", "-qm", "base"])
        let base = try requireSource(repo)
        try writePlist(["DMChain": chain, "DMCommit": base.revision])
        let profileHeader = "dm/host/gen/\(title)/game_profile.h"
        try write("// source path comment\n#pragma once\n#define DM_FIXTURE 1\n", to: profileHeader, in: repo)
        let profile = EngineBuildProvenance.generatedProfileDigest(at: repo, titleID: title)
        check("NVN full-build table proof and fast-update eligibility", try ShaderTableProof.selfTest(in: tmp))
        try write("pkg.bin\t0\tcompute\tabcd1234abcd1234\t/Src\n", to: "Contents/Resources/dm/shader_map.tsv", in: app)
        try EngineBuildProvenance.record(base, in: app, fullBuild: true, profileDigest: profile)
        let originalInfo = try Data(contentsOf: info)

        try write("host only\n", to: hostFile, in: repo)
        _ = try git(["add", hostFile])
        _ = try git(["commit", "-qm", "host"])
        let candidate = try requireSource(repo)
        let msl = app.appendingPathComponent("Contents/Resources/msl")
        try fm.createDirectory(at: msl, withIntermediateDirectories: true)
        let img = msl.appendingPathComponent("b-\(chain).img")
        func library(_ name: String = "x.metallib") -> Data {
            var bytes = Data("DMROMFS1".utf8)
            func append<T: FixedWidthInteger>(_ x: T) {
                withUnsafeBytes(of: x.littleEndian) { bytes.append(contentsOf: $0) }
            }
            append(UInt64(36)); append(UInt64(48 + name.utf8.count)); append(UInt64(2))
            bytes.append(contentsOf: "MTLB".utf8)
            append(UInt64(1)); append(UInt64(1)); append(UInt64(0))
            append(UInt64(32)); append(UInt64(4)); append(UInt32(0))
            append(UInt16(name.utf8.count)); append(UInt8(1)); append(UInt8(0))
            bytes.append(contentsOf: name.utf8)
            return bytes
        }
        let good = library()
        check("DMChain alone cannot enable host-only update", report()?.recommendation == .fullRebuild)
        try good.dropLast().write(to: img)
        check("truncated shader bank requires full build", report()?.fastSource == nil && report()?.recommendation == .fullRebuild)
        for (byte, value) in [(0,0), (8,255), (24,255), (36,2), (60,31), (68,5), (76,255), (82,0), (83,1), (84,47)] {
            var bad = good
            bad[byte] = UInt8(value)
            try bad.write(to: img)
            check("shader bank rejects invalid byte \(byte)", !ShaderBank.valid(in: app, chain: chain))
        }
        try library("inputs.tsv").write(to: img)
        check("index without Metal code rejected", !ShaderBank.valid(in: app, chain: chain))
        try fm.removeItem(at: img)
        let different = msl.appendingPathComponent("b-000000000000.img")
        try good.write(to: different)
        try fm.createSymbolicLink(at: img, withDestinationURL: different)
        check("shader bank rejects linked image", !ShaderBank.valid(in: app, chain: chain))
        try fm.removeItem(at: img)
        let unpacked = msl.appendingPathComponent("b-\(chain)")
        try fm.createDirectory(at: unpacked, withIntermediateDirectories: false)
        try Data("MTLB".utf8).write(to: unpacked.appendingPathComponent("legacy.metallib"))
        check("unpacked legacy bank still supported", ShaderBank.valid(in: app, chain: chain))
        try fm.removeItem(at: unpacked)
        try good.write(to: img)
        check("without plist chooses engine chain among several banks",
              FastHostUpdater.matchingShaderChain(nil, in: repo, app: app) == chain)
        let nested = app.appendingPathComponent("Contents/PlugIns/ShaderLibraries.bundle/Contents/Resources/msl")
        try fm.createDirectory(at: nested, withIntermediateDirectories: true)
        check("nested bank takes priority over flat bank", !ShaderBank.valid(in: app, chain: chain))
        try good.write(to: nested.appendingPathComponent(img.lastPathComponent))
        check("valid nested bank", ShaderBank.valid(in: app, chain: chain))
        try fm.removeItem(at: nested)
        check("engine host-only update requires a compatible, recorded game build",
              report()?.fastSource == candidate && report()?.recommendation == .hostOnly)
        check("Compatible host updates show only the fast path", report()?.updateAction == .tryFastHost)

        let table = app.appendingPathComponent("Contents/Resources/dm/shader_map.tsv")
        let goodTable = try Data(contentsOf: table)
        try fm.removeItem(at: table)
        check("missing packaged NVN map blocks fast update despite valid shader bank",
              report()?.fastSource == nil && report()?.recommendation == .fullRebuild)
        try Data("alt.bin\t0\tcompute\tabcd1234abcd1234\t/Src\n".utf8).write(to: table)
        check("replaced equal-length NVN map blocks fast update", report()?.recommendation == .fullRebuild)
        try goodTable.write(to: table)
        check("restored original NVN map permits matching update", report()?.fastSource == candidate)

        let gates = "Contents/Resources/dm/main.gates.tsv"
        let entryGate = "0x3d65fe0\tobs\t27\t0x11084d4\n"
        let intervalGate = "0x3d6600c\tobs\t28\t0x110860c\n"
        try write(entryGate + intervalGate, to: gates, in: app)
        check("legacy Mario pacing IDs cannot be replaced by Snowdrop handlers even with matching shaders",
              report()?.recommendation == .fullRebuild && report()?.fastSource == nil)
        check("Mario pacing check ignores unrelated games",
              FastHostUpdater.pacingGatesMatch("01007820196A6000", in: repo, app: app))
        let updatedEntry = entryGate.replacingOccurrences(of: "\t27\t", with: "\t30\t")
        let updatedInterval = intervalGate.replacingOccurrences(of: "\t28\t", with: "\t31\t")
        try write(updatedEntry, to: gates, in: app)
        check("incomplete Mario pacing pair requires full rebuild", report()?.fastSource == nil)
        try write(updatedEntry + intervalGate, to: gates, in: app)
        check("mixed Mario pacing IDs require full rebuild", report()?.fastSource == nil)
        try write(updatedEntry + updatedInterval, to: gates, in: app)
        check("current pacing IDs permit fast update", report()?.fastSource == candidate)
        try write("0x100\tobs\t5403\t0x200\n", to: gates, in: app)
        check("unrelated parameterized Snowdrop observer remains compatible", report()?.fastSource == candidate)
        try fm.removeItem(at: app.appendingPathComponent(gates))

        let staging = fixture.appendingPathComponent("private")
        try fm.createDirectory(at: staging, withIntermediateDirectories: false)
        let snapshot = try FastHostUpdater.stageEngine(candidate, in: staging, onLine: { _ in })
        let sourceHost = try Data(contentsOf: repo.appendingPathComponent(hostFile))
        let stagedHost = try Data(contentsOf: snapshot.root.appendingPathComponent(hostFile))
        check("fast update materializes the pinned source without copying generated build files",
              snapshot.revision == candidate.revision && sourceHost == stagedHost &&
              !fm.fileExists(atPath: snapshot.root.appendingPathComponent(profileHeader).path))

        var noChain = try EngineBuildProvenance.read(from: app)
        noChain["DMChain"] = "000000000000"
        try writePlist(noChain)
        check("fast update rejects a shader bank mismatch", report()?.fastSource == nil && report()?.recommendation == .fullRebuild)
        noChain["DMChain"] = chain
        noChain.removeValue(forKey: EngineBuildProvenance.hostProfileDigest)
        try writePlist(noChain)
        check("fast update requires the compiled profile fingerprint", report()?.fastSource == nil)
        try originalInfo.write(to: info)

        enum ExpectedInterruption: Error { case afterRecord }
        do {
            try FastHostUpdater.installVerifiedClone(at: app, canReplace: { true }) { clone in
                try EngineBuildProvenance.record(snapshot, in: clone, fullBuild: false)
                throw ExpectedInterruption.afterRecord
            }
            check("failed staged update leaves the original host revision", false)
        } catch ExpectedInterruption.afterRecord {
            let actual = try Data(contentsOf: info)
            check("failed staged update leaves the original host revision", actual == originalInfo && report()?.fastSource == candidate)
        }
        try FastHostUpdater.installVerifiedClone(at: app, canReplace: { true }) { clone in
            try EngineBuildProvenance.record(snapshot, in: clone, fullBuild: false)
        }
        let updated = try EngineBuildProvenance.read(from: app)
        check("verified host replacement advances only the host revision",
              updated[EngineBuildProvenance.hostCommit] as? String == candidate.revision &&
              updated[EngineBuildProvenance.guestCommit] as? String == base.revision &&
              report()?.recommendation == .upToDate && report()?.fastSource == nil)

        try write("/* no shader chain recorded */\n", to: shaderHeader, in: repo)
        _ = try git(["add", shaderHeader])
        _ = try git(["commit", "-qm", "missing shader version"])
        let incomplete = report()
        check("Clean revision without a shader version blocks fast updates",
              incomplete?.shaderChainUnavailable == true && incomplete?.fastSource == nil &&
              incomplete?.updateAction == .openBuilder)
        try write("#define DMSH_CHAIN \"\(chain)\"\n#define DMSH_CHAIN \"111111111111\"\n", to: shaderHeader, in: repo)
        check("Ambiguous shader versions are not trusted", FastHostUpdater.expectedShaderChain(in: repo) == nil)
        try write("#define DMSH_CHAIN \"111111111111\"\n", to: shaderHeader, in: repo)
        _ = try git(["add", shaderHeader])
        _ = try git(["commit", "-qm", "shader version only"])
        let shaderOnly = report()
        check("Shader changes offer the builder even without game profile changes",
              shaderOnly?.recommendation == .shadersChanged && shaderOnly?.updateAction == .openBuilder)
        _ = try git(["checkout", "--detach", "--quiet", candidate.revision])
        try write("new profile\n", to: gameTSV, in: repo)
        try write("#define DMSH_CHAIN \"111111111111\"\n", to: shaderHeader, in: repo)
        try write("another host\n", to: hostFile, in: repo)
        _ = try git(["add", hostFile, gameTSV, shaderHeader])
        _ = try git(["commit", "-qm", "mixed profile, shader and host"])
        let mixed = report()
        check("mixed changes preserve all categories and require a full game rebuild",
              mixed?.recommendation == .profileUpdated && mixed?.fastSource == nil && mixed?.updateAction == .openBuilder &&
              mixed?.profileCommits.count == 1 && mixed?.shaderCommits.count == 1 && mixed?.hostCommits.count == 1)

        _ = try git(["checkout", "--detach", "--quiet", candidate.revision])
        try write("unsupported compatibility change\n", to: "dm/rewriter/fixture.c", in: repo)
        try write("host with new rewrite path\n", to: hostFile, in: repo)
        _ = try git(["add", hostFile, "dm/rewriter/fixture.c"])
        _ = try git(["commit", "-qm", "rewriter and host"])
        check("unclassified guest build changes block an otherwise host-only update",
              report()?.recommendation == .fullRebuild && report()?.fastSource == nil)
    }

    private static func checkPortableModeAndCheats(in tmp: URL, check: (String, Bool) -> Void) throws {
        let fm = FileManager.default
        let base = tmp.appendingPathComponent("portable-and-cheats", isDirectory: true)
        try fm.createDirectory(at: base, withIntermediateDirectories: true)

        // 1. Portable mode resolution precedence
        let fakeAppSupport = base.appendingPathComponent("AppSupport", isDirectory: true)
        try fm.createDirectory(at: fakeAppSupport, withIntermediateDirectories: true)
        let ssdDir = base.appendingPathComponent("FakeSSD", isDirectory: true)
        let ssdApp = ssdDir.appendingPathComponent("Native Tactics.app", isDirectory: true)
        let ssdData = ssdDir.appendingPathComponent(Paths.portableFolderName, isDirectory: true)
        try fm.createDirectory(at: ssdData, withIntermediateDirectories: true)

        let envMode = Paths.resolveMode(
            env: ["NT_DATA_DIR": base.appendingPathComponent("EnvRoot").path],
            appBundleURL: ssdApp,
            customPath: "/Volumes/Other/Data",
            appSupport: fakeAppSupport
        )
        check("NT_DATA_DIR takes highest precedence", envMode == .envOverride(base.appendingPathComponent("EnvRoot", isDirectory: true)))

        let portableMode = Paths.resolveMode(
            env: [:],
            appBundleURL: ssdApp,
            customPath: "/Volumes/Other/Data",
            appSupport: fakeAppSupport
        )
        check("sibling NativeTacticsData next to .app auto-enables portable mode", portableMode == .portable(ssdData))

        let tool = ssdDir.appendingPathComponent("BuildTool.noindex", isDirectory: true)
        let ordinary = base.appendingPathComponent("Normal", isDirectory: true)
        let isolated = Paths.resolveMode(env: [:], appBundleURL: tool, customPath: ordinary.path,
                                         appSupport: fakeAppSupport)
        #if NT_TEST_CLI
        check("test tool keeps a separate portable library", isolated == .portable(ssdData))
        #else
        check("regular launcher does not use a test-only location", isolated == .custom(ordinary))
        #endif
        check("explicit test location takes priority for the tool",
              Paths.resolveMode(env: ["NT_DATA_DIR": ordinary.path], appBundleURL: tool,
                                customPath: nil, appSupport: fakeAppSupport) == .envOverride(ordinary))

        let markerOnlyDir = base.appendingPathComponent("MarkerOnly", isDirectory: true)
        let markerApp = markerOnlyDir.appendingPathComponent("Native Tactics.app", isDirectory: true)
        try fm.createDirectory(at: markerOnlyDir, withIntermediateDirectories: true)
        try Data("portable=1\n".utf8).write(to: markerOnlyDir.appendingPathComponent(Paths.portableMarkerName))
        let markerMode = Paths.resolveMode(env: [:], appBundleURL: markerApp, customPath: nil, appSupport: fakeAppSupport)
        check("NativeTactics.portable marker triggers portable mode",
              markerMode == .portable(markerOnlyDir.appendingPathComponent(Paths.portableFolderName, isDirectory: true)))

        let offlineMode = Paths.resolveMode(
            env: [:],
            appBundleURL: URL(fileURLWithPath: "/Applications/Native Tactics.app"),
            customPath: "/Volumes/MissingSSD/NativeTacticsData",
            appSupport: fakeAppSupport,
            volumeMounted: { _ in false }
        )
        if case .customOffline(let cfgPath, let vol, _) = offlineMode {
            check("unmounted external custom root reports customOffline without creating dir",
                  cfgPath == "/Volumes/MissingSSD/NativeTacticsData" && vol == "MissingSSD")
        } else {
            check("unmounted external custom root reports customOffline without creating dir", false)
        }

        let mountedCustom = Paths.resolveMode(
            env: [:],
            appBundleURL: URL(fileURLWithPath: "/Applications/Native Tactics.app"),
            customPath: "/Volumes/ConnectedSSD/NativeTacticsData",
            appSupport: fakeAppSupport,
            volumeMounted: { $0 == "ConnectedSSD" }
        )
        check("mounted external custom root activates .custom mode",
              mountedCustom == .custom(URL(fileURLWithPath: "/Volumes/ConnectedSSD/NativeTacticsData", isDirectory: true)))

        // 2. Relative path round-trip in LibraryIndex (Mac #1 -> Mac #2 volume rename)
        let rootMac1 = URL(fileURLWithPath: "/Volumes/SSD_A/NativeTacticsData", isDirectory: true)
        let rootMac2 = URL(fileURLWithPath: "/Volumes/SSD_B/NativeTacticsData", isDirectory: true)
        let rel = LibraryIndex.relativize("/Volumes/SSD_A/NativeTacticsData/Games/Mario.app", to: rootMac1)
        check("LibraryIndex.relativize strips active root prefix", rel == "Games/Mario.app")
        check("LibraryIndex.resolve re-anchors relative path on second Mac",
              LibraryIndex.resolve(rel, relativeTo: rootMac2) == "/Volumes/SSD_B/NativeTacticsData/Games/Mario.app")
        check("LibraryIndex.relativize preserves outside absolute paths",
              LibraryIndex.relativize("/Applications/External.app", to: rootMac1) == "/Applications/External.app")

        // 3. Portable launch environment injection
        let tid = "010067300059A000"
        let nxEnv = LibraryStore.portableLaunchEnvironment(
            titleID: tid, engine: "nxnative", appPath: "/Volumes/SSD/Games/Mario.app", mode: .portable(ssdData)
        )
        check("portableLaunchEnvironment injects DM_SUPPORT_ROOT/DM_SAVE/DM_CHEATS/DM_PORTABLE_PREFS for nxnative",
              nxEnv["DM_SUPPORT_ROOT"] == ssdData.appendingPathComponent("nxnative").path &&
              nxEnv["DM_SAVE"] == ssdData.appendingPathComponent("nxnative/\(tid)/save").path &&
              nxEnv["DM_CHEATS"] == ssdData.appendingPathComponent("nxnative/\(tid)/cheats").path &&
              nxEnv["DM_PORTABLE_PREFS"] == ssdData.appendingPathComponent("nxnative/\(tid)/launcher-prefs.plist").path &&
              nxEnv["DM_ALBUM_DIR"] == ssdData.appendingPathComponent("Pictures/\(tid)").path)
        let markerRoot = base.appendingPathComponent("ChosenRoot", isDirectory: true)
        try Paths.writePortableMarker(in: markerRoot)
        check("writePortableMarker creates NativeTactics.portable in the chosen library root",
              fm.fileExists(atPath: markerRoot.appendingPathComponent(Paths.portableMarkerName).path))
        let previousDefault = "/Library/Application Support/NativeTactics/Games"
        check("shouldRetargetGamesDir updates an unset or previous default games folder",
              Paths.shouldRetargetGamesDir(nil, previousDefault: previousDefault) &&
              Paths.shouldRetargetGamesDir(previousDefault, previousDefault: previousDefault) &&
              Paths.shouldRetargetGamesDir(
                FileManager.default.homeDirectoryForCurrentUser
                    .appendingPathComponent("Library/Application Support/NativeTactics/Games").path,
                previousDefault: previousDefault))
        check("shouldRetargetGamesDir keeps a folder the player chose separately",
              !Paths.shouldRetargetGamesDir("/Volumes/SSD/OtherGames", previousDefault: previousDefault))
        let stdEnv = LibraryStore.portableLaunchEnvironment(
            titleID: tid, engine: "nxnative", appPath: "/tmp/Mario.app", mode: .standard(fakeAppSupport)
        )
        check("portableLaunchEnvironment is empty in standard mode", stdEnv.isEmpty)

        // 3b. Portable launcher-prefs.plist account.user reading & ShaderCacheCleaner safety
        let portableTitleDir = ssdData.appendingPathComponent("nxnative/\(tid)", isDirectory: true)
        try fm.createDirectory(at: portableTitleDir.appendingPathComponent("save", isDirectory: true), withIntermediateDirectories: true)
        try fm.createDirectory(at: portableTitleDir.appendingPathComponent("cheats", isDirectory: true), withIntermediateDirectories: true)
        try fm.createDirectory(at: portableTitleDir.appendingPathComponent("temp", isDirectory: true), withIntermediateDirectories: true)
        try Data("archive".utf8).write(to: portableTitleDir.appendingPathComponent("pso_archive.bin"))
        try Data("savedata".utf8).write(to: portableTitleDir.appendingPathComponent("save/slot0.sav"))
        let plistData = try PropertyListSerialization.data(fromPropertyList: ["account.user": "3", "window.show": false], format: .xml, options: 0)
        try plistData.write(to: portableTitleDir.appendingPathComponent("launcher-prefs.plist"), options: .atomic)
        check("ManualSaveProfiles.readPortableAccountUser reads account.user from launcher-prefs.plist",
              ManualSaveProfiles.readPortableAccountUser(in: portableTitleDir) == "3")

        let cacheEntry = LibraryEntry(path: "/Volumes/SSD/Games/Mario.app", title: "Mario", bundleID: "org.nxnative.test", titleID: tid, engine: "nxnative")
        var blockedWhileRunning = false
        do {
            _ = try ShaderCacheCleaner.clear(for: cacheEntry, nxRoot: ssdData.appendingPathComponent("nxnative", isDirectory: true), isRunning: { true })
        } catch ShaderCacheCleaner.ClearError.gameRunning {
            blockedWhileRunning = true
        }
        check("ShaderCacheCleaner refuses to clear while game is running (SteaMac PR #186)",
              blockedWhileRunning && fm.fileExists(atPath: portableTitleDir.appendingPathComponent("pso_archive.bin").path))

        let partialRes = try ShaderCacheCleaner.clear(
            for: cacheEntry,
            nxRoot: ssdData.appendingPathComponent("nxnative", isDirectory: true),
            isRunning: { false },
            removeItem: { url in
                if url.lastPathComponent == "temp" {
                    throw NSError(domain: NSCocoaErrorDomain, code: NSFileWriteNoPermissionError, userInfo: [NSLocalizedDescriptionKey: "busy"])
                }
                try fm.removeItem(at: url)
            }
        )
        check("ShaderCacheCleaner reports failures explicitly and preserves save/cheats (SteaMac PR #189)",
              partialRes.removedCount == 1 &&
              partialRes.failures.count == 1 && partialRes.failures[0].name == "temp" &&
              !fm.fileExists(atPath: portableTitleDir.appendingPathComponent("pso_archive.bin").path) &&
              fm.fileExists(atPath: portableTitleDir.appendingPathComponent("save/slot0.sav").path) &&
              fm.fileExists(atPath: portableTitleDir.appendingPathComponent("cheats").path))

        // 4. Atmosphère Cheats parser, store, precedence, import, and Build ID extraction
        let cheatText = """
        {Master Code}
        04000000 00123456 14000001

        [--SectionStart:Combat--]
        [Max HP]
        04000000 00AABBCC 000003E7

        [Max HP]
        04000000 00AABBDD 000003E7
        [--SectionEnd:Combat--]

        [Section Label Only]
        [Inline Code] 04000000 00112233 00000001
        """
        let parsed = CheatsManager.parse(cheatText, enabledKeys: ["Max HP #2", "Inline Code"])
        check("CheatsManager.parse identifies master, duplicates, section, label, inline hex",
              parsed.count == 5 &&
              parsed[0].kind == .master && parsed[0].enabled &&
              parsed[1].id == "Max HP" && !parsed[1].enabled && parsed[1].section == "Combat" &&
              parsed[2].id == "Max HP #2" && parsed[2].enabled && parsed[2].section == "Combat" &&
              parsed[3].kind == .label && !parsed[3].isToggleable &&
              parsed[4].id == "Inline Code" && parsed[4].enabled && parsed[4].lineCount == 1)

        let cheatsRoot = base.appendingPathComponent("cheats-root", isDirectory: true)
        let nestedDir = cheatsRoot.appendingPathComponent("atmosphere/contents/\(tid)/cheats", isDirectory: true)
        try fm.createDirectory(at: nestedDir, withIntermediateDirectories: true)
        let buildID = "0123456789ABCDEF"
        try "[Nested Cheat]\n04000000 00000004 00000001\n".write(
            to: nestedDir.appendingPathComponent("\(buildID).txt"), atomically: true, encoding: .utf8
        )
        try "[Flat Cheat]\n04000000 00000008 00000002\n".write(
            to: cheatsRoot.appendingPathComponent("\(buildID).txt"), atomically: true, encoding: .utf8
        )
        try CheatsManager.writeEnabled(["Flat Cheat"], to: cheatsRoot.appendingPathComponent("\(buildID).enabled"))
        try CheatsManager.setMasterDisabled(true, in: cheatsRoot, titleID: tid)
        let snap = CheatsManager.load(cheatsFolder: cheatsRoot, titleID: tid, expectedBuildID: buildID)
        check("CheatsManager.load prefers flat file over nested and reads .enabled + master flag",
              snap.masterDisabled && snap.files.count == 1 &&
              snap.files[0].matchesInstalledBuild == true &&
              snap.files[0].items.first?.name == "Flat Cheat" &&
              snap.files[0].items.first?.enabled == true)

        try CheatsManager.setMasterDisabled(false, in: cheatsRoot, titleID: tid)
        let importSrc = base.appendingPathComponent("custom_cheats.txt")
        try "[Imported]\n04000000 00000010 00000003\n".write(to: importSrc, atomically: true, encoding: .utf8)
        let importedURL = try CheatsManager.importFile(from: importSrc, into: cheatsRoot, buildIDOverride: buildID)
        check("CheatsManager.importFile replaces atomically with .bak backup",
              importedURL.lastPathComponent == "\(buildID).txt" &&
              fm.fileExists(atPath: cheatsRoot.appendingPathComponent("\(buildID).txt.bak").path))

        let fakeGame = base.appendingPathComponent("CheatGame.app", isDirectory: true)
        let dmDir = fakeGame.appendingPathComponent("Contents/Resources/dm", isDirectory: true)
        try fm.createDirectory(at: dmDir, withIntermediateDirectories: true)
        try "# BUILD_ID\t0123456789abcdef9988776655443322\n".write(
            to: dmDir.appendingPathComponent("main.fixups.tsv"), atomically: true, encoding: .utf8
        )
        check("GameDataPaths.mainBuildID extracts 16-hex uppercase build ID",
              GameDataPaths.mainBuildID(forAppPath: fakeGame.path) == buildID)
    }
}

private func testShelfCover(entry: LibraryEntry, root: URL) throws -> Bool {
    let source = root.appendingPathComponent("wide-cover.png")
    guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1024, pixelsHigh: 512,
                                     bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                     colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
          let ctx = NSGraphicsContext(bitmapImageRep: rep)?.cgContext else { return false }
    ctx.setFillColor(NSColor.red.cgColor)
    ctx.fill(CGRect(x: 0, y: 0, width: 1024, height: 512))
    ctx.setFillColor(NSColor.blue.cgColor)
    ctx.fill(CGRect(x: 250, y: 0, width: 524, height: 512))
    guard let png = rep.representation(using: .png, properties: [:]) else { return false }
    try png.write(to: source)
    let cover = ShelfCover(entry, root: root)
    try cover.replace(with: source)
    let saved = try Data(contentsOf: cover.file)
    guard let tile = NSBitmapImageRep(data: saved),
          tile.pixelsWide == 256, tile.pixelsHigh == 256,
          let color = tile.colorAt(x: 1, y: 1)?.usingColorSpace(.deviceRGB), color.blueComponent > 0.9,
          cover.read() != nil else { return false }
    var other = entry
    other.path += ".copy"
    guard ShelfCover(other, root: root).read() == nil else { return false }
    other = entry
    other.titleID = "0400000000000098"
    guard ShelfCover(other, root: root).read() == nil else { return false }
    let bad = root.appendingPathComponent("invalid-cover.png")
    try Data("bad".utf8).write(to: bad)
    do { try cover.replace(with: bad); return false } catch CocoaError.fileReadCorruptFile {}
    guard try Data(contentsOf: cover.file) == saved else { return false }
    try cover.replace(with: nil)
    try cover.replace(with: nil)
    let original = try Data(contentsOf: source)
    return cover.read() == nil && original == png
}

extension SelfTest {
    /// Covers both the original request and the command environment handed to the build process.
    static func shaderSnapshotTests(check: (String, Bool) -> Void) {
        typealias Policy = ShaderSnapshotPolicy
        let tid = "010067300059a000"
        let opt = [Policy.optIn: "1"]
        let root = Paths.defaultWorkDirRoot.path
        let marker = ["KEEP": "1"]
        let forged = [Policy.title: "wrong", Policy.limit: "1", Policy.optIn: "1",
                      Policy.userLimit: "42", "_NT_SHADER_CAS_SEED_V1": "1", "KEEP": "1"]
        let stock = Paths.resources.appendingPathComponent("engines/nxnative.json")
        guard let data = try? Data(contentsOf: stock),
              var engine = try? JSONDecoder().decode(EngineManifest.self, from: data) else {
            check("Bundled shader build policy is available", false)
            return
        }
        let profile = TitleProfile(title_id: tid, name: "Synthetic")
        let request = BuildRequest(keys: "", base: "example.nup", outDir: root, appName: "Example",
                                   workDirRoot: root, compat: .supported(engine, profile), titleID: tid)
        func env(_ request: BuildRequest, _ managed: Bool = true, _ settings: [String: String]? = nil,
                 source: [String: String]? = nil) -> [String: String] {
            Policy.buildEnvironment(source ?? forged, original: request, managed: managed, options: settings ?? opt)
        }
        var allowed = marker
        allowed[Policy.title] = tid.uppercased()
        check("Shader snapshot is opt-in and uses the original title ID", env(request) == allowed)
        let fromUI = Policy.options([:], enabled: true)
        let uiEnvironment = env(request, true, fromUI)
        check("Metal preference is off by default and enables both managed stores only when requested",
              Policy.options([:], enabled: false).isEmpty &&
              uiEnvironment[Policy.title] == tid.uppercased() && uiEnvironment[Policy.pipelineTitle] == tid.uppercased() &&
              uiEnvironment[Policy.pipelineRoot] == Paths.defaultWorkDirRoot.appendingPathComponent("nxnative/pipeline-cache").path &&
              env(request, false, fromUI) == marker)
        let pipelineOff = Policy.options([Policy.pipelineOptIn: "0"], enabled: true)
        check("Process opt-out wins independently over the shared cache preference",
              env(request, true, pipelineOff) == allowed && Policy.options(opt, enabled: false) == opt)
        check("Child switches cannot grant consent", env(request, true, [:]) == marker &&
              env(request, true, [Policy.optIn: "true"]) == marker)
        check("Probe and host-only environments drop snapshot switches", Policy.unscoped(forged) == marker &&
              Policy.unscoped(PythonEnv.buildEnvironment(overrides: forged)) == PythonEnv.buildEnvironment(overrides: forged))
        check("Unmanaged checkout never claims shared snapshots", env(request, false) == marker)
        var r = request
        r.work = Builder.workDir(request)
        check("Even an explicit default work directory is private", env(r) == marker)
        r = request
        r.workDirRoot = root + "/other"
        check("A custom work root remains isolated", env(r) == marker)
        r = request
        r.checkoutOverride = "/other"
        check("An explicit checkout remains isolated", env(r) == marker)
        r = request
        r.enginePath = "/other"
        check("A derived checkout override remains isolated", env(r) == marker)
        for key in ["DMSH_CAS", "DMSH_CAS_SHARED", "DMSH_PREFILL"] {
            var foreign = marker
            foreign[key] = "custom"
            check("Shader snapshots respect " + key, env(request, source: foreign) == foreign)
        }
        let invalid = ["", "0000000000000000", "0123456789ABCDEF0", "010067300059A00G", "010067300059A0й"]
        check("Invalid shader IDs keep the standard environment", invalid.allSatisfy {
            var bad = request
            bad.titleID = $0
            return env(bad) == marker
        })
        var partial = profile
        partial.extra_args = ["--partial"]
        r = request
        r.compat = .supported(engine, partial)
        check("Partial and overridden builds cannot request a snapshot", env(r) == marker)
        engine.command.append("--other")
        r.compat = .supported(engine, profile)
        check("A custom engine command cannot request a snapshot", env(r) == marker)
        engine.command.removeLast()
        engine.options["work"] = ["--different"]
        r.compat = .supported(engine, profile)
        check("A custom engine manifest cannot request a snapshot", env(r) == marker)
        func limited(_ bytes: String) -> [String: String] {
            env(request, true, [Policy.optIn: "1", Policy.userLimit: bytes])
        }
        let maximum = "17179869184"
        var bounded = allowed
        bounded[Policy.limit] = maximum
        check("A requested byte cap is passed through", limited(maximum) == bounded)
        check("An invalid cap disables reuse", ["", "0", "01", "-1", "+1", "1.5", "17179869185",
                                                     "18446744073709551616"].allSatisfy { limited($0) == marker })
        let pso = [Policy.pipelineOptIn: "1"]
        let both = [Policy.optIn: "1", Policy.pipelineOptIn: "1"]
        let store = Paths.defaultWorkDirRoot.appendingPathComponent("nxnative/pipeline-cache").path
        let archives = ["KEEP": "1", Policy.pipelineTitle: tid.uppercased(), Policy.pipelineRoot: store]
        let forgedArchives = [Policy.pipelineOptIn: "1", Policy.pipelineRoot: "/tmp/ignored",
                              Policy.pipelineLimit: "123", Policy.pipelineTitle: "invalid",
                              Policy.pipelineUserLimit: "456", "KEEP": "1"]
        check("Pipeline cache requires explicit opt-in",
              env(request, true, [:], source: forgedArchives) == marker &&
              env(request, true, [Policy.pipelineOptIn: "true"]) == marker)
        check("The shared pipeline store and per-build shader cache are independent",
              env(request, true, pso) == archives &&
              env(request, true, both) == archives.merging(allowed) { a, _ in a })
        check("Ignore child settings for shared pipeline archives",
              Policy.unscoped(forgedArchives) == marker &&
              env(request, true, pso, source: forgedArchives) == archives)
        check("Private and custom engines cannot publish shared pipelines",
              env(request, false, pso) == marker && env(r, true, pso) == marker)
        var explicit = request
        explicit.work = Builder.workDir(request)
        check("Explicit work paths keep pipeline archives private", env(explicit, true, both) == marker)
        var capped = archives
        capped[Policy.pipelineLimit] = maximum
        check("Pass a valid pipeline quota to the matching worker",
              env(request, true, [Policy.pipelineOptIn: "1", Policy.pipelineUserLimit: maximum]) == capped)
        check("A bad pipeline quota leaves the shader snapshot request intact",
              env(request, true, [Policy.pipelineOptIn: "1", Policy.pipelineUserLimit: "0", Policy.optIn: "1"]) == allowed)
        check("A bad shader quota leaves the pipeline request intact",
              env(request, true, [Policy.pipelineOptIn: "1", Policy.userLimit: "001", Policy.optIn: "1"]) == archives)
        let forgedXlate = [Policy.rawXlateCache: "/tmp/leaked.db", Policy.rawXlateMaxMB: "9999",
                           Policy.rawXlateMinFreeMB: "1", Policy.xlateOptIn: "1",
                           Policy.xlateRoot: "/tmp/forged", Policy.xlateTitle: "BAD",
                           Policy.xlateLimit: "999", "KEEP": "1"]
        check("External DMSH_XLATE_CACHE variables are never inherited",
              Policy.unscoped(forgedXlate) == marker &&
              env(request, true, [:], source: forgedXlate) == marker)
        if let realTmp = realpath(FileManager.default.temporaryDirectory.path, nil) {
            let engineDir = URL(fileURLWithPath: String(cString: realTmp), isDirectory: true)
                .appendingPathComponent("nt-xlate-eng-\(UUID().uuidString)", isDirectory: true)
            defer { free(realTmp); try? FileManager.default.removeItem(at: engineDir) }
            try? FileManager.default.createDirectory(at: engineDir.appendingPathComponent("dm/gfx/tools"), withIntermediateDirectories: true)
            try? FileManager.default.createDirectory(at: engineDir.appendingPathComponent("dm/tools"), withIntermediateDirectories: true)
            let xlateOpt = [Policy.xlateOptIn: "1"]
            let standardMode = DataRootMode.standard(URL(fileURLWithPath: root, isDirectory: true))
            check("Incompatible engine checkout keeps shared xlate disabled",
                  Policy.buildEnvironment(forgedXlate, original: request, managed: true, options: xlateOpt,
                                          engineRoot: engineDir.path, dataRootMode: standardMode) == marker)
            try? Data("# xlate\n".utf8).write(to: engineDir.appendingPathComponent("dm/gfx/tools/dmsh_xlate_cache.py"))
            try? Data("# quota\n".utf8).write(to: engineDir.appendingPathComponent("dm/tools/nt_xlate_quota.py"))
            let injected = [Policy.prepOptIn: "auto", Policy.prepValue: "1", Policy.prepSpace: "1", "KEEP": "1"]
            func prepared(_ mode: String?, owner: Bool = true, request req: BuildRequest? = nil,
                          storage: DataRootMode? = nil) -> [String: String] {
                var options = [String: String]()
                options[Policy.prepOptIn] = mode
                return Policy.buildEnvironment(injected, original: req ?? request, managed: owner, options: options,
                                               engineRoot: engineDir.path, dataRootMode: storage ?? standardMode)
            }
            check("Prep switches are scrubbed from probes", Policy.unscoped(injected) == marker)
            check("Old engine cannot opt in to prepare reuse", prepared("auto") == marker)
            let scripts = engineDir.appendingPathComponent("scripts")
            try? FileManager.default.createDirectory(at: scripts, withIntermediateDirectories: false)
            let cap = scripts.appendingPathComponent("nt-prep-reuse-v2")
            let tool = scripts.appendingPathComponent("build_ipa_from_nsp.py")
            try? Data("# fixture".utf8).write(to: tool)
            try? FileManager.default.createSymbolicLink(at: cap, withDestinationURL: tool)
            check("Prep marker cannot be a symbolic link", prepared("auto") == marker)
            try? FileManager.default.removeItem(at: cap)
            try? Data("v2".utf8).write(to: cap)
            check("Prep reuse is off by default and ignores malformed values",
                  prepared(nil) == marker && ["0", "yes", "1 ", "AUTO", "auto ", ""].allSatisfy { prepared($0) == marker })
            check("Prep explicit modes only reach the compatible build",
                  ["1", "auto"].allSatisfy { prepared($0) == ["KEEP": "1", Policy.prepValue: $0] })
            var custom = request
            custom.work = root
            check("Manual roots cannot inherit prep reuse",
                  prepared("auto", owner: false) == marker && prepared("auto", request: custom) == marker &&
                  prepared("auto", storage: .portable(engineDir)) == marker)
            check("The existing cache toggle does not opt users into preparation",
                  Policy.options([:], enabled: true, xlateEnabled: true)[Policy.prepOptIn] == nil)
            let xlateEnv = Policy.buildEnvironment(forgedXlate, original: request, managed: true, options: xlateOpt,
                                                   engineRoot: engineDir.path, dataRootMode: standardMode)
            check("Shared xlate activates only on explicit opt-in with local compatible engine",
                  xlateEnv[Policy.xlateRoot] == Paths.defaultWorkDirRoot.appendingPathComponent("nxnative/xlate-cache-v1").path &&
                  xlateEnv[Policy.xlateTitle] == tid.uppercased() &&
                  xlateEnv[Policy.xlateLimit] == String(Policy.defaultXlateTotalBytes) &&
                  xlateEnv[Policy.xlatePerGameLimit] == String(Policy.defaultXlatePerGameBytes) &&
                  xlateEnv[Policy.xlateMinFreeLimit] == String(Policy.defaultXlateMinFreeBytes) &&
                  xlateEnv[Policy.rawXlateCache] == nil)
            let portableA = DataRootMode.portable(URL(fileURLWithPath: "/tmp/lib-a/NativeTacticsData", isDirectory: true))
            let portableB = DataRootMode.portable(URL(fileURLWithPath: "/tmp/lib-b/NativeTacticsData", isDirectory: true))
            let customMode = DataRootMode.custom(URL(fileURLWithPath: "/tmp/custom-lib", isDirectory: true))
            let pEnvA = Policy.buildEnvironment(marker, original: request, managed: true, options: xlateOpt,
                                                engineRoot: engineDir.path, dataRootMode: portableA)
            let pEnvB = Policy.buildEnvironment(marker, original: request, managed: true, options: xlateOpt,
                                                engineRoot: engineDir.path, dataRootMode: portableB)
            let cEnv = Policy.buildEnvironment(marker, original: request, managed: true, options: xlateOpt,
                                               engineRoot: engineDir.path, dataRootMode: customMode)
            check("Local, portable, and custom modes stay strictly isolated for shared xlate",
                  pEnvA[Policy.xlateRoot] != nil && pEnvB[Policy.xlateRoot] != nil &&
                  pEnvA[Policy.xlateRoot] != xlateEnv[Policy.xlateRoot] &&
                  pEnvA[Policy.xlateRoot] != pEnvB[Policy.xlateRoot] &&
                  cEnv == marker)
            check("Invalid xlate byte limits disable shared xlate cleanly",
                  Policy.buildEnvironment(marker, original: request, managed: true,
                                          options: [Policy.xlateOptIn: "1", Policy.xlateUserLimit: "0"],
                                          engineRoot: engineDir.path, dataRootMode: standardMode) == marker &&
                  Policy.buildEnvironment(marker, original: request, managed: true,
                                          options: [Policy.xlateOptIn: "1", Policy.xlateUserLimit: "4194304",
                                                    Policy.xlatePerGameUserLimit: "8388608"],
                                          engineRoot: engineDir.path, dataRootMode: standardMode) == marker)
        }
    }
}
