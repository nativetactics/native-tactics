import Foundation
import CryptoKit
import Darwin
import SwiftUI

enum AchievementError: Error { case invalidInput }
enum Achievements {
    static let defaultTitle = "010067300059A000"
    static let fm = FileManager.default
    static func fail<T>() throws -> T { throw AchievementError.invalidInput }
    static func saveName(_ name: String) -> Bool {
        name.range(of: "^RKB[A-Za-z0-9_]*\\.SAVE$", options: .regularExpression) != nil
    }
    static func saveDir(_ root: URL) throws -> URL {
        if fm.fileExists(atPath: root.appendingPathComponent("RKB_Profile.SAVE").path) { return root }
        var found: [URL] = []
        for base in [root, root.appendingPathComponent("profile")] {
            let sd = base.appendingPathComponent("save")
            for p in (try? fm.contentsOfDirectory(at: sd, includingPropertiesForKeys: nil)) ?? [] {
                if p.lastPathComponent.range(of: "^[a-fA-F0-9]{32}$", options: .regularExpression) == nil { continue }
                let u = p.appendingPathComponent("user")
                if fm.fileExists(atPath: u.appendingPathComponent("RKB_Profile.SAVE").path) { found.append(u) }
            }
        }
        guard found.count == 1 else { return try fail() }; return found[0]
    }
    static func files(_ root: URL) throws -> [URL] {
        let ps = try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil).filter { saveName($0.lastPathComponent) }.sorted { $0.lastPathComponent < $1.lastPathComponent }
        guard ps.contains(where: { $0.lastPathComponent == "RKB_Profile.SAVE" }) else { return try fail() }
        for p in ps { var s = stat(); guard lstat(p.path, &s) == 0, (s.st_mode & S_IFMT) == S_IFREG else { return try fail() } }
        return ps
    }
    static func fingerprint(_ root: URL) throws -> String {
        var d = Data()
        for p in try files(root) {
            var s = stat(); guard stat(p.path, &s) == 0 else { return try fail() }
            d.append(Data("\(p.lastPathComponent)\0\(s.st_mtimespec.tv_sec):\(s.st_mtimespec.tv_nsec):\(s.st_size)\n".utf8))
        }
        return SHA256.hash(data: d).map { String(format: "%02x", $0) }.joined()
    }
    static func namespace(_ p: URL) throws -> [String: Any] {
        guard fm.fileExists(atPath: p.path) else { return [:] }
        guard let d = try JSONSerialization.jsonObject(with: Data(contentsOf: p)) as? [String: Any], let elements = d["myElements"] as? [[String: Any]] else { return try fail() }
        var result: [String: Any] = [:]
        for e in elements {
            guard let name = e["myNamespace"] as? String, let data = e["myData"] as? [String: Any], result[name] == nil else { return try fail() }
            result[name] = data
        }
        return result
    }
    static func summaryGroups(_ profile: [String: Any]) throws -> [[[String: Any]]] {
        guard let summary = (profile["ProfileSummary"] ?? [:]) as? [String: Any],
              let rawGroups = (summary["mySlotsInfos"] ?? []) as? [Any] else { return try fail() }
        return try rawGroups.map { raw in
            guard let group = raw as? [String: Any], let summaries = (group["SlotsSummaries"] ?? []) as? [Any] else { return try fail() }
            return try summaries.map { raw in
                guard let summary = raw as? [String: Any] else { return try fail() }; return summary
            }
        }
    }
    static func documents(_ root: URL) throws -> [[String: Any]] {
        let profile = try namespace(root.appendingPathComponent("RKB_Profile.SAVE"))
        let groups = try summaryGroups(profile)
        var docs: [[String: Any]] = []
        for i in 1...3 {
            let p = root.appendingPathComponent("RKB\(i)_Slot.SAVE")
            guard fm.fileExists(atPath: p.path) else { continue }
            let summaries = groups.compactMap { ss in ss.count >= i ? ss[i-1] : nil }
            docs.append(["slot": try namespace(p), "world": try namespace(root.appendingPathComponent("RKB\(i)_WorldProgress.SAVE")), "summaries": summaries,
                         "dlc": try namespace(root.appendingPathComponent("RKB\(i)_DK_Slot.SAVE")), "dlcWorld": try namespace(root.appendingPathComponent("RKB\(i)_DK_WorldProgress.SAVE"))])
        }
        return docs
    }
    static func number(_ v: Any?) -> Double? {
        guard let n = v as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(), n.doubleValue.isFinite else { return nil }; return n.doubleValue
    }
    static func values(_ obj: Any, _ path: [Any]) -> [Any] {
        var current: [Any] = [obj]
        for key in path {
            var next: [Any] = []
            for v in current {
                if key as? String == "*" {
                    if let a = v as? [Any] { next += a }
                    else if let d = v as? [String: Any] { next += d.keys.sorted().compactMap { d[$0] } }
                } else if let n = number(key), n >= 0, n.rounded() == n, let a = v as? [Any], n < Double(a.count) { next.append(a[Int(n)]) }
                else if let k = key as? String, let d = v as? [String: Any], let x = d[k] { next.append(x) }
            }
            current = next
        }
        return current
    }
    static func measure(_ doc: Any, _ rule: [String: Any]) throws -> (Bool, Double, Double) {
        if rule["all"] != nil || rule["any"] != nil {
            let all = rule["all"] != nil
            guard let rules = rule[all ? "all" : "any"] as? [[String: Any]], !rules.isEmpty else { return try fail() }
            let results = try rules.map { try measure(doc, $0).0 }; let ok = all ? results.allSatisfy { $0 } : results.contains(true)
            return (ok, ok ? 1 : 0, 1)
        }
        guard let path = rule["path"] as? [Any], let op = rule["op"] as? String else { return try fail() }
        let vs = values(doc, path); var n = 0.0, target = 1.0
        switch op {
        case "count":
            for v in vs { if let predicate = rule["where"] as? [String: Any] { if try measure(v, predicate).0 { n += 1 } } else { n += 1 } }
            guard let t = number(rule["gte"]) else { return try fail() }; target = t
        case "gte": n = max(vs.compactMap { number($0) }.max() ?? 0, 0); guard let t = number(rule["gte"]) else { return try fail() }; target = t
        case "exists": n = vs.isEmpty ? 0 : 1
        case "true": n = vs.contains { v in guard let b = v as? NSNumber else { return false }; return CFGetTypeID(b) == CFBooleanGetTypeID() && b.boolValue } ? 1 : 0
        default: return try fail()
        }
        return (n >= target, n, target)
    }
    static func validateRule(_ r: [String: Any], _ depth: Int = 0) throws {
        guard depth <= 8 else { return try fail() }
        if r["all"] != nil || r["any"] != nil {
            let op = r["all"] != nil ? "all" : "any"
            guard r.count == 1, let rs = r[op] as? [[String: Any]], !rs.isEmpty, rs.count <= 64 else { return try fail() }
            for child in rs { try validateRule(child, depth + 1) }; return
        }
        guard let op = r["op"] as? String, ["count", "gte", "exists", "true"].contains(op), let path = r["path"] as? [Any], path.count <= 32 else { return try fail() }
        for k in path {
            if let key = k as? String, !key.isEmpty, key.count <= 128 { continue }
            if let n = number(k), n >= 0, n.rounded() == n { continue }; return try fail()
        }
        var allowed: Set<String> = ["op", "path"]
        if op == "count" || op == "gte" { allowed.insert("gte"); guard let t = number(r["gte"]), t > 0 else { return try fail() } }
        if op == "count" { allowed.insert("where") }
        guard Set(r.keys).isSubset(of: allowed) else { return try fail() }
        if let w = r["where"] { guard let child = w as? [String: Any] else { return try fail() }; try validateRule(child, depth + 1) }
    }
    static func validate(_ r: [String: Any]) throws {
        guard number(r["schema"]) == 1, r["aggregation"] as? String == "bestSlot", let v = number(r["rulesVersion"]), v >= 1,
              let title = r["titleId"] as? String, title.range(of: "^[0-9A-F]{16}$", options: .regularExpression) != nil,
              let entries = r["achievements"] as? [[String: Any]], !entries.isEmpty, entries.count <= 128 else { return try fail() }
        var ids: Set<String> = []
        for a in entries {
            guard let id = a["id"] as? String, id.range(of: "^[a-z][a-z0-9_]{0,63}$", options: .regularExpression) != nil, !ids.contains(id), let rule = a["rule"] as? [String: Any] else { return try fail() }
            ids.insert(id); try validateRule(rule)
        }
    }
    static func evaluateCopy(_ root: URL, _ rules: [String: Any]) throws -> [String: Any] {
        guard number(rules["schema"]) == 1, rules["aggregation"] as? String == "bestSlot", let entries = rules["achievements"] as? [[String: Any]] else { return try fail() }
        try validate(rules)
        let docs = try documents(root); var unlocked: [String] = [], progress: [String: Any] = [:]
        for a in entries {
            guard let id = a["id"] as? String, let rule = a["rule"] as? [String: Any] else { return try fail() }
            let results = try docs.map { try measure($0, rule) }; let current = results.map { $0.1 }.max() ?? 0, target = try measure([:], rule).2
            if results.contains(where: { $0.0 }) { unlocked.append(id) }
            if a["progress"] as? Bool == true { progress[id] = ["current": min(current, target), "target": target] }
        }
        return ["unlocked": unlocked.sorted(), "progress": progress]
    }
    static func evaluate(_ input: URL, _ rules: [String: Any]) throws -> ([String: Any], String) {
        let root = try saveDir(input), before = try fingerprint(root)
        let tmp = fm.temporaryDirectory.appendingPathComponent("nt-ach-" + UUID().uuidString)
        try fm.createDirectory(at: tmp, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700]); defer { try? fm.removeItem(at: tmp) }
        for p in try files(root) { try fm.copyItem(at: p, to: tmp.appendingPathComponent(p.lastPathComponent)) }
        guard before == (try fingerprint(root)), before == (try fingerprint(tmp)) else { return try fail() }
        return (try evaluateCopy(tmp, rules), before)
    }
    static func rulesURL(_ title: String) -> URL { Paths.resources.appendingPathComponent("profiles/\(title).achievements.json") }
    static func rules(_ title: String) throws -> [String: Any] {
        let url = ProcessInfo.processInfo.environment["STM_ACH_RULES"].map { URL(fileURLWithPath: $0) } ?? rulesURL(title)
        let r = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any] ?? [:]; try validate(r); return r
    }
    static func stateURL(_ title: String) -> URL { Paths.support.appendingPathComponent("achievements/\(title).json") }
    static func state(_ title: String) throws -> [String: Any] {
        let p = stateURL(title); guard fm.fileExists(atPath: p.path) else { return [:] }
        guard let s = try JSONSerialization.jsonObject(with: Data(contentsOf: p)) as? [String: Any], number(s["schema"]) == 1, s["titleId"] as? String == title else { return try fail() }; return s
    }
    @discardableResult static func merge(_ result: [String: Any], _ fp: String, _ rules: [String: Any]) throws -> [String: Any] {
        guard let title = rules["titleId"] as? String else { return try fail() }
        let p = stateURL(title), dir = p.deletingLastPathComponent()
        try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let fd = open(p.deletingPathExtension().appendingPathExtension("lock").path, O_CREAT | O_RDWR | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { return try fail() }; defer { flock(fd, LOCK_UN); close(fd) }
        guard flock(fd, LOCK_EX) == 0 else { return try fail() }
        let old = try state(title), now = ISO8601DateFormatter().string(from: Date())
        var unlocked = old["unlocked"] as? [String: String] ?? [:], progress = old["progress"] as? [String: [String: Any]] ?? [:]
        for id in result["unlocked"] as? [String] ?? [] { unlocked[id] = min(unlocked[id] ?? now, now) }
        for (id, v) in result["progress"] as? [String: [String: Any]] ?? [:] { progress[id] = ["current": max(number(progress[id]?["current"]) ?? 0, number(v["current"]) ?? 0), "target": v["target"] ?? 1] }
        let s: [String: Any] = ["schema": 1, "titleId": title, "rulesVersion": rules["rulesVersion"] ?? 1, "unlocked": unlocked, "progress": progress, "lastEvaluated": now, "saveFingerprint": fp]
        let data = try JSONSerialization.data(withJSONObject: s, options: [.sortedKeys]), tmp = dir.appendingPathComponent(".ach-" + UUID().uuidString)
        defer { try? fm.removeItem(at: tmp) }
        let out = open(tmp.path, O_CREAT | O_EXCL | O_WRONLY, 0o600); guard out >= 0 else { return try fail() }
        let ok = data.withUnsafeBytes { raw -> Bool in
            var offset = 0
            while offset < raw.count { let n = Darwin.write(out, raw.baseAddress!.advanced(by: offset), raw.count - offset); if n <= 0 { return false }; offset += n }
            return fsync(out) == 0
        }
        close(out); guard ok, rename(tmp.path, p.path) == 0 else { return try fail() }; return s
    }
    /// Loader convention: explicit runtime profile wins; otherwise MACNATIVE_DATA_DIR/profile.
    static func profile(_ entry: LibraryEntry) -> URL {
        let rtDir = fm.fileExists(atPath: entry.url.appendingPathComponent("Contents/Resources/runtime/game_env.json").path)
            ? entry.url.appendingPathComponent("Contents/Resources/runtime")
            : entry.url.appendingPathComponent("Contents/Resources/totk")
        let envURL = rtDir.appendingPathComponent("game_env.json")
        let env = (try? JSONSerialization.jsonObject(with: Data(contentsOf: envURL))) as? [String: String] ?? [:]
        if let p = env["STM_PROFILE_DIR"] ?? env["TOTK_PROFILE_DIR"] { return URL(fileURLWithPath: p, relativeTo: rtDir).standardizedFileURL }
        let d = env["MACNATIVE_DATA_DIR"] ?? "\(Paths.support.lastPathComponent)/games/\(entry.titleID ?? defaultTitle)"
        let base = d.hasPrefix("/") ? URL(fileURLWithPath: d) : fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/" + d)
        return base.appendingPathComponent("profile")
    }
    static func refresh(_ entries: [LibraryEntry]) {
        for e in entries {
            guard let title = e.titleID, let r = try? rules(title) else { continue }
            do {
                let root = try saveDir(profile(e)), fp = try fingerprint(root), old = try state(title)
                if old["saveFingerprint"] as? String == fp && number(old["rulesVersion"]) == number(r["rulesVersion"]) { continue }
                let (result, copiedFP) = try evaluate(root, r); try merge(result, copiedFP, r)
            } catch { /* A new or changing save is retried on the next library refresh. */ }
        }
    }
    static func json(_ object: Any) throws -> String { String(decoding: try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]), as: UTF8.self) }
    static func cli(_ argv: [String]) -> Int32 {
        func val(_ key: String) -> String? { argv.firstIndex(of: key).flatMap { $0 + 1 < argv.count ? argv[$0+1] : nil } }
        do {
            if let input = val("--achievements-eval") {
                let title = val("--title") ?? defaultTitle, r = try rules(title), (result, fp) = try evaluate(URL(fileURLWithPath: input), r)
                if argv.contains("--achievements-store") { try merge(result, fp, r) }
                print(try json(result)); return 0
            }
            if let app = val("--achievements-list"), let e = LibraryIndex.detect(app) {
                let title = e.titleID ?? defaultTitle, r = try rules(title)
                refresh([e]); print(try json(["titleId": title, "achievements": masked(r, (try? state(title)) ?? [:]) ])); return 0
            }
            return 64
        } catch { print("achievement evaluation failed (invalid or changing saves/rules/state)"); return 1 }
    }
    static func masked(_ rules: [String: Any], _ state: [String: Any]) -> [[String: Any]] {
        let unlocked = state["unlocked"] as? [String: String] ?? [:], progress = state["progress"] as? [String: Any] ?? [:]
        let entries = rules["achievements"] as? [[String: Any]] ?? []
        let ordered = entries.filter { unlocked[$0["id"] as? String ?? ""] != nil } + entries.filter { unlocked[$0["id"] as? String ?? ""] == nil }
        return ordered.map { a in
            let id = a["id"] as? String ?? "", date = unlocked[id], hidden = a["hidden"] as? Bool == true && date == nil
            return ["id": id, "title": hidden ? L.t("Secret achievement", "Секретное достижение") : L.t((a["title"] as? [String: String])?["en"] ?? "", (a["title"] as? [String: String])?["ru"] ?? ""),
                    "desc": hidden ? "" : L.t((a["desc"] as? [String: String])?["en"] ?? "", (a["desc"] as? [String: String])?["ru"] ?? ""),
                    "icon": date == nil ? "lock" : a["icon"] as? String ?? "trophy", "date": date ?? "", "progress": hidden ? [:] : progress[id] ?? [:]]
        }
    }
    static func localizedDate(_ iso: String, language: String? = nil, timeZone: TimeZone = .current) -> String {
        let parser = ISO8601DateFormatter()
        var date = parser.date(from: iso)
        if date == nil { parser.formatOptions.insert(.withFractionalSeconds); date = parser.date(from: iso) }
        guard let date else { return "" }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: language ?? (L.russian ? "ru" : "en"))
        formatter.timeZone = timeZone
        formatter.setLocalizedDateFormatFromTemplate("dMMMyyyy")
        return formatter.string(from: date)
    }
    static func goldenTests(_ check: (String, Bool) -> Void) {
        if let dir = ProcessInfo.processInfo.environment["STM_ACH_GOLDEN"] {
        do {
            let r = try rules(defaultTitle)
            for p in try fm.contentsOfDirectory(at: URL(fileURLWithPath: dir), includingPropertiesForKeys: nil).filter({ $0.pathExtension == "json" }).sorted(by: { $0.path < $1.path }) {
                let g = try JSONSerialization.jsonObject(with: Data(contentsOf: p)) as! [String: Any]
                let (actual, _) = try evaluate(URL(fileURLWithPath: g["fixture"] as! String), g["overrideRules"] as? [String: Any] ?? r)
                check("achievement golden " + p.deletingPathExtension().lastPathComponent, NSDictionary(dictionary: actual).isEqual(to: g["expected"] as! [AnyHashable: Any]))
            }
        } catch { check("achievement golden input valid", false) }
        }
        do {
            check("achievement numeric booleans excluded", try !measure(["v": true], ["op":"gte","path":["v"],"gte":1]).0)
            check("achievement all same slot", try !measure(["a": 1], ["all":[["op":"exists","path":["a"]],["op":"true","path":["b"]]]]).0)
            check("achievement any", try measure(["v": true], ["any":[["op":"true","path":["v"]],["op":"exists","path":["missing"]]]]).0)
            check("achievement unknown op rejected", (try? measure([:], ["op":"bad","path":[]])) == nil)
        } catch { check("achievement operator tests", false) }
        let invalid: [[String: Any]] = [["mySlotsInfos": [:]], ["mySlotsInfos": "invalid"], ["mySlotsInfos": NSNull()], ["mySlotsInfos": [[:], false]],
            ["mySlotsInfos": [["SlotsSummaries": [:]]]], ["mySlotsInfos": [["SlotsSummaries": "invalid"]]], ["mySlotsInfos": [["SlotsSummaries": NSNull()]]],
            ["mySlotsInfos": [["SlotsSummaries": [[:], NSNull()]]]], ["mySlotsInfos": [["SlotsSummaries": [[:], 0]]]]]
        for (index, summary) in invalid.enumerated() {
            check("achievement malformed summary rejected \(index + 1)", (try? summaryGroups(["ProfileSummary": summary])) == nil)
        }
        let valid: [[String: Any]] = [[:], ["ProfileSummary": [:]], ["ProfileSummary": ["mySlotsInfos": []]], ["ProfileSummary": ["mySlotsInfos": [[:], ["SlotsSummaries": [[:], [:]]]]]]]
        for (index, profile) in valid.enumerated() {
            check("achievement valid summary accepted \(index + 1)", (try? summaryGroups(profile)) != nil)
        }
        let iso = "2026-11-17T23:30:00Z", east = TimeZone(secondsFromGMT: 10 * 3600)!, west = TimeZone(secondsFromGMT: -8 * 3600)!
        let en = localizedDate(iso, language: "en", timeZone: east), ru = localizedDate(iso, language: "ru", timeZone: east)
        check("achievement date EN local next day", en.contains("Nov") && en.contains("18") && !en.contains("T23:"))
        check("achievement date RU UI language", ru.contains("нояб") && ru.contains("18"))
        check("achievement date local previous day", localizedDate(iso, language: "en", timeZone: west).contains("17"))
        check("achievement fractional ISO date", localizedDate("2026-11-17T23:30:00.123Z", language: "en", timeZone: east) == en)
        check("achievement invalid date hidden", localizedDate("invalid") == "")
        let demo: [String: Any] = ["achievements": [["id": "a", "title": ["en": "A", "ru": "A"]], ["id": "b"], ["id": "c", "hidden": true], ["id": "d"]]]
        let rows = masked(demo, ["unlocked": ["b": iso, "d": iso], "progress": ["a": ["current": 3, "target": 10], "c": ["current": 1, "target": 2]]])
        check("achievement stable unlocked first", rows.compactMap { $0["id"] as? String } == ["b", "d", "a", "c"])
        check("achievement locked icon", rows[2]["icon"] as? String == "lock")
        check("achievement locked progress", number((rows[2]["progress"] as? [String: Any])?["current"]) == 3)
        check("achievement secret remains masked", rows[3]["title"] as? String == L.t("Secret achievement", "Секретное достижение") && (rows[3]["progress"] as? [String: Any])?.isEmpty == true && rows[3]["desc"] as? String == "")
    }
}

