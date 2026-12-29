import Foundation
import Darwin

/// Build diagnostics for the launcher, including profile warnings on successful builds.
enum BuildHints {
    struct Hit {
        let en: String
        let ru: String
        var text: String { L.t(en, ru) }
    }

    struct VersionWarning {
        enum Relation { case older, newer, uncertain }
        let current: String
        let latest: String
        let relation: Relation

        var text: String {
            switch relation {
            case .older:
                return L.t("Your game version \(current) predates the versions tested with this profile. If you have the \(latest) update, include it and rebuild.",
                           "Ваша версия игры \(current) старше всех проверенных с этим профилем. Если у вас есть обновление до \(latest), добавьте его и пересоберите игру.")
            case .newer:
                return L.t("Your game version \(current) is newer than the latest tested version, \(latest). Some profile fixes may not apply.",
                           "Ваша версия игры \(current) новее последней проверенной версии \(latest). Некоторые исправления профиля могут не сработать.")
            case .uncertain:
                return L.t("This profile has not been verified with your build of version \(current). Some fixes may not apply.",
                           "Профиль не проверен с вашей сборкой игры версии \(current). Некоторые исправления могут не сработать.")
            }
        }
    }

    // report_profile_status emits the same message in plain output and in JSON progress events.
    private static let profileWarning = try! NSRegularExpression(
        pattern: #"^(?:\[\d\d:\d\d:\d\d\] )?\[RED\] this (?:Mac app|Mac build|Xcode project|IPA) uses (v?[0-9]+) \((.*?)\), which game profile [0-9a-fA-F]{16} was not brought up on \((.*?)\)(?::|$)"#)

    static func versionWarning(in line: String) -> VersionWarning? {
        guard line.contains("[RED] this ") else { return nil }
        var message = line.trimmingCharacters(in: .whitespacesAndNewlines)
        if message.hasPrefix("{") {
            guard let obj = try? JSONSerialization.jsonObject(with: Data(message.utf8)) as? [String: Any],
                  obj["ev"] as? String == "say", let msg = obj["msg"] as? String else { return nil }
            message = msg
        }
        let source = message as NSString
        guard let match = profileWarning.firstMatch(in: message, range: NSRange(location: 0, length: source.length)) else { return nil }
        func field(_ i: Int) -> String { source.substring(with: match.range(at: i)) }
        func number(_ s: String) -> UInt64? { UInt64(s.hasPrefix("v") ? String(s.dropFirst()) : s) }
        guard let version = number(field(1)) else { return nil }
        let current = field(2).isEmpty ? "v\(version)" : field(2)
        // Compare package numbers. Display names can repeat, and even the same number can have different modules.
        let rows = field(3).components(separatedBy: ",")
        let builds = rows.compactMap { row -> (UInt64, String)? in
            let parts = row.split(maxSplits: 1, whereSeparator: \.isWhitespace)
            guard let id = parts.first, let n = number(String(id)) else { return nil }
            return (n, parts.count == 2 ? String(parts[1]) : "v\(n)")
        }
        guard builds.count == rows.count, let latest = builds.max(by: { $0.0 < $1.0 }) else {
            return VersionWarning(current: current, latest: "", relation: .uncertain)
        }
        let older = builds.allSatisfy { version < $0.0 }
        return VersionWarning(current: current, latest: latest.1,
                              relation: older ? .older : (version > latest.0 ? .newer : .uncertain))
    }

    static func selfTestVersionWarning() -> Bool {
        let line = "[12:34:56] [RED] this Mac build uses v65536 (1.1), which game profile 010085500130A000 was not brought up on (v196608 1.3, 131072 1.2): its settings"
        let json = #"{"ev":"say","msg":"\#(line)"}"#
        guard let old = versionWarning(in: json), old.relation == .older, old.current == "1.1", old.latest == "1.3" else { return false }
        func compare(_ number: String) -> VersionWarning.Relation? {
            versionWarning(in: line.replacingOccurrences(of: "v65536", with: number))?.relation
        }
        return compare("65536") == .older && compare("v262144") == .newer
            && compare("131072") == .uncertain && compare("150000") == .uncertain
            && versionWarning(in: line.replacingOccurrences(of: "131072", with: "unknown"))?.relation == .uncertain
            && versionWarning(in: line.replacingOccurrences(of: "[RED] ", with: "")) == nil
            && versionWarning(in: json.replacingOccurrences(of: "say", with: "progress")) == nil
            && versionWarning(in: "[RED] this Mac app was built from a provisional game profile") == nil
    }

    /// Scan the tail of the log (and the exit status) for the most useful next step.
    static func classify(log: [String], status: Int32, cancelled: Bool) -> String? {
        if cancelled || status == 15 || status == 9 {
            return Hit(en: "Build was cancelled. Run Build again when ready.",
                       ru: "Сборка отменена. Нажмите «Собрать», когда будете готовы.").text
        }
        if status == 3 {
            let prefix = "ERROR: [app-copy] "
            if let line = log.last, line.hasPrefix(prefix) {
                return String(line.dropFirst(prefix.count).prefix(while: { !$0.isNewline }))
            }
            return Hit(en: "The engine finished but the .app did not appear. Check the log path above and free disk space, then rebuild.",
                       ru: "Движок завершился, но .app не появился. Смотрите журнал выше, освободите место на диске и соберите снова.").text
        }
        let tail = log.suffix(80).joined(separator: "\n").lowercased()
        let full = log.joined(separator: "\n").lowercased()
        let blob = tail.count >= 200 ? tail : full

        // A path printed during setup is not a failure. Prefer the actual extraction diagnostic.
        if blob.contains("holds a shader code archive") && blob.contains("unreal") {
            return Hit(en: "Shader extraction failed. Unreal packages have no shader code archive. Check the game files, update and selected profile.",
                       ru: "При извлечении шейдеров в пакетах Unreal не найден архив кода шейдеров. Проверьте комплект файлов игры, обновление и выбранный профиль.").text
        }
        if ["incomplete or invalid romfs image", "incomplete romfs image", "not a romfs image"].contains(where: blob.contains) {
            return Hit(en: "The RomFS image is incomplete or damaged. Check the source files and rebuild the image.",
                       ru: "Образ RomFS неполный или повреждён. Проверьте исходные файлы и пересоберите образ.").text
        }
        if blob.contains("romfs image mismatch;") {
            if let range = blob.range(of: "romfs image mismatch; expected version "),
               let v = blob[range.upperBound...].split(whereSeparator: { $0.isWhitespace }).first,
               !v.isEmpty, v.count <= 39, v.allSatisfy({ $0.isNumber || $0.isLetter || "._-+".contains($0) }) {
                return Hit(en: "This build expects game version \(v). Restore the matching RomFS image or rebuild the app.",
                           ru: "Для этой сборки нужна версия игры \(v). Верните соответствующий образ RomFS или пересоберите приложение.").text
            }
            return Hit(en: "The RomFS image does not match this build. Use the original image or rebuild the app.",
                       ru: "Образ RomFS не соответствует сборке. Верните исходный образ или пересоберите приложение.").text
        }
        if ["expected an xci or nsp", "expected one xci secure partition", "truncated partition header",
            "truncated nca header", "invalid pfs0", "invalid hfs0"].contains(where: blob.contains) {
            return Hit(en: "The NSP or XCI package is incomplete or has an invalid structure. Check the package and any repacked files.",
                       ru: "Пакет NSP или XCI неполный либо имеет неверную структуру. Проверьте сам пакет и перепакованные файлы.").text
        }
        if blob.contains("metal toolchain") || blob.contains("metalcompiler") || blob.contains("xcodebuild -downloadcomponent metaltoolchain")
            || blob.contains("macnative_no_metal") || blob.contains("metal did not keep") {
            return Hit(en: "Metal Toolchain is missing or incomplete. In Native Tactics → Library, install Metal Toolchain (or open Xcode once to accept the licence), then rebuild.",
                       ru: "Нет Metal Toolchain. В Native Tactics → Библиотека установите Metal Toolchain (или откройте Xcode и примите лицензию), затем соберите снова.").text
        }
        if tail.split(separator: "\n").contains(where: { line in
            (line.contains("prod.keys") || line.contains("title.keys")) &&
            ["missing", "cannot read", "not found", "no such file", "unreadable", "invalid", "not readable", "permission denied"].contains(where: line.contains)
        }) || blob.contains("missing keys")
            || blob.contains("no keys") || blob.contains("keys not found") || blob.contains("failed to load keys") {
            return Hit(en: "Keys are missing or unreadable. Use Library → set up keys (prod.keys), then rebuild.",
                       ru: "Нет ключей или они не читаются. Библиотека → указать keys (prod.keys), затем соберите снова.").text
        }
        if blob.contains("no space left") || blob.contains("enospc") || blob.contains("not enough space") || blob.contains("disk quota") {
            return Hit(en: "The disk is full. Free several GB (work folder + .app) and rebuild.",
                       ru: "Диск заполнен. Освободите несколько ГБ (work и .app) и соберите снова.").text
        }
        if blob.contains("modulenotfounderror") || blob.contains("no module named") || blob.contains("ensurepip") {
            return Hit(en: "Python packages for the engine are incomplete. Open the engine folder and recreate its .venv (see engine README), then rebuild.",
                       ru: "В .venv движка не хватает пакетов Python. Пересоздайте .venv в папке движка (см. README) и соберите снова.").text
        }
        if blob.contains("title cannot be built") || blob.contains("эту игру здесь собрать нельзя") {
            return Hit(en: "This title is not buildable with the selected engine/profile.",
                       ru: "Эту игру нельзя собрать выбранным движком/профилем.").text
        }
        if blob.contains("engine checkout not found") || blob.contains("не найдена папка движка") {
            return Hit(en: "Engine checkout path is wrong. Settings → Engines → choose the MacNativeGames folder (build_app.py inside) or nxnative (scripts/build_ipa_from_nsp.py).",
                       ru: "Неверный путь к движку. Настройки → Движки → укажите папку MacNativeGames (build_app.py) или nxnative (scripts/build_ipa_from_nsp.py).").text
        }
        if blob.contains("nxnative --check") || blob.contains("missing contents/macos/nxnative") || blob.contains("missing contents/resources/romfs.img") {
            return Hit(en: "nxnative app check failed (structure or nxnative --check). See the log; the working .app was not replaced.",
                       ru: "Проверка nxnative .app не прошла (структура или nxnative --check). Смотрите журнал; рабочий .app не заменён.").text
        }
        if status != 0 {
            return Hit(en: "See the last lines of the log above (and the log file path). Fix that error, then rebuild — a failed build does not replace a working .app.",
                       ru: "Смотрите последние строки журнала выше (и путь к файлу журнала). Исправьте ошибку и соберите снова — неудачная сборка не затирает рабочий .app.").text
        }
        return nil
    }

    /// Staging .app under Application Support (not next to the final path), so the output folder
    /// only ever receives the published name — engine logs saying `.building.app` stay out of Downloads/Applications.
    /// Each launch gets a unique directory so parallel builds with the same app name do not collide.
    static func stagingApp(for outApp: String) -> String {
        let base = ((outApp as NSString).lastPathComponent as NSString).deletingPathExtension
        let id = UUID().uuidString
        return Paths.localSub("staging").appendingPathComponent("\(base).\(id).building.app").path
    }

    /// Recheck the copy without executing a launcher from the destination.
    static func verifyCopiedApp(_ path: String, engineID: String?, expectedTitleID: String) throws {
        if engineID == "nxnative",
           let issue = NxNativeVerify.staticCheck(app: path, expectedTitleID: expectedTitleID) {
            throw BuildError.message(L.t("The copied app failed its file check.", "Файлы копии не прошли проверку.") + "\n" + issue)
        }
        let status = Sh.run(["/usr/bin/codesign", "--verify", "--deep", "--strict", path])
        guard status == 0 else {
            throw BuildError.message(L.t(
                "The copied app failed signature verification (codesign \(status)). Try a local folder outside iCloud Drive.",
                "Копия приложения не прошла проверку подписи (код codesign \(status)). Выберите локальную папку вне iCloud Drive."))
        }
    }

    private static func volumeID(_ url: URL) -> NSObject? {
        (try? url.resourceValues(forKeys: [.volumeIdentifierKey]))?.volumeIdentifier as? NSObject
    }

    struct DirectoryID: Equatable {
        let device: dev_t
        let inode: ino_t
        let generation: UInt32
        let owner: uid_t

        init(_ parent: Int32, _ name: String) throws {
            var info = stat()
            guard fstatat(parent, name, &info, AT_SYMLINK_NOFOLLOW) == 0,
                  info.st_mode & S_IFMT == S_IFDIR else {
                throw BuildError.message(L.t("Expected an app directory.", "Ожидалась папка приложения."))
            }
            device = info.st_dev
            inode = info.st_ino
            generation = info.st_gen
            owner = info.st_uid
        }

        func removeIfUnchanged(_ parent: Int32, _ name: String) -> Bool {
            let item = openat(parent, name, O_DIRECTORY | O_NOFOLLOW | O_RDONLY | O_CLOEXEC)
            guard item >= 0 else { return false }
            defer { close(item) }
            // Pin the verified root while deleting its contents. A replacement at the
            // original name must never become the root of a recursive deletion.
            guard (try? DirectoryID(item, ".")) == self,
                  (try? DirectoryID(parent, name)) == self,
                  removefileat(item, ".", nil, UInt32(REMOVEFILE_RECURSIVE | REMOVEFILE_KEEP_PARENT)) == 0
            else { return false }
            return (try? DirectoryID(parent, name)) == self && unlinkat(parent, name, AT_REMOVEDIR) == 0
        }
    }

    // Coordinate with InstalledPlayLease, including on shared / removable media.
    // These are existing apps, not private cache entries. No uid or mode policy.
    private static func lockApp(_ fd: Int32) throws {
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            throw BuildError.message(L.t("The app is busy or cannot be locked for replacement.",
                                         "Игра занята или недоступна для безопасной замены."))
        }
    }

