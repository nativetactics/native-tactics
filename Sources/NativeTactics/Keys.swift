import Foundation

/// prod.keys: parsed locally (names and lengths only; key values are never printed or logged).
struct KeysReport {
    var path: String
    var count = 0
    var headerKey = false
    var masterKeys: [Int] = [], titlekeks: [Int] = [], keyAreaApp: [Int] = []
    var problems: [String] = []
    var ncaCheck: String?
    var ok: Bool { problems.isEmpty }
    var summary: String {
        if !ok { return problems.joined(separator: "; ") }
        let g = masterKeys.max().map { String(format: "%02x", $0) } ?? "-"
        var s = L.t("\(count) keys, header_key OK, master keys 00…\(g)", "\(count) ключей, header_key в порядке, мастер-ключи 00…\(g)")
        if let c = ncaCheck { s += L.t(", NCA header check: \(c)", ", проверка заголовка NCA: \(c)") }
        return s
    }
}

enum Keys {
    /// Parse prod.keys text entirely in memory (no temporary plaintext file on disk).
    static func parseText(_ text: String, path: String) -> KeysReport {
        var r = KeysReport(path: path)
        var lengths: [String: Int] = [:]
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.split(separator: "#", maxSplits: 1).first.map(String.init)?.trimmingCharacters(in: .whitespaces) ?? ""
            guard let eq = line.firstIndex(of: "=") else { continue }
            let name = line[..<eq].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: eq)...].trimmingCharacters(in: .whitespaces)
            guard value.count % 2 == 0, value.allSatisfy({ $0.isHexDigit }) else {
                r.problems.append(L.t("bad hex for \(name)", "неверное hex-значение у \(name)")); continue
            }
            lengths[name] = value.count / 2
        }
        r.count = lengths.count
        func gens(_ prefix: String, expectedBytes: Int) -> [Int] {
            lengths.keys.compactMap { k -> Int? in
                guard k.hasPrefix(prefix), k.count == prefix.count + 2 else { return nil }
                guard lengths[k] == expectedBytes else {
                    r.problems.append(L.t("\(k) must be \(expectedBytes) bytes (\(expectedBytes * 2) hex chars)",
                                          "\(k) должен быть \(expectedBytes) байт (\(expectedBytes * 2) hex-символов)"))
                    return nil
                }
                return Int(k.dropFirst(prefix.count), radix: 16)
            }.sorted()
        }
        r.headerKey = lengths["header_key"] == 32
        // 128-bit keys → 16 bytes → 32 hex chars; header_key is 256-bit (32 bytes).
        r.masterKeys = gens("master_key_", expectedBytes: 16)
        r.titlekeks = gens("titlekek_", expectedBytes: 16)
        r.keyAreaApp = gens("key_area_key_application_", expectedBytes: 16)
        if !r.headerKey { r.problems.append(L.t("header_key missing or not 32 bytes", "нет header_key или он не 32 байта")) }
        if r.masterKeys.isEmpty { r.problems.append(L.t("no master_key_XX", "нет master_key_XX")) }
        if r.titlekeks.isEmpty { r.problems.append(L.t("no titlekek_XX (needed for NSP)", "нет titlekek_XX (нужны для NSP)")) }
        if r.keyAreaApp.isEmpty { r.problems.append(L.t("no key_area_key_application_XX", "нет key_area_key_application_XX")) }
        return r
    }

    static func parse(_ path: String) -> KeysReport {
        guard let text = try? SecureStore.withPlaintext([path], { try String(contentsOfFile: $0[0], encoding: .utf8) }) else {
            var r = KeysReport(path: path)
            r.problems.append(L.t("cannot read the file", "не удаётся прочитать файл"))
            return r
        }
        return parseText(text, path: path)
    }

    /// Functional check: decrypt an NCA header from the firmware folder or a game file with header_key (engine's parser).
    /// `enginePathOverride` is a temporary CLI `--engine-path` (Prefs not written yet).
    static func verify(_ r: inout KeysReport, against sample: String?, enginePathOverride: String? = nil) {
        guard r.ok, let sample,
              let j = Inspector.run(["keys", sample], keys: r.path, enginePathOverride: enginePathOverride) else { return }
        if let c = j["nca_check"] as? String { applyCheck(c, to: &r) }
    }

    static func applyCheck(_ check: String, to report: inout KeysReport) {
        switch check {
        case "ok": report.ncaCheck = "OK"
        case "sample-plain":
            report.ncaCheck = L.t("plain header, keys not tested", "открытый заголовок, проверка ключей не выполнена")
        case "sample-invalid":
            report.ncaCheck = L.t("invalid sample, check the package", "образец недоступен, проверьте пакет")
        default:
            let issue = L.t("NCA header validation failed. Check the sample and keys.",
                            "Не удалось проверить заголовок NCA. Проверьте образец и ключи.")
            report.ncaCheck = issue
            report.problems.append(issue)
        }
    }

    /// Store a private copy under Application Support (0600), so later builds do not depend on the original location.
    static func storeCopy(_ path: String, name: String) -> String? {
        let dst = Paths.sub("keys").appendingPathComponent(name.hasSuffix(".enc") ? name : name + ".enc")
        do { try SecureStore.store(SecureStore.read(URL(fileURLWithPath: path)), at: dst); return dst.path } catch { return nil }   // never deletes before the copy succeeded
    }

    /// prod.keys left by emulators the player already set up.
    static func autodetect() -> [String] {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        var c: [String] = []
        for app in ["Ryujinx", "Ryubing", "yuzu", "suyu", "sudachi", "citron", "eden"] {
            for sub in ["system", "keys", ""] {
                c.append("\(home)/Library/Application Support/\(app)/\(sub)/prod.keys")
            }
        }
        c += ["\(home)/.switch/prod.keys", "\(home)/.local/share/yuzu/keys/prod.keys", "\(home)/Downloads/prod.keys"]
        return c.map { ($0 as NSString).standardizingPath }.filter { FileManager.default.fileExists(atPath: $0) }
    }
}