final class AchievementListModel: ObservableObject { @Published var records: [[String: Any]] = [] }

struct AchievementList: View {
    let title: String
    @Environment(\.dismiss) var dismiss
    @StateObject private var model = AchievementListModel()
    private var heading: String {
        let count = model.records.filter { !($0["date"] as? String ?? "").isEmpty }.count
        return "\(L.t("Achievements", "Достижения")) \(count)/\(model.records.count)"
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack { Label(heading, systemImage: "trophy").font(.title2.bold()); Spacer(); Button(L.t("Back", "Назад")) { dismiss() } }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 16) {
                    ForEach(Array(model.records.enumerated()), id: \.offset) { _, a in
                        HStack(alignment: .top, spacing: 14) {
                            Image(systemName: a["icon"] as? String ?? "trophy").font(.title2).frame(width: 30).foregroundStyle((a["date"] as? String ?? "").isEmpty ? Color.secondary : Color.orange)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(a["title"] as? String ?? "").font(.headline)
                                if let desc = a["desc"] as? String, !desc.isEmpty { Text(desc).font(.callout).foregroundStyle(.secondary) }
                                if let date = a["date"] as? String, !date.isEmpty { Text(Achievements.localizedDate(date)).font(.caption).foregroundStyle(.secondary) }
                                else if let p = a["progress"] as? [String: Any], let c = Achievements.number(p["current"]), let t = Achievements.number(p["target"]) {
                                    Text("\(Int(c))/\(Int(t))").font(.caption).monospacedDigit()
                                }
                            }; Spacer()
                        }.padding(.vertical, 5).opacity((a["date"] as? String ?? "").isEmpty ? 0.6 : 1)
                        Divider()
                    }
                }.padding(.trailing, 10)
            }
        }.padding(24).frame(width: 660, height: 580)
        .onAppear { reload() }
        .onReceive(NotificationCenter.default.publisher(for: .init("STMAchUpdated"))) { _ in reload() }
    }
    private func reload() {
        let t = title
        DispatchQueue.global(qos: .userInitiated).async {
            let rules = (try? Achievements.rules(t)) ?? [:]
            let state = (try? Achievements.state(t)) ?? [:]
            let rows = Achievements.masked(rules, state)
            DispatchQueue.main.async { model.records = rows }
        }
    }
}
