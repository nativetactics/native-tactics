// Concatenate with MarioOverlay.swift to exercise its private transfer with artificial hashes.
enum L { static func t(_ en: String, _ ru: String) -> String { en } }

extension MarioOverlay {
    static func testLargeHashAndCopy() throws {
        let fm = FileManager.default
        let root = URL(fileURLWithPath: fm.currentDirectoryPath)
            .appendingPathComponent(".nt-overlay-size-\(UUID().uuidString)")
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }
        let input = root.appendingPathComponent("source")
        let output = root.appendingPathComponent("destination")
        let fd = open(input.path, O_RDWR | O_CLOEXEC | O_CREAT | O_EXCL, 0o600)
        precondition(fd >= 0)
        defer { close(fd) }
        precondition(ftruncate(fd, 96 << 20) == 0)
        var old = rusage(), new = rusage()
        precondition(getrusage(RUSAGE_SELF, &old) == 0)
        let hash = try digest(input, copyingTo: output)
        let copied = try digest(output)
        precondition(getrusage(RUSAGE_SELF, &new) == 0)
        precondition(hash == copied && hash == "425382d5857f04fc49585cabbdef6fc647472ee26f52c54caaaeaad17320b3f8")
        print("Overlay peak growth", new.ru_maxrss - old.ru_maxrss, "bytes")
        if new.ru_maxrss - old.ru_maxrss >= 64 << 20 { throw Problem.data }
    }

    static func test(_ test: String) throws {
        let fm = FileManager.default
        let dir = URL(fileURLWithPath: fm.currentDirectoryPath).appendingPathComponent(".build/" + UUID().uuidString)
        let old = dir.appendingPathComponent("old.app"), new = dir.appendingPathComponent("new.app")
        let name = test == "disabled" ? disabled : active
        let res = "Contents/Resources/", dat = "moria/sdf/nx/data/"
        let src = old.appendingPathComponent(res + name), out = new.appendingPathComponent(res + name)
        let before = old.appendingPathComponent(res + "dm/env.txt"), after = new.appendingPathComponent(res + "dm/env.txt")
        let mode = "# ignored\nDM_MARIO_MOUSE=1\nDM_UI_NATIVE_REQUEST=0\nDM_MARIO_M5C=0\nDM_MARIO_CAMERA=1\nDM_MARIO_PACE_LOG=1\n"
        func put(_ path: URL, _ text: String) throws {
            try fm.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: path)
        }
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }
        for base in [old,new] {
            let r = base.appendingPathComponent(res)
            var plist: [String:Any] = ["DMTitleID": test == "foreign" && base == old ? "other" : game,
                "CFBundleExecutable": "nxnative", "CFBundleShortVersionString": test == "version" && base == new ? "old" : "1.9.589692",
                "DMModuleFiles": ["main.fixups.tsv"], "DMRequiredModules": ["main","sdk","subsdk0"]]
            if test == "profile" || test == "matching" || (test == "legacy" && base == new) {
                plist["DMHostProfileSHA256"] = String(repeating: test == "profile" && base == old ? "a" : "b", count: 64)
            }
            try put(r.appendingPathComponent("dm/main.fixups.tsv"), "# BUILD_ID\t" + (test == "build" && base == new ? "wrong" : "3b39e0c06b8841f1baf0ea4d54286bfe"))
            try PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0).write(to: base.appendingPathComponent("Contents/Info.plist"))
            let root = base.appendingPathComponent("Contents/PlugIns/")
            try put(root.appendingPathComponent("GameData.bundle/Contents/Resources/romfs.img"), test == "rom" && base == new ? "BASE" : "base")
            for n in 1...4 {
                try put(root.appendingPathComponent("AddOnContent.bundle/Contents/Resources/aoc/\(n).img"), test == "dlc" && base == new && n == 4 ? "A" : "a")
            }
            for (file,bundle) in [("romfs.img","GameData"),("aoc","AddOnContent")] {
                let nested = root.appendingPathComponent("\(bundle).bundle/Contents/Resources/\(file)")
                let flat = r.appendingPathComponent(file)
                if (test == "flat upgrade" && base == old) || test == "late bundle"
                    || (test == "split" && ((base == old) == (file == "aoc"))) {
                    try fm.moveItem(at: nested, to: flat)
                    continue
                }
                if test == "split" || test == "flat upgrade" || (test == "alias upgrade" && base == new)
                    || test.hasPrefix("direct") { continue }
                let link = test == "escape" && base == old && file == "aoc" ? "../../../other" : "../PlugIns/\(bundle).bundle/Contents/Resources/\(file)"
                try fm.createSymbolicLink(atPath: r.appendingPathComponent(file).path, withDestinationPath: link)
            }
        }
        let nested = new.appendingPathComponent("Contents/PlugIns/GameData.bundle/Contents/Resources")
        let aoc = new.appendingPathComponent("Contents/PlugIns/AddOnContent.bundle/Contents/Resources/aoc")
        switch test {
        case "direct duplicate": try put(new.appendingPathComponent(res + "romfs.img"), "base")
        case "direct missing DLC": try fm.removeItem(at: aoc.appendingPathComponent("4.img"))
        case "direct different DLC": try put(aoc.appendingPathComponent("4.img"), "A")
        case "direct escape":
            let external = dir.appendingPathComponent("other")
            try fm.moveItem(at: nested, to: external)
            try fm.createSymbolicLink(at: nested, withDestinationURL: external)
        default: break
        }
        var records = "", anchors = [String:String]()
        for n in 0..<10 {
            let f = src.appendingPathComponent(dat + String(n))
            try put(f, "X")
            records += "\(dat)\(n)\t1\t\(try digest(f))\tfixture\n"
        }
        for k in pins.keys {
            let f = src.appendingPathComponent(k)
            try put(f, k == "manifest.tsv" ? records : "{}")
            anchors[k] = try digest(f)
        }
        if test != "missing" { try put(before, mode + (test == "invalid" ? "DM_MARIO_EXPLORE=true\n" : "")) }
        try put(after, test == "conflict" ? "DM_MARIO_MOUSE=0\n" : "OTHER=keep\n")
        let f = src.appendingPathComponent(dat + "0")
        switch test {
        case "empty": try put(before, "")
        case "no-staged": try fm.removeItem(at: after)
        case "auto": try put(after, "DM_MARIO_COMBAT=1\n")
        case "new env link":
            try fm.removeItem(at: after)
            try fm.createSymbolicLink(at: after, withDestinationURL: before)
        case "corrupt": try put(f, "Y")
        case "size": try put(f, "XY")
        case "metadata": try put(src.appendingPathComponent("combined-overlays.json"), "[]")
        case "extra": try put(src.appendingPathComponent("extra"), "X")
        case "double": try put(old.appendingPathComponent(res + disabled + "/other"), "X")
        case "occupied": try put(out.appendingPathComponent("other"), "X")
        case "linked":
            try fm.removeItem(at: f)
            try fm.createSymbolicLink(at: f, withDestinationURL: before)
        case "no old": try fm.removeItem(at: src)
        default: break
        }
        let good = ["enabled", "disabled", "missing", "no old", "empty", "no-staged", "matching", "legacy", "different",
                    "direct", "flat upgrade", "alias upgrade", "split"].contains(test)
        do {
            if test == "different" || test == "pins" {
                let proof = try preserve(installed: old, staging: new, titleID: test == "pins" ? game : "other")
                precondition(test == "different" && proof == nil)
                return
            }
            if test == "cancel" {
                do {
                    _ = try transfer(old,new,anchors,10,shouldStop: { true })
                    preconditionFailure("ignored cancellation")
                } catch is CancellationError {
                    precondition(!fm.fileExists(atPath: out.path))
                    return
                }
            }
            let check = try transfer(old,new,anchors,10)
            if test == "late bundle" { try put(nested.appendingPathComponent("romfs.img"), "base") }
            if test == "late staged" { try put(out.appendingPathComponent(dat + "0"), "Z") }
            if test == "late env" { try put(after, "DM_MARIO_COMBAT=1\n") }
            if test == "late" { try put(f, "Z") }
            try check?()
            precondition(good, "unexpectedly accepted \(test)")
            if test == "no old" { precondition(check == nil); return }
            let flags = try String(contentsOf: after, encoding: .utf8)
            precondition(check != nil && fm.fileExists(atPath: out.path))
            precondition(!fm.fileExists(atPath: new.appendingPathComponent(res + (name == active ? disabled : active)).path))
            precondition((test == "no-staged" || flags.contains("OTHER=keep")) && !flags.contains("PACE_LOG") && !flags.contains("ignored"))
            if test == "missing" || test == "empty" { precondition(!flags.contains("DM_")) }
            else {
                let saved = try settings(after).1
                precondition(saved == ["DM_MARIO_MOUSE":"1","DM_UI_NATIVE_REQUEST":"0","DM_MARIO_M5C":"0","DM_MARIO_CAMERA":"1"])
            }
        } catch { if good { throw error } }
        if test != "missing" && test != "invalid" && test != "empty" {
            let untouched = try String(contentsOf: before, encoding: .utf8)
            precondition(untouched == mode)
        }
    }
}
let suite = ["direct", "flat upgrade", "alias upgrade", "split", "direct duplicate", "direct missing DLC",
             "direct different DLC", "direct escape", "late bundle",
             "enabled","disabled","missing","no old","version","build","foreign","rom","dlc","escape","invalid","conflict",
             "corrupt","size","metadata","extra","double","occupied","linked","late",
             "profile", "matching", "legacy", "empty", "no-staged", "auto", "new env link", "late staged", "late env", "pins", "different", "cancel"]
do { try MarioOverlay.testLargeHashAndCopy() } catch { print("large copy failed"); exit(1) }
for item in suite { try MarioOverlay.test(item) }
print("MarioOverlay synthetic tests",suite.count,"passed")
