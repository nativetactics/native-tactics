import Foundation
import Combine

/// Reads optional additional translations from bundled `Resources/Localizable.xcstrings`.
/// Built-in `en` and `ru` remain instant and zero-overhead; any extra languages added via
/// `scripts/l10n.py import <lang> <file.json>` are picked up automatically without restart.
final class StringCatalogStore: @unchecked Sendable {
    static let shared = StringCatalogStore()
    private let lock = NSLock()
    private var loaded = false
    /// [langCode: [englishKey: translatedValue]]
    private var tables: [String: [String: String]] = [:]
    private var languages: [String] = ["en", "ru"]

    private init() {}

    func load(from url: URL? = Bundle.main.url(forResource: "Localizable", withExtension: "xcstrings")) {
        lock.lock()
        defer { lock.unlock() }
        loaded = true
        guard let url,
              let data = try? Data(contentsOf: url),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let strings = root["strings"] as? [String: Any] else { return }
        var newTables: [String: [String: String]] = [:]
        var langs = Set<String>(["en", "ru"])
        for (key, rawEntry) in strings {
            guard let entry = rawEntry as? [String: Any],
                  let locs = entry["localizations"] as? [String: Any] else { continue }
            for (lang, rawLoc) in locs {
                guard let loc = rawLoc as? [String: Any],
                      let unit = loc["stringUnit"] as? [String: Any],
                      let state = unit["state"] as? String, state == "translated",
                      let value = unit["value"] as? String, !value.isEmpty else { continue }
                langs.insert(lang)
                newTables[lang, default: [:]][key] = value
            }
        }
        tables = newTables
        languages = ["en", "ru"] + langs.subtracting(["en", "ru"]).sorted()
    }

    private func ensureLoadedLocked() {
        if !loaded {
            lock.unlock()
            load()
            lock.lock()
        }
    }

    var availableLanguages: [String] {
        lock.lock()
        ensureLoadedLocked()
        let out = languages
        lock.unlock()
        return out
    }

    func lookup(key: String, lang: String) -> String? {
        lock.lock()
        ensureLoadedLocked()
        let val = tables[lang]?[key]
        lock.unlock()
        return val
    }
}

/// Live locale: UI refreshes when the user changes language in Settings (no restart).
/// Priority: `SWITCHTOMAC_LANG` env → Prefs `language` → system preferred language.
final class LocaleState: ObservableObject {
    static let shared = LocaleState()
    @Published private(set) var revision = 0
    private init() {}

    var languageCode: String {
        if let e = ProcessInfo.processInfo.environment["SWITCHTOMAC_LANG"], !e.isEmpty {
            return e.hasPrefix("ru") ? "ru" : e
        }
        if let saved = Prefs.d.string(forKey: "language"), saved != "system", !saved.isEmpty {
            return saved
        }
        let pref = Locale.preferredLanguages.first ?? "en"
        if pref.hasPrefix("ru") { return "ru" }
        let base = pref.split(separator: "-").first.map(String.init) ?? "en"
        if StringCatalogStore.shared.availableLanguages.contains(pref) { return pref }
        if StringCatalogStore.shared.availableLanguages.contains(base) { return base }
        return "en"
    }

    var russian: Bool { languageCode == "ru" }

    func setLanguage(_ value: String) {
        Prefs.d.set(value, forKey: "language")
        revision &+= 1
        objectWillChange.send()
    }

    func bump() { revision &+= 1; objectWillChange.send() }
}

/// Multi-language UI strings backed by `Localizable.xcstrings` with instant live switching.
/// Built-in `en` / `ru` work directly; extra languages imported into `Localizable.xcstrings`
/// are resolved automatically from the catalog with English fallback.
enum L {
    private static let buildTables: [String: [String: String]] = {
        let dir = Paths.resources.appendingPathComponent("l10n", isDirectory: true)
        var tables: [String: [String: String]] = [:]
        for code in ["en", "ru"] {
            if let data = try? Data(contentsOf: dir.appendingPathComponent("\(code).json")),
               let table = try? JSONDecoder().decode([String: String].self, from: data) {
                tables[code] = table
            }
        }
        return tables
    }()

    static var russian: Bool { LocaleState.shared.russian }
    static func t(_ en: String, _ ru: String) -> String {
        let code = LocaleState.shared.languageCode
        if code == "ru" { return ru }
        if code == "en" { return en }
        return StringCatalogStore.shared.lookup(key: en, lang: code) ?? en
    }

    /// Build translations use the JSON tables when present. Older packaging still uses the inline defaults.
    static func build(_ en: String, _ ru: String) -> String {
        if russian { return buildTables["ru"]?[en] ?? ru }
        return buildTables["en"]?[en] ?? en
    }
}