    private static func checkLocation(_ url: URL, parent: Int32) throws {
        guard let raw = realpath(url.deletingLastPathComponent().path, nil) else { throw CloudError.changed }
        defer { free(raw) }
        guard let path = String(validatingUTF8: raw),
              try DirectoryID(AT_FDCWD, path) == DirectoryID(parent, ".") else { throw CloudError.changed }
        let directory = URL(fileURLWithPath: path, isDirectory: true)
        try InstalledExchangeSeal.requirePublicParent(directory)
        try InstalledExchangeBarrier.requireAvailable(directory.appendingPathComponent(url.lastPathComponent))
    }

    /// macOS swaps names unconditionally. Treat any unexpected pair as unresolved.
    /// Do not try another exchange or recursively delete either side on failure.
    static func verifyExchange(from: URL, folder: Int32, to: URL, parent: Int32,
                               ready: DirectoryID, replaced: DirectoryID?) throws {
        do {
            try checkLocation(from, parent: folder)
            try checkLocation(to, parent: parent)
            guard try DirectoryID(parent, to.lastPathComponent) == ready,
                  try DirectoryID(AT_FDCWD, to.path) == ready else { throw CloudError.changed }
            if let replaced {
                guard try DirectoryID(folder, from.lastPathComponent) == replaced,
                      try DirectoryID(AT_FDCWD, from.path) == replaced else { throw CloudError.changed }
            } else {
                var info = stat()
                guard fstatat(folder, from.lastPathComponent, &info, AT_SYMLINK_NOFOLLOW) != 0,
                      errno == ENOENT else { throw CloudError.changed }
            }
        } catch {
            throw BuildError.message(L.t("Cannot confirm the installation. Check both locations before retrying.",
                                         "Не удалось подтвердить установку. Перед повтором проверьте обе папки.")
                                     + "\n" + from.path + "\n" + to.path)
        }
    }

