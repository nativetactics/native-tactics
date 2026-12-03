import Foundation

/// LumaDock-style: turn a failed build log into one short, actionable hint (EN/RU via L.t).
enum BuildHints {
    struct Hit {
        let en: String
        let ru: String
        var text: String { L.t(en, ru) }
    }

    /// Scan the tail of the log (and the exit status) for the most useful next step.
    static func classify(log: [String], status: Int32, cancelled: Bool) -> String? {
        if cancelled || status == 15 || status == 9 {
            return Hit(en: "Build was cancelled. Run Build again when ready.",
                       ru: "Сборка отменена. Нажмите «Собрать», когда будете готовы.").text
        }
        if status == 3 {
            return Hit(en: "The engine finished but the .app did not appear. Check the log path above and free disk space, then rebuild.",
                       ru: "Движок завершился, но .app не появился. Смотрите журнал выше, освободите место на диске и соберите снова.").text
        }
        let tail = log.suffix(80).joined(separator: "\n").lowercased()
        let full = log.joined(separator: "\n").lowercased()
        let blob = tail.count >= 200 ? tail : full

        if blob.contains("metal toolchain") || blob.contains("metalcompiler") || blob.contains("xcodebuild -downloadcomponent metaltoolchain")
            || blob.contains("macnative_no_metal") || blob.contains("metal did not keep") {
            return Hit(en: "Metal Toolchain is missing or incomplete. In Native Tactics → Library, install Metal Toolchain (or open Xcode once to accept the licence), then rebuild.",
                       ru: "Нет Metal Toolchain. В Native Tactics → Библиотека установите Metal Toolchain (или откройте Xcode и примите лицензию), затем соберите снова.").text
        }
        if blob.contains("prod.keys") || blob.contains("title.keys") || blob.contains("missing keys")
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
        return Paths.sub("staging").appendingPathComponent("\(base).\(id).building.app").path
    }

    /// Publish staging → final. Uses replace when final exists (APFS-atomic on same volume,
    /// or stages a sibling on the target volume first when publishing to an external disk); otherwise move.
    /// Returns nil on success, or an error message.
    static func publish(staging: String, final outApp: String) -> String? {
        let fm = FileManager.default
        guard fm.fileExists(atPath: staging) else {
            return L.t("Staging app missing after a successful engine exit: \(staging)",
                       "После успешного выхода движка нет staging-приложения: \(staging)")
        }
        let stagingURL = URL(fileURLWithPath: staging)
        let outURL = URL(fileURLWithPath: outApp)
        let outParent = outURL.deletingLastPathComponent()
        do {
            if fm.fileExists(atPath: outApp) {
                let stageVol = (try? stagingURL.resourceValues(forKeys: [.volumeIdentifierKey]))?.volumeIdentifier as? NSObject
                let outVol = (try? outParent.resourceValues(forKeys: [.volumeIdentifierKey]))?.volumeIdentifier as? NSObject
                let sameVolume = (stageVol != nil && outVol != nil && stageVol == outVol)
                if sameVolume {
                    _ = try fm.replaceItemAt(outURL, withItemAt: stagingURL, backupItemName: nil, options: .usingNewMetadataOnly)
                } else {
                    let sibling = outParent.appendingPathComponent(".\(outURL.lastPathComponent).\(UUID().uuidString).incoming.app")
                    try? fm.removeItem(at: sibling)
                    do {
                        try fm.copyItem(at: stagingURL, to: sibling)
                        _ = try fm.replaceItemAt(outURL, withItemAt: sibling, backupItemName: nil, options: .usingNewMetadataOnly)
                        try? fm.removeItem(at: sibling)
                    } catch {
                        try? fm.removeItem(at: sibling)
                        throw error
                    }
                }
            } else {
                try fm.moveItem(at: stagingURL, to: outURL)
            }
            // Leftover staging (replace or cross-volume copy may leave it)
            removeStaging(staging)
            return nil
        } catch {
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
