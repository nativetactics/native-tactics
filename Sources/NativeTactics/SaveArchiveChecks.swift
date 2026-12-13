import Foundation

/// SelfTest only. All files and the advisory lock live inside the isolated test tree.
enum SaveArchiveChecks {
    private enum Fault { case none, size, crc }

    // UTF-8 ZIP, general purpose bit 3. Sizes and CRC follow each stored entry
    // in the data descriptor rather than appearing in the local header.
    private static func fixture(_ entries: [(String, Data)], fault: Fault = .none) -> Data {
        var archive = Data(), directory = Data()
        func le16(_ value: Int) -> Data {
            withUnsafeBytes(of: UInt16(value).littleEndian) { Data($0) }
        }
        func le32(_ value: UInt32) -> Data {
            withUnsafeBytes(of: value.littleEndian) { Data($0) }
        }
        for (path, contents) in entries {
            let name = Data(path.utf8)
            let local = UInt32(archive.count)
            var crc = UInt32.max
            for byte in contents {
                crc ^= UInt32(byte)
                for _ in 0..<8 { crc = (crc >> 1) ^ (crc & 1 == 0 ? 0 : 0xedb88320) }
            }
            crc = ~crc
            let length = UInt32(contents.count)
            let stats = le32(fault == .crc ? crc ^ 1 : crc) + le32(length) + le32(fault == .size ? length + 1 : length)
            let header = le16(20) + le16(0x0808) + le16(0) + le32(0)
            archive += le32(0x04034b50) + header + Data(count: 12) + le16(name.count) + le16(0)
            archive += name + contents + le32(0x08074b50) + stats
            directory += le32(0x02014b50) + le16(20) + header + stats
            directory += le16(name.count) + Data(count: 12) + le32(local) + name
        }
        let start = UInt32(archive.count)
        archive += directory + le32(0x06054b50) + le32(0)
        archive += le16(entries.count) + le16(entries.count)
        archive += le32(UInt32(directory.count)) + le32(start) + le16(0)
        return archive
    }

    // Both ends are checked in memory. An insensitive volume cannot itself
    // hold the two source names at once, so feed them before dictionary insertion.
    private static func checkPaths() throws -> Bool {
        let nfc = "save/Caf\u{e9}.json", nfd = "save/Cafe\u{301}.json"
        for (one, two) in [(nfc, nfd), ("save/SLOT", "save/slot"), ("save/A", "save/a/b"),
                           ("save/a/b", "save/A"), ("save/A/b", "save/a/c")] {
            var index = SavePathIndex()
            try index.insert(one)
            do { try index.insert(two); return false } catch CloudError.invalid {}
        }

        for nx in [true, false] {
            let prefix = nx ? "save/" : "profile/save/"
            let first = prefix + String(repeating: "1", count: 32) + "/user/"
            let second = prefix + String(repeating: "2", count: 32) + "/user/"
            func receive(_ other: String) throws {
                let files = [first + "Игра.SAVE": Data([1]), other: Data([2])]
                var manifest = CloudManifest()
                manifest.files = files.mapValues { CloudFile(size: $0.count, mtime: 0, sha256: CloudSync.hash($0)) }
                if nx { try CloudSync.verifyNxNative(manifest, files) }
                else { try CloudSync.verify(manifest, files) }
            }
            try receive(second + "Игра.SAVE")
            do { try receive(first + "ИГРА.SAVE"); return false } catch CloudError.invalid {}
        }
        return true
    }