    /// Keep the direct move/replace only when both volumes are known to be the same.
    static func publish(staging: String, final outApp: String,
                        mount: BuildMount? = nil,
                        selection: BuildOutput? = nil,
                        volume: (URL) -> NSObject? = volumeID,
                        space: (URL) -> UInt64? = { BuildCapacity.available($0) },
                        warning: (String) -> Void = { fputs($0 + "\n", stderr) },
                        verifyCopy: (String) throws -> Void) -> String? {
        let fm = FileManager.default
        guard fm.fileExists(atPath: staging) else {
            return L.t("Staging app missing after a successful engine exit: \(staging)",
                       "После успешного выхода движка нет staging-приложения: \(staging)")
        }
        do { try BuildFilePlan.requirePublish(staging: staging, final: outApp) }
        catch { return error.localizedDescription }
        let stagingURL = URL(fileURLWithPath: staging)
        let outURL = URL(fileURLWithPath: outApp)
        let outParent = outURL.deletingLastPathComponent()
        let sourceID = try? DirectoryID(AT_FDCWD, staging)
        var sameVolume = false
        do {
            let changed = BuildError.message(L.t("The app or its folder changed during copying. Installation stopped.",
                                                 "Во время копирования приложение или его папка изменились. Установка остановлена."))
            guard let original = sourceID else { throw changed }
            let name = outURL.lastPathComponent, sourceName = stagingURL.lastPathComponent
            let parent = open(outParent.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
            guard parent >= 0 else { throw changed }
            defer { close(parent) }
            let sourceParent = open(stagingURL.deletingLastPathComponent().path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
            guard sourceParent >= 0 else { throw changed }
            defer { close(sourceParent) }
            let flags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
            let source = openat(sourceParent, sourceName, flags)
            guard source >= 0 else { throw changed }
            defer { close(source) }
            guard try DirectoryID(source, ".") == original else { throw changed }
            try lockApp(source)
            // Pin the initial target before any callbacks. Let readers continue
            // during a long copy. Refuse publication if still in use at commit.
            let prior = openat(parent, name, flags)
            guard prior >= 0 || errno == ENOENT else { throw changed }
            defer { if prior >= 0 { close(prior) } }
            let replacing = prior >= 0
            let previous = replacing ? try DirectoryID(prior, ".") : nil
            try selection?.requireTarget(outApp, parent: parent, prior: previous)
            let partial = staging + ".partial"
            let partialID = try? DirectoryID(AT_FDCWD, partial)
            let stageVol = volume(stagingURL)
            sameVolume = stageVol != nil && stageVol == volume(outParent)
            let destination = try mount ?? BuildMount.capture(outParent)
            try destination?.recheck()
            try checkLocation(stagingURL, parent: sourceParent)
            try checkLocation(outURL, parent: parent)

            func permit() throws {
                if replacing { try lockApp(prior) }
                try BuildFilePlan.requirePublish(staging: staging, final: outApp)
                try destination?.recheck()
                try checkLocation(stagingURL, parent: sourceParent)
                try checkLocation(outURL, parent: parent)
                try selection?.requireTarget(outApp, parent: parent, prior: previous)
                guard try DirectoryID(sourceParent, sourceName) == original,
                      try DirectoryID(AT_FDCWD, staging) == original else { throw changed }
                if let previous {
                    guard try DirectoryID(parent, name) == previous,
                          try DirectoryID(AT_FDCWD, outApp) == previous else { throw changed }
                }
            }

            if sameVolume {
                try permit()
                let operation = UInt32(replacing ? RENAME_SWAP : RENAME_EXCL)
                guard renameatx_np(sourceParent, sourceName, parent, name, operation) == 0 else {
                    throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
                }
                try verifyExchange(from: stagingURL, folder: sourceParent, to: outURL, parent: parent,
                                   ready: original, replaced: previous)
                if let previous, !previous.removeIfUnchanged(sourceParent, sourceName) {
                    warning("[app-copy] " + L.t("Previous app retained at ", "Предыдущая копия оставлена в ") + staging)
                }
                if fm.fileExists(atPath: partial), partialID?.removeIfUnchanged(AT_FDCWD, partial) != true {
                    warning("[app-copy] " + L.t("Temporary item retained at ", "Временный объект оставлен в ") + partial)
                }
            } else {
                try BuildCapacity.checkCopy(stagingURL, target: outParent, space: space, warning: warning)
                try destination?.recheck()
                let temp = outParent.appendingPathComponent(".nt-copy-\(UUID().uuidString).noindex", isDirectory: true)
                let leaf = temp.lastPathComponent
                guard mkdirat(parent, leaf, 0o700) == 0 else {
                    throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
                }
                let folder = openat(parent, leaf, O_DIRECTORY | O_NOFOLLOW | O_RDONLY | O_CLOEXEC)
                let owner = folder >= 0 ? try? DirectoryID(folder, ".") : nil
                func ownsFolder() -> Bool {
                    guard let owner else { return false }
                    return (try? DirectoryID(parent, leaf)) == owner && (try? DirectoryID(AT_FDCWD, temp.path)) == owner
                }

                // A failed copy may leave an unverified child. Only remove a known directory.
                // After a swap only the former destination may be removed. Leave any other entries alone.
                var cleanupID: DirectoryID?
                var rootFD: Int32 = -1
                var installed = false
                var unresolved = false
                func cleanup() -> Bool {
                    guard !unresolved, ownsFolder() else { return false }
                    if let cleanupID, !cleanupID.removeIfUnchanged(folder, name) { return false }
                    return ownsFolder() && unlinkat(parent, leaf, AT_REMOVEDIR) == 0
                }
                func warnAbout(_ path: String) {
                    let message = installed
                        ? L.t("The app was installed. Could not safely clean up the temporary folder.",
                              "Приложение установлено. Безопасно очистить временную папку не удалось.")
                        : L.t("Could not safely clean up the temporary folder.",
                              "Безопасно очистить временную папку не удалось.")
                    warning("[app-copy] " + message + " " + path)
                }
                defer {
                    if !cleanup() { warnAbout(temp.path) }
                    if rootFD >= 0 { close(rootFD) }
                    if folder >= 0 { close(folder) }
                }
                // Both the source and the destination directory are already pinned.
                guard ownsFolder() else { throw changed }
                let copy = temp.appendingPathComponent(name, isDirectory: true)
                // Pin an empty, private root before the first byte is copied.
                // A failed copy can leave gigabytes even when verifyCopy never ran.
                guard mkdirat(folder, name, 0o700) == 0 else {
                    throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
                }
                rootFD = openat(folder, name, O_DIRECTORY | O_NOFOLLOW | O_RDONLY | O_CLOEXEC)
                guard rootFD >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
                let candidate = try DirectoryID(rootFD, ".")
                func copyStillOwned() -> Bool {
                    ownsFolder() && (try? DirectoryID(folder, name)) == candidate &&
                    (try? DirectoryID(AT_FDCWD, copy.path)) == candidate
                }
                guard copyStillOwned() else { throw changed }
                try lockApp(rootFD)
                cleanupID = candidate
                guard (try? DirectoryID(AT_FDCWD, staging)) == original else { throw changed }
                // With a trailing slash copyfile(3) fills our existing directory.
                // Copy extended attributes, links and sparse data without following links.
                let options = copyfile_flags_t(COPYFILE_ALL | COPYFILE_RECURSIVE | COPYFILE_NOFOLLOW | COPYFILE_DATA_SPARSE)
                guard copyfile(staging + "/", copy.path, nil, options) == 0 else {
                    let code = errno
                    throw NSError(domain: NSPOSIXErrorDomain, code: Int(code))
                }
                guard copyStillOwned() else { throw changed }
                try verifyCopy(copy.path)
                try checkLocation(copy, parent: folder)
                try permit()
                guard copyStillOwned(), try DirectoryID(rootFD, ".") == candidate else { throw changed }
                // No remove-then-move fallback. On failure the previous app stays in place.
                let flags = UInt32(replacing ? RENAME_SWAP : RENAME_EXCL)
                guard renameatx_np(folder, name, parent, name, flags) == 0 else {
                    let code = errno
                    if code == ENOTSUP || code == EINVAL {
                        throw BuildError.message(L.t("This volume cannot safely install the app. Choose a local APFS folder.",
                                                     "На этом томе нельзя безопасно установить приложение. Выберите локальную папку на APFS."))
                    }
                    throw NSError(domain: NSPOSIXErrorDomain, code: Int(code))
                }
                unresolved = true
                try verifyExchange(from: copy, folder: folder, to: outURL, parent: parent,
                                   ready: candidate, replaced: previous)
                unresolved = false
                installed = true
                cleanupID = previous
                if !original.removeIfUnchanged(AT_FDCWD, staging) { warnAbout(staging) }
                if fm.fileExists(atPath: partial), partialID?.removeIfUnchanged(AT_FDCWD, partial) != true {
                    warnAbout(partial)
                }
            }
            return nil
        } catch {
            if !sameVolume {
                let reason = "[app-copy] " + FriendlyError.describe(error)
                guard let sourceID, (try? DirectoryID(AT_FDCWD, staging)) == sourceID else { return reason }
                return reason + "\n" + L.t("The original build is in \(staging)", "Собранное приложение осталось в \(staging)")
            }
            guard let sourceID, (try? DirectoryID(AT_FDCWD, staging)) == sourceID else { return FriendlyError.describe(error) }
            return L.t("Could not publish app (\(error.localizedDescription)). Staging left at \(staging)",
                       "Не удалось опубликовать приложение (\(error.localizedDescription)). Staging: \(staging)")
        }
    }

    static func removeStaging(_ path: String) {
        let fm = FileManager.default
        for candidate in [path, path + ".partial"] where fm.fileExists(atPath: candidate) {
            try? fm.removeItem(atPath: candidate)
        }
    }
}
