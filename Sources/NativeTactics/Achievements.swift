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
    static let maxBinaryBytes = 32 * 1024 * 1024

    static func format(of rules: [String: Any]) -> String {
        (rules["format"] as? String) ?? "rkb_json"
    }

    static func filePattern(of rules: [String: Any]) -> String {
        if let p = rules["files"] as? String, !p.isEmpty { return p }
        switch format(of: rules) {
        case "rkb_json": return "^RKB[A-Za-z0-9_]*\\.SAVE$"
        case "json": return "^.*\\.json$"
        case "binary": return "^.*$"
        default: return "^.*$"
        }
    }

    static func hexOrInt(_ v: Any?) -> Int? {
        if let n = number(v), n >= 0, n.rounded() == n, n <= Double(Int.max) { return Int(n) }
        if let s = v as? String {
            let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
            if t.hasPrefix("0x") || t.hasPrefix("0X") { return Int(t.dropFirst(2), radix: 16) }
            return Int(t)
        }
        return nil
    }

    static func saveDir(_ root: URL, format fmt: String = "rkb_json") throws -> URL {
        if fmt != "rkb_json" {
            var s = stat()
            if lstat(root.path, &s) == 0, (s.st_mode & S_IFMT) == S_IFDIR {
                let saveSub = root.appendingPathComponent("save")
                if lstat(saveSub.path, &s) == 0, (s.st_mode & S_IFMT) == S_IFDIR {
                    return saveSub
                }
                return root
            }
            return try fail()
        }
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
    static func files(_ root: URL, rules: [String: Any]? = nil) throws -> [URL] {
        let fmt = rules.map { format(of: $0) } ?? "rkb_json"
        let pat = rules.map { filePattern(of: $0) } ?? "^RKB[A-Za-z0-9_]*\\.SAVE$"
        let all = try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.range(of: pat, options: .regularExpression) != nil }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        if fmt == "rkb_json" {
            guard all.contains(where: { $0.lastPathComponent == "RKB_Profile.SAVE" }) else { return try fail() }
        }
        var regular: [URL] = []
        for p in all {
            var s = stat()
            guard lstat(p.path, &s) == 0 else { return try fail() }
            if (s.st_mode & S_IFMT) == S_IFLNK { return try fail() }
            guard (s.st_mode & S_IFMT) == S_IFREG else {
                if fmt == "rkb_json" { return try fail() }
                continue
            }
            if fmt != "rkb_json", s.st_size > maxBinaryBytes { return try fail() }
            regular.append(p)
        }
        return regular
    }
    static func fingerprint(_ root: URL, rules: [String: Any]? = nil) throws -> String {
        var d = Data()
        for p in try files(root, rules: rules) {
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
    static func validateBinaryRule(_ r: [String: Any], _ depth: Int = 0) throws {
        guard depth <= 8 else { return try fail() }
        if r["all"] != nil || r["any"] != nil {
            let op = r["all"] != nil ? "all" : "any"
            guard r.count == 1, let rs = r[op] as? [[String: Any]], !rs.isEmpty, rs.count <= 64 else { return try fail() }
            for child in rs { try validateBinaryRule(child, depth + 1) }
            return
        }
        guard let op = r["op"] as? String else { return try fail() }
        var allowed: Set<String> = ["op", "offset", "file"]
        switch op {
        case "u8", "u16le", "u32le", "u64le", "f32le":
            guard hexOrInt(r["offset"]) != nil else { return try fail() }
            allowed.formUnion(["gte", "eq", "neq"])
            guard r["gte"] != nil || r["eq"] != nil || r["neq"] != nil else { return try fail() }
            if let v = r["gte"], number(v) == nil { return try fail() }
            if let v = r["eq"], number(v) == nil { return try fail() }
            if let v = r["neq"], number(v) == nil { return try fail() }
        case "bit_set":
            guard hexOrInt(r["offset"]) != nil, let b = hexOrInt(r["bit"]), b >= 0, b < 65536 else { return try fail() }
            allowed.insert("bit")
        case "bitcount_gte":
            guard hexOrInt(r["offset"]) != nil, let len = hexOrInt(r["length"]), len > 0, len <= 65536,
                  let t = number(r["gte"]), t > 0 else { return try fail() }
            allowed.formUnion(["length", "gte"])
        default:
            return try fail()
        }
        if let f = r["file"] { guard let s = f as? String, !s.isEmpty, s.count <= 128 else { return try fail() } }
        guard Set(r.keys).isSubset(of: allowed) else { return try fail() }
    }

    static func validateFSRule(_ r: [String: Any], _ depth: Int = 0) throws {
        guard depth <= 8 else { return try fail() }
        if r["all"] != nil || r["any"] != nil {
            let op = r["all"] != nil ? "all" : "any"
            guard r.count == 1, let rs = r[op] as? [[String: Any]], !rs.isEmpty, rs.count <= 64 else { return try fail() }
            for child in rs { try validateFSRule(child, depth + 1) }
            return
        }
        guard let op = r["op"] as? String else { return try fail() }
        var allowed: Set<String> = ["op"]
        switch op {
        case "exists":
            guard let f = r["file"] as? String, !f.isEmpty, f.count <= 128 else { return try fail() }
            allowed.insert("file")
        case "file_count_gte":
            guard let t = number(r["gte"]), t > 0 else { return try fail() }
            allowed.formUnion(["gte", "file"])
            if let f = r["file"] { guard let s = f as? String, !s.isEmpty, s.count <= 128 else { return try fail() } }
        case "file_size_gte":
            guard let f = r["file"] as? String, !f.isEmpty, f.count <= 128,
                  let t = number(r["gte"]), t > 0 else { return try fail() }
            allowed.formUnion(["file", "gte"])
        default:
            return try fail()
        }
        guard Set(r.keys).isSubset(of: allowed) else { return try fail() }
    }

    static func measureBinary(_ named: [(String, Data)], _ rule: [String: Any]) throws -> (Bool, Double, Double) {
        if rule["all"] != nil || rule["any"] != nil {
            let all = rule["all"] != nil
            guard let rules = rule[all ? "all" : "any"] as? [[String: Any]], !rules.isEmpty else { return try fail() }
            let results = try rules.map { try measureBinary(named, $0).0 }
            let ok = all ? results.allSatisfy { $0 } : results.contains(true)
            return (ok, ok ? 1 : 0, 1)
        }
        guard let op = rule["op"] as? String, let offset = hexOrInt(rule["offset"]) else { return try fail() }
        let fileFilter = rule["file"] as? String
        let candidates = fileFilter.map { pat in
            named.filter { $0.0.range(of: pat, options: .regularExpression) != nil }
        } ?? named
        var bestCurrent = 0.0
        var target = 1.0
        var matched = false
        switch op {
        case "u8", "u16le", "u32le", "u64le", "f32le":
            let width = op == "u8" ? 1 : (op == "u16le" ? 2 : (op == "u64le" ? 8 : 4))
            if let gte = number(rule["gte"]) { target = gte }
            for (_, data) in candidates {
                guard offset >= 0, offset + width <= data.count else { continue }
                let val: Double = data.withUnsafeBytes { raw in
                    let p = raw.baseAddress!.advanced(by: offset)
                    switch op {
                    case "u8": return Double(p.load(as: UInt8.self))
                    case "u16le":
                        var v: UInt16 = 0; memcpy(&v, p, 2); return Double(UInt16(littleEndian: v))
                    case "u32le":
                        var v: UInt32 = 0; memcpy(&v, p, 4); return Double(UInt32(littleEndian: v))
                    case "u64le":
                        var v: UInt64 = 0; memcpy(&v, p, 8); return Double(UInt64(littleEndian: v))
                    default:
                        var bits: UInt32 = 0; memcpy(&bits, p, 4); let f = Float(bitPattern: UInt32(littleEndian: bits))
                        return f.isFinite ? Double(f) : .nan
                    }
                }
                guard val.isFinite else { continue }
                bestCurrent = max(bestCurrent, val)
                if let gte = number(rule["gte"]), val >= gte { matched = true }
                else if let eq = number(rule["eq"]), val == eq { matched = true }
                else if let neq = number(rule["neq"]), val != neq { matched = true }
            }
            if rule["gte"] == nil { bestCurrent = matched ? 1 : 0; target = 1 }
        case "bit_set":
            guard let bit = hexOrInt(rule["bit"]), bit >= 0 else { return try fail() }
            let byteOff = offset + (bit / 8)
            let mask = UInt8(1 << (bit % 8))
            for (_, data) in candidates {
                guard byteOff >= 0, byteOff < data.count else { continue }
                if (data[byteOff] & mask) != 0 { matched = true; bestCurrent = 1; break }
            }
        case "bitcount_gte":
            guard let len = hexOrInt(rule["length"]), len > 0, let gte = number(rule["gte"]) else { return try fail() }
            target = gte
            for (_, data) in candidates {
                guard offset >= 0, offset + len <= data.count else { continue }
                var bits = 0
                for i in offset..<(offset + len) { bits += data[i].nonzeroBitCount }
                bestCurrent = max(bestCurrent, Double(bits))
                if Double(bits) >= gte { matched = true }
            }
        default:
            return try fail()
        }
        return (matched, bestCurrent, target)
    }

    static func measureFS(_ filesList: [(String, Int64)], _ rule: [String: Any]) throws -> (Bool, Double, Double) {
        if rule["all"] != nil || rule["any"] != nil {
            let all = rule["all"] != nil
            guard let rules = rule[all ? "all" : "any"] as? [[String: Any]], !rules.isEmpty else { return try fail() }
            let results = try rules.map { try measureFS(filesList, $0).0 }
            let ok = all ? results.allSatisfy { $0 } : results.contains(true)
            return (ok, ok ? 1 : 0, 1)
        }
        guard let op = rule["op"] as? String else { return try fail() }
        switch op {
        case "exists":
            guard let pat = rule["file"] as? String else { return try fail() }
            let ok = filesList.contains { $0.0.range(of: pat, options: .regularExpression) != nil }
            return (ok, ok ? 1 : 0, 1)
        case "file_count_gte":
            guard let gte = number(rule["gte"]) else { return try fail() }
            let pat = rule["file"] as? String
            let cnt = Double(pat.map { p in filesList.filter { $0.0.range(of: p, options: .regularExpression) != nil }.count } ?? filesList.count)
            return (cnt >= gte, cnt, gte)
        case "file_size_gte":
            guard let pat = rule["file"] as? String, let gte = number(rule["gte"]) else { return try fail() }
            let maxSize = Double(filesList.filter { $0.0.range(of: pat, options: .regularExpression) != nil }.map(\.1).max() ?? 0)
            return (maxSize >= gte, maxSize, gte)
        default:
            return try fail()
        }
    }

    static func validate(_ r: [String: Any]) throws {
        let fmt = format(of: r)
        guard ["rkb_json", "json", "binary", "fs"].contains(fmt) else { return try fail() }
        guard number(r["schema"]) == 1, let v = number(r["rulesVersion"]), v >= 1,
              let title = r["titleId"] as? String, title.range(of: "^[0-9A-F]{16}$", options: .regularExpression) != nil,
              let entries = r["achievements"] as? [[String: Any]], !entries.isEmpty, entries.count <= 128 else { return try fail() }
        if fmt == "rkb_json" {
            guard r["aggregation"] as? String == "bestSlot" else { return try fail() }
        }
        if let pat = r["files"] {
            guard let s = pat as? String, !s.isEmpty, s.count <= 128 else { return try fail() }
        }
        var ids: Set<String> = []
        for a in entries {
            guard let id = a["id"] as? String, id.range(of: "^[a-z][a-z0-9_]{0,63}$", options: .regularExpression) != nil, !ids.contains(id), let rule = a["rule"] as? [String: Any] else { return try fail() }
            ids.insert(id)
            switch fmt {
            case "binary": try validateBinaryRule(rule)
            case "fs": try validateFSRule(rule)
            default: try validateRule(rule)
            }
        }
    }
    static func evaluateCopy(_ root: URL, _ rules: [String: Any]) throws -> [String: Any] {
        try validate(rules)
        guard let entries = rules["achievements"] as? [[String: Any]] else { return try fail() }
        let fmt = format(of: rules)
        var unlocked: [String] = [], progress: [String: Any] = [:]
        switch fmt {
        case "rkb_json":
            let docs = try documents(root)
            for a in entries {
                guard let id = a["id"] as? String, let rule = a["rule"] as? [String: Any] else { return try fail() }
                let results = try docs.map { try measure($0, rule) }; let current = results.map { $0.1 }.max() ?? 0, target = try measure([:], rule).2
                if results.contains(where: { $0.0 }) { unlocked.append(id) }
                if a["progress"] as? Bool == true { progress[id] = ["current": min(current, target), "target": target] }
            }
        case "json":
            let fs = try files(root, rules: rules)
            let docs: [Any] = try fs.compactMap { try JSONSerialization.jsonObject(with: Data(contentsOf: $0)) }
            for a in entries {
                guard let id = a["id"] as? String, let rule = a["rule"] as? [String: Any] else { return try fail() }
                let results = try docs.map { try measure($0, rule) }; let current = results.map { $0.1 }.max() ?? 0, target = try measure([:], rule).2
                if results.contains(where: { $0.0 }) { unlocked.append(id) }
                if a["progress"] as? Bool == true { progress[id] = ["current": min(current, target), "target": target] }
            }
        case "binary":
            let fs = try files(root, rules: rules)
            let named: [(String, Data)] = try fs.map { ($0.lastPathComponent, try Data(contentsOf: $0)) }
            for a in entries {
                guard let id = a["id"] as? String, let rule = a["rule"] as? [String: Any] else { return try fail() }
                let (ok, current, target) = try measureBinary(named, rule)
                if ok { unlocked.append(id) }
                if a["progress"] as? Bool == true { progress[id] = ["current": min(current, target), "target": target] }
            }
        case "fs":
            let fs = try files(root, rules: rules)
            let listed: [(String, Int64)] = fs.compactMap { url in
                var s = stat(); guard stat(url.path, &s) == 0 else { return nil }
                return (url.lastPathComponent, s.st_size)
            }
            for a in entries {
                guard let id = a["id"] as? String, let rule = a["rule"] as? [String: Any] else { return try fail() }
                let (ok, current, target) = try measureFS(listed, rule)
                if ok { unlocked.append(id) }
                if a["progress"] as? Bool == true { progress[id] = ["current": min(current, target), "target": target] }
            }
        default:
            return try fail()
        }
        return ["unlocked": unlocked.sorted(), "progress": progress]
    }
    static func evaluate(_ input: URL, _ rules: [String: Any]) throws -> ([String: Any], String) {
        let fmt = format(of: rules)
        let root = try saveDir(input, format: fmt), before = try fingerprint(root, rules: rules)
        let tmp = fm.temporaryDirectory.appendingPathComponent("nt-ach-" + UUID().uuidString)
        try fm.createDirectory(at: tmp, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700]); defer { try? fm.removeItem(at: tmp) }
        for p in try files(root, rules: rules) { try fm.copyItem(at: p, to: tmp.appendingPathComponent(p.lastPathComponent)) }
        guard before == (try fingerprint(root, rules: rules)), before == (try fingerprint(tmp, rules: rules)) else { return try fail() }
        return (try evaluateCopy(tmp, rules), before)
    }
    static func userRulesURL(_ title: String) -> URL { Paths.support.appendingPathComponent("profiles/\(title).achievements.json") }
    static func bundledRulesURL(_ title: String) -> URL { Paths.resources.appendingPathComponent("profiles/\(title).achievements.json") }
    static func rulesURL(_ title: String) -> URL {
        let user = userRulesURL(title)
        if fm.fileExists(atPath: user.path) { return user }
        return bundledRulesURL(title)
    }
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
    /// Loader convention: nxnative uses GameDataPaths.saveDirectory; legacy uses STM_PROFILE_DIR or MACNATIVE_DATA_DIR/profile.
    static func profile(_ entry: LibraryEntry) -> URL {
        if let nxSave = GameDataPaths.saveDirectory(for: entry), entry.engine == "nxnative" {
            return nxSave
        }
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
                let fmt = format(of: r)
                let root = try saveDir(profile(e), format: fmt), fp = try fingerprint(root, rules: r), old = try state(title)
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

        // Universal engine tests: json, binary (u32le, f32le, bit_set, bitcount_gte, OOB, symlink), fs.
        do {
            let tmp = fm.temporaryDirectory.appendingPathComponent("nt-ach-uni-" + UUID().uuidString)
            try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
            defer { try? fm.removeItem(at: tmp) }

            // 1. Generic JSON save format
            let jsonDir = tmp.appendingPathComponent("json_save")
            try fm.createDirectory(at: jsonDir, withIntermediateDirectories: true)
            try Data("{\"coins\": 250, \"cleared\": true}".utf8).write(to: jsonDir.appendingPathComponent("slot0.json"))
            let jsonRules: [String: Any] = [
                "schema": 1, "rulesVersion": 1, "titleId": "0100317013770000", "format": "json", "files": "^slot.*\\.json$",
                "achievements": [
                    ["id": "rich", "progress": true, "rule": ["op": "gte", "path": ["coins"], "gte": 100]],
                    ["id": "clear", "rule": ["op": "true", "path": ["cleared"]]],
                    ["id": "whale", "progress": true, "rule": ["op": "gte", "path": ["coins"], "gte": 1000]]
                ]
            ]
            let (jRes, _) = try evaluate(jsonDir, jsonRules)
            check("universal json unlocked", (jRes["unlocked"] as? [String]) == ["clear", "rich"])
            let jWhale = (jRes["progress"] as? [String: [String: Any]])?["whale"]
            check("universal json progress", number(jWhale?["current"]) == 250 && number(jWhale?["target"]) == 1000)

            // 2. Binary save format (u32le, f32le, bit_set, bitcount_gte, out-of-bounds safety)
            let binDir = tmp.appendingPathComponent("bin_save")
            try fm.createDirectory(at: binDir, withIntermediateDirectories: true)
            var bytes = [UInt8](repeating: 0, count: 32)
            var score: UInt32 = UInt32(5000).littleEndian
            withUnsafeBytes(of: &score) { for i in 0..<4 { bytes[4 + i] = $0[i] } }
            var pct: UInt32 = Float(75.5).bitPattern.littleEndian
            withUnsafeBytes(of: &pct) { for i in 0..<4 { bytes[8 + i] = $0[i] } }
            bytes[16] = 0b0010_0101 // bits 0, 2, 5 set (3 bits)
            bytes[17] = 0b0000_0011 // bits 8, 9 set (2 bits -> total 5 bits in 2 bytes)
            try Data(bytes).write(to: binDir.appendingPathComponent("SlotData_0.dat"))
            let binRules: [String: Any] = [
                "schema": 1, "rulesVersion": 1, "titleId": "0100B8E016F76000", "format": "binary", "files": "^SlotData_\\d+\\.dat$",
                "achievements": [
                    ["id": "high_score", "progress": true, "rule": ["op": "u32le", "offset": "0x04", "gte": 1000]],
                    ["id": "completion", "rule": ["op": "f32le", "offset": 8, "gte": 50]],
                    ["id": "trophy_five", "rule": ["op": "bit_set", "offset": "0x10", "bit": 5]],
                    ["id": "trophy_nine", "rule": ["op": "bit_set", "offset": "0x10", "bit": 9]],
                    ["id": "five_trophies", "progress": true, "rule": ["op": "bitcount_gte", "offset": 16, "length": 2, "gte": 5]],
                    ["id": "oob_safe", "rule": ["op": "u32le", "offset": 9999, "gte": 1]]
                ]
            ]
            let (bRes, _) = try evaluate(binDir, binRules)
            check("universal binary unlocked + OOB safe", (bRes["unlocked"] as? [String]) == ["completion", "five_trophies", "high_score", "trophy_five", "trophy_nine"])

            // 3. Symlink rejection in binary save directory
            try fm.createSymbolicLink(at: binDir.appendingPathComponent("SlotData_9.dat"), withDestinationURL: binDir.appendingPathComponent("SlotData_0.dat"))
            check("universal binary rejects symlink", (try? evaluate(binDir, binRules)) == nil)

            // 4. Filesystem format
            let fsDir = tmp.appendingPathComponent("fs_save")
            try fm.createDirectory(at: fsDir, withIntermediateDirectories: true)
            try Data(repeating: 1, count: 64).write(to: fsDir.appendingPathComponent("ACHIEVEMENTS.SAV"))
            let fsRules: [String: Any] = [
                "schema": 1, "rulesVersion": 1, "titleId": "01007820196A6000", "format": "fs",
                "achievements": [
                    ["id": "started", "rule": ["op": "exists", "file": "^ACHIEVEMENTS\\.SAV$"]],
                    ["id": "sized", "rule": ["op": "file_size_gte", "file": "^ACHIEVEMENTS\\.SAV$", "gte": 32]],
                    ["id": "many", "rule": ["op": "file_count_gte", "gte": 5]]
                ]
            ]
            let (fRes, _) = try evaluate(fsDir, fsRules)
            check("universal fs unlocked", (fRes["unlocked"] as? [String]) == ["sized", "started"])
        } catch {
            check("universal achievements tests", false)
        }
        rdrGoldenTests(check)
    }

    private static func rdrGoldenTests(_ check: (String, Bool) -> Void) {
        // Numeric ID order from the Switch build's rdr2_Achievements.xml.
        let expectedIDs = [
            "platinum", "sp_first_new_austin_mission", "sp_completed_new_austin", "sp_completed_nuevo_paraiso_1",
            "sp_completed_nuevo_paraiso_2", "sp_first_west_elizabeth_mission", "sp_completed_west_elizabeth", "sp_completed_homestead",
            "sp_i_remember", "spmp_large_cards_hand", "spmp_liars_dice", "spmp_ringers_horseshoes",
            "sp_new_austin_hideouts", "sp_ghost_town_hideouts", "sp_nuevo_paraiso_hideouts", "sp_brawl",
            "sp_first_rcm", "sp_rcm", "sp_horsebreaking", "sp_bounty_hunter",
            "sp_hogtie_rail", "sp_first_weapon_purchase", "sp_bear_skins", "sp_first_outfit",
            "sp_cash", "sp_first_ambient_challenge", "sp_not_casual", "sp_fame",
            "sp_gold_medal", "sp_buffalo_kill", "sp_map_exploration", "sp_pardon_letter",
            "sp_one_hundred_club", "sp_player_horse_dedication", "sp_oj_reference", "spmp_mounted_weapon_kills",
            "spmp_sidearm_kills", "spmp_longarm_kills", "spmp_headshots", "spmp_animal_kills",
            "sp_map_axe_master", "sp_mode_at_rifle_challenge", "z_story_north", "z_story_frontier",
            "z_story_mexico", "z_story_home", "z_ambient_control_all", "z_ambient_one_hundred",
            "z_ambient_challenges", "z_unicorn", "z_chupacabra", "z_sasquatch"
        ]
        let titleID = "01007820196A6000"
        do {
            let data = try Data(contentsOf: bundledRulesURL(titleID))
            guard let profile = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let entries = profile["achievements"] as? [[String: Any]] else {
                throw AchievementError.invalidInput
            }
            try validate(profile)
            check("RDR bundled profile has 52 valid binary rules",
                  entries.count == 52 && profile["titleId"] as? String == titleID
                  && number(profile["rulesVersion"]) == 1 && format(of: profile) == "binary"
                  && filePattern(of: profile) == #"^ACHIEVEMENTS\.SAV$"#)

            let tmp = fm.temporaryDirectory.appendingPathComponent("nt-ach-rdr-" + UUID().uuidString)
            try fm.createDirectory(at: tmp, withIntermediateDirectories: false)
            defer { try? fm.removeItem(at: tmp) }
            let save = tmp.appendingPathComponent("ACHIEVEMENTS.SAV")
            func unlocked(_ bytes: Data) throws -> [String] {
                try bytes.write(to: save)
                let (result, _) = try evaluate(tmp, profile)
                guard let ids = result["unlocked"] as? [String] else { throw AchievementError.invalidInput }
                return ids
            }

            var empty = Data(repeating: 0, count: 0xA8)
            empty[0x00] = 1
            empty[0x08] = 0x88
            empty[0x0C] = 0x88
            empty[0x20] = 1
            empty[0x24] = 52
            check("RDR empty flags unlock nothing", try unlocked(empty).isEmpty)
            for (id, expectedID) in expectedIDs.enumerated() {
                var single = empty
                single[0x28 + id] = 1
                check("RDR achievement byte \(id) unlocks \(expectedID)", try unlocked(single) == [expectedID])
            }

            var multiple = empty
            for id in [0, 20, 40, 41, 51] { multiple[0x28 + id] = 1 }
            multiple[0x28 + 19] = 2
            check("RDR multiple flags unlock only bytes equal to 1",
                  try unlocked(multiple) == ["platinum", "sp_hogtie_rail", "sp_map_axe_master",
                                             "sp_mode_at_rifle_challenge", "z_sasquatch"])

            var all = empty
            for id in expectedIDs.indices { all[0x28 + id] = 1 }
            check("RDR all flags unlock all achievements", try unlocked(all) == expectedIDs.sorted())
            for (name, offset) in [("XOR", 0x10), ("container version", 0x01), ("achievement count", 0x25)] {
                var invalid = all
                invalid[offset] = 1
                check("RDR invalid \(name) blocks all achievements", try unlocked(invalid).isEmpty)
            }

            // The other file has all flags set and must be excluded by the profile's filename filter.
            try all.write(to: tmp.appendingPathComponent("ACHIEVEMENTSX.SAV"))
            check("RDR only reads ACHIEVEMENTS.SAV", try unlocked(empty).isEmpty)
        } catch {
            check("RDR bundled profile and synthetic save", false)
        }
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