    // Keep the test below the provider layer. A previous descriptor must not
    // be used after switching to a different root, even if it is still open.
    private static func checkRoots(in root: URL) throws -> Bool {
        let fm = FileManager.default
        let old = root.appendingPathComponent("First")
        let next = root.appendingPathComponent("Second")
        for dir in [old, next] { try fm.createDirectory(at: dir, withIntermediateDirectories: false) }
        let first = open(old.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard first >= 0 else { return false }
        defer { close(first) }
        let second = open(next.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard second >= 0 else { return false }
        defer { close(second) }
        let name = "snapshot"
        func publish(_ fd: Int32, _ target: URL, _ byte: UInt8) throws {
            try CloudGate.verifyRootFD(fd, url: target, expected: RootIdentity.of(target))
            try CloudGate.atomicWriteRelative(rootFD: fd, components: [name], data: Data([byte]))
        }
        try publish(first, old, 1)
        do { try publish(first, next, 2); return false } catch CloudError.changed {}
        guard !fm.fileExists(atPath: next.appendingPathComponent(name).path) else { return false }
        try publish(second, next, 3)
        return try Data(contentsOf: old.appendingPathComponent(name)) == Data([1]) &&
            Data(contentsOf: next.appendingPathComponent(name)) == Data([3])
    }

    private static func checkUserSlots(in root: URL) throws -> Bool {
        let fm = FileManager.default
        let store = root.appendingPathComponent("Игрок e\u{301}")
        let save = store.appendingPathComponent("save")
        let second = store.appendingPathComponent("save_user2")
        let backup = store.appendingPathComponent("save-backups/newer")
        let app = root.appendingPathComponent("Synthetic.app")
        let env = app.appendingPathComponent("Contents/Resources/dm")
        let maps = ["DM_KEYMAP": "A=0,B=1", "DM_PAD_MAP": "A=B,B=A"]
        let profileURL = root.appendingPathComponent("Раскладка e\u{301}.json")
        let tid = "0100000000000011"
        let profile: [String: Any] = ["title_id": tid, "name": "Раскладка e\u{301}", "engine": "nxnative",
                                      "system": ["game_env": maps]]
        try JSONSerialization.data(withJSONObject: profile).write(to: profileURL)
        let loaded = try JSONDecoder().decode(GameProfile.self, from: Data(contentsOf: profileURL))
        guard loaded.title_id == tid, loaded.gameEnv == maps else { return false }
        let moved = store.appendingPathComponent(profileURL.lastPathComponent)
        for dir in [save, second, backup, env] { try fm.createDirectory(at: dir, withIntermediateDirectories: true) }
        try JSONEncoder().encode(loaded).write(to: moved)
        let copy = try JSONDecoder().decode(GameProfile.self, from: Data(contentsOf: moved))
        guard copy == loaded, var gameEnv = copy.gameEnv, gameEnv == maps else { return false }
        gameEnv["DM_SAVE"] = save.path
        gameEnv["DM_USER"] = "1"
        let body = try NxNativeEnvFile.validateAndSerialize(gameEnv)
        try Data(body.utf8).write(to: env.appendingPathComponent("env.txt"))
        let entry = LibraryEntry(path: app.path, title: "Test", bundleID: "test.synthetic", titleID: tid, engine: "nxnative")
        let registry = store.appendingPathComponent("save.users")
        let names = Data("nxnative-users-2 03\nname 2 Test\n".utf8)
        try names.write(to: registry)
        let slot = "slot.json"
        let main = save.appendingPathComponent(slot)
        let other = second.appendingPathComponent(slot)
        let newer = backup.appendingPathComponent(slot)
        try Data([1]).write(to: main)
        try Data([2]).write(to: other)
        try Data([3]).write(to: newer)
        try fm.setAttributes([.modificationDate: Date(timeIntervalSinceNow: 60)], ofItemAtPath: backup.path)
        guard let selected = GameDataPaths.saveDirectory(for: entry), selected.path == save.path,
              selected.appendingPathExtension("users").path == registry.path else { return false }
        let work = store.appendingPathComponent("save.work")
        try Data([4]).write(to: work)
        do { _ = try SaveTransfer.importSave(from: second, into: selected); return false }
        catch SaveTransfer.TransferError.unsafeFile(_) {}
        guard try Data(contentsOf: main) == Data([1]), try Data(contentsOf: work) == Data([4]) else { return false }
        try fm.removeItem(at: work)
        var overlapBlocked = false
        let imported = try SaveTransfer.importSave(from: second, into: selected, beforePublish: {
            do { _ = try SaveTransfer.importSave(from: backup, into: selected) }
            catch CloudError.busy { overlapBlocked = true }
        })
        guard overlapBlocked, let previous = imported.backupURL, imported.importedFiles == 1,
              try Data(contentsOf: previous.appendingPathComponent(slot)) == Data([1]),
              try Data(contentsOf: main) == Data([2]), try Data(contentsOf: other) == Data([2]),
              try Data(contentsOf: newer) == Data([3]), try Data(contentsOf: registry) == names else { return false }
        return true
    }

    private static func checkManualProfiles(in root: URL) throws -> Bool {
        let fm = FileManager.default
        let app = root.appendingPathComponent("Players.app")
        let env = app.appendingPathComponent("Contents/Resources/dm/env.txt")
        let local = root.appendingPathComponent("Slots")
        let base = local.appendingPathComponent("custom")
        let second = local.appendingPathComponent("custom_user2")
        let users = local.appendingPathComponent("custom.users")
        for dir in [env.deletingLastPathComponent(), base, second] {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        func read(_ saved: String? = nil) throws -> ManualSaveProfiles {
            try ManualSaveProfiles.read(app: app, titleRoot: local, savedUser: saved)
        }
        let standard = local.appendingPathComponent("save.users")
        try Data("nxnative-users-1 03\n".utf8).write(to: standard)
        let defaults = try read("2")
        guard defaults.preferred == 2, defaults.slots.last?.directory.lastPathComponent == "save_user2" else { return false }
        try Data("DM_SAVE=custom\n".utf8).write(to: local.appendingPathComponent("env.txt"))
        try Data("DM_SAVE=other\n".utf8).write(to: env)
        guard try read().preferred == 1, try read("2").preferred == nil else { return false }
        try Data("nxnative-users-1 03\n".utf8).write(to: users)
        guard try read().preferred == nil, try read("2").preferred == 2 else { return false }
        try Data("nxnative-users-2 03\nname 3 Invalid\n".utf8).write(to: users)
        do { _ = try read(); return false } catch ManualSaveProfiles.Problem.registry {}
        let registered = Data("nxnative-users-2 03\nname 2 Второй\n".utf8)
        try registered.write(to: users)
        try Data("DM_USER=2\n".utf8).write(to: env)
        let profiles = try read("1")
        guard profiles.preferred == 2, profiles.slots.count == 2,
              let slot = profiles.slots.last, slot.number == 2, slot.nickname == "Второй",
              try profiles.checked(slot, current: read()).path == second.standardizedFileURL.path else { return false }
        let file = "slot.json", primary = base.appendingPathComponent(file), sibling = second.appendingPathComponent(file)
        try Data([1]).write(to: primary)
        try Data([2]).write(to: sibling)
        let identity = try RootIdentity.of(base)
        let archive = root.appendingPathComponent("Второй.zip")
        try profiles.validateExport(to: archive)
        do { try profiles.validateExport(to: base.appendingPathComponent("wrong.zip")); return false }
        catch ManualSaveProfiles.Problem.destination {}
        guard try SaveTransfer.exportSave(saveDir: slot.directory, to: archive) == 1 else { return false }
        try Data([3]).write(to: sibling)
        func restore(_ source: URL, changeAccount: Bool = false) throws -> URL? {
            let target = try profiles.checked(slot, current: read())
            let result = try SaveTransfer.importSave(from: source, into: target,
                validatePaths: ManualSaveProfiles.singleProfile, beforePublish: {
                    if changeAccount { try Data("nxnative-users-1 01\n".utf8).write(to: users) }
                    _ = try profiles.checked(slot, current: read())
                })
            return result.backupURL
        }
        let mixed = root.appendingPathComponent("Mixed.zip")
        try fixture([("save/" + file, Data([1])), ("save_user2/" + file, Data([2]))]).write(to: mixed)
        do { _ = try restore(mixed); return false } catch ManualSaveProfiles.Problem.mixed {}
        try fixture([("data/custom/" + file, Data([1])), ("data/custom_user2/" + file, Data([2]))]).write(to: mixed)
        do { _ = try restore(mixed); return false } catch ManualSaveProfiles.Problem.mixed {}
        do { _ = try restore(archive, changeAccount: true); return false } catch ManualSaveProfiles.Problem.changed {}
        guard try Data(contentsOf: sibling) == Data([3]) else { return false }
        // A recovery copy already exists for the rejected publication.
        // Its ownership must also be identifiable after the next import.
        let prior = try SaveTransfer.backupDates(for: second)
        guard prior.count == 1 else { return false }
        try registered.write(to: users)
        guard let backup = try restore(archive), try Data(contentsOf: backup.appendingPathComponent(file)) == Data([3]),
              try RootIdentity.of(base) == identity, try Data(contentsOf: primary) == Data([1]),
              try Data(contentsOf: sibling) == Data([2]), try Data(contentsOf: users) == registered else { return false }
        let legacy = backup.deletingLastPathComponent().appendingPathComponent("before-import-20260102-111111-abc123")
        try FileManager.default.createDirectory(at: legacy, withIntermediateDirectories: false)
        let dates1 = try SaveTransfer.backupDates(for: base)
        let dates2 = try SaveTransfer.backupDates(for: second)
        guard dates1.isEmpty, dates2.count == prior.count + 1, dates2.last == prior.last else { return false }
        var requests = GameDetailRequests()
        let older = requests.id
        requests.refresh()
        requests.finish(requests.id, ShelfGameDetails(player: "2", backups: dates2))
        requests.finish(older, ShelfGameDetails(player: "1", backups: dates1))
        guard requests.result?.player == "2", requests.result?.backups == dates2 else { return false }
        return true
    }

    static func selfTest(in tmp: URL) throws -> Bool {
        guard try checkPaths() else { return false }
        let fm = FileManager.default
        guard Paths.support.resolvingSymlinksInPath().path.hasPrefix(tmp.resolvingSymlinksInPath().path + "/") else { return false }
        let root = tmp.appendingPathComponent("Архивы e\u{301} \(UUID().uuidString)")
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }
        guard try checkRoots(in: root), try checkUserSlots(in: root), try checkManualProfiles(in: root) else { return false }
        let archive = root.appendingPathComponent("Профили e\u{301}.zip")
        let save = root.appendingPathComponent("save")
        let first = String(repeating: "1", count: 32) + "/user/"
        let second = String(repeating: "2", count: 32) + "/user/"
        let name = "Кнопки e\u{301}.json"
        let maps = ["gamepad": "A=B,B=A", "keyboard": "0=A,1=B"]
        let data = try JSONEncoder().encode(maps)
        let other = Data("second".utf8)
        let entries = [(first + name, data), (second + name, other)]
        do { try ManualSaveProfiles.singleProfile(entries.map(\.0)); return false }
        catch ManualSaveProfiles.Problem.mixed {}
        try fixture(entries).write(to: archive)
        let imported = try SaveTransfer.importSave(from: archive, into: save)
        func intact(_ dir: URL) -> Bool {
            guard let bytes = try? Data(contentsOf: dir.appendingPathComponent(first + name)),
                  let decoded = try? JSONDecoder().decode([String: String].self, from: bytes) else { return false }
            return decoded == maps && (try? Data(contentsOf: dir.appendingPathComponent(second + name))) == other
        }
        guard imported.importedFiles == 2, intact(save) else { return false }
        let packed = root.appendingPathComponent("Перенос e\u{301}.zip")
        let restored = root.appendingPathComponent("Копия e\u{301}")
        guard try SaveTransfer.exportSave(saveDir: save, to: packed) == 2,
              try SaveTransfer.importSave(from: packed, into: restored).importedFiles == 2,
              intact(restored) else { return false }

        // Distinguish extraction errors from failures after the old save was touched.
        let original = try RootIdentity.of(save)
        let nfc = name.precomposedStringWithCanonicalMapping
        guard !nfc.utf8.elementsEqual(name.utf8) else { return false }
        let collision = fixture([(name, data), (nfc, other)])
        for invalid in [fixture(entries, fault: .size), fixture(entries, fault: .crc), collision] {
            try invalid.write(to: archive)
            var publishing = false
            do {
                _ = try SaveTransfer.importSave(from: archive, into: save, beforePublish: { publishing = true })
                return false
            } catch {
                guard !publishing, try RootIdentity.of(save) == original, intact(save),
                      !fm.fileExists(atPath: root.appendingPathComponent("save-backups").path) else { return false }
            }
        }
        return true
    }
}

extension SaveArchiveChecks {
    static func testStorageBoundaries(in tmp: URL) throws -> Bool {
        let fm = FileManager.default
        guard Paths.support.resolvingSymlinksInPath().path.hasPrefix(tmp.resolvingSymlinksInPath().path + "/") else { return false }
        let root = tmp.appendingPathComponent("storage-\(UUID().uuidString)")
        let from = root.appendingPathComponent("selected-source")
        let to = root.appendingPathComponent("selected-destination")
        let adjacent = root.appendingPathComponent("adjacent")
        let save = to.appendingPathComponent("save")
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }
        for d in [from, save, adjacent] { try fm.createDirectory(at: d, withIntermediateDirectories: true) }
        let local = save.appendingPathComponent("slot")
        let control = adjacent.appendingPathComponent("slot")
        try Data([1]).write(to: local)
        try Data([2]).write(to: control)
        let identity = try RootIdentity.of(save)
        for directory in [from, to] {
            try fm.createSymbolicLink(at: directory.appendingPathComponent("link"), withDestinationURL: adjacent)
        }
        let backup = to.appendingPathComponent("link/export.zip")
        do { _ = try SaveTransfer.importSave(from: from.appendingPathComponent("link/slot"), into: save); return false }
        catch CloudError.invalid {}
        do { _ = try SaveTransfer.exportSave(saveDir: save, to: backup); return false }
        catch CloudError.invalid {}
        guard !fm.fileExists(atPath: backup.path), try RootIdentity.of(save) == identity,
              try Data(contentsOf: control) == Data([2]), try Data(contentsOf: local) == Data([1]) else { return false }
        return true
    }
}
