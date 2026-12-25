import Foundation

/// Extra detail from nxnative's JSONL protocol. NxNativeProgress owns the overall
/// fraction. A completed step (including a cache check) never completes the app.
struct BuildProgress: Equatable, Sendable {
    struct Count: Equatable, Sendable {
        let done: Int
        let total: Int?
        let unit: String
        let estimated: Bool
        var remaining: Int? {
            guard !estimated, let total, done <= total, unit == "shaders" || unit == "batches" else { return nil }
            return total - done
        }
    }

    enum CacheChange: String, Sendable { case chain, inputs }
    // Set by the launcher before it can read engine output. The first valid
    // stage replaces this value even when its plan has no total stage count.
    enum Preparation: Sendable { case inputs, folders, engine, profile, python, command, launch }
    var preparation: Preparation?
    private(set) var stage = ""
    private(set) var number: Int?
    private(set) var stages: Int?
    private(set) var step = ""
    private(set) var count: Count?
    private(set) var eta: Int?
    private(set) var cacheChange: CacheChange?
    private(set) var stopped = false
    var isPrewarm: Bool { step == "prewarm" || step.hasPrefix("prewarm (") || step.hasPrefix("prewarm:") }

    // The next line may arrive minutes later. Flush transitions and final counts
    // immediately while ordinary log output keeps its existing batching.
    func needsDisplay(after previous: BuildProgress) -> Bool {
        stage != previous.stage || number != previous.number || step != previous.step
            || stopped != previous.stopped || cacheChange != previous.cacheChange || (count == nil) != (previous.count == nil)
            || (count?.remaining == 0 && previous.count?.remaining != 0)
    }

    static func advancing(_ previous: Double, with value: Double?) -> Double {
        guard let value, value.isFinite else { return previous }
        return max(previous, min(0.99, value))
    }

    /// Keep the last active stage and its last known count on failure. A driver
    /// can exit without emitting stage_end. Never reuse an earlier completed step.
    func finished(status: Int32, cancelled: Bool) -> Self {
        guard status != 0, !cancelled, !stage.isEmpty || preparation != nil else { return Self() }
        var last = self
        last.stopped = true
        last.eta = nil
        last.cacheChange = nil
        return last
    }

    private static func number(_ value: Any?) -> Double? {
        guard let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(),
              n.doubleValue.isFinite, n.doubleValue >= 0 else { return nil }
        return n.doubleValue
    }

    private static func integer(_ value: Any?) -> Int? {
        guard let n = number(value), n <= 9_007_199_254_740_991 else { return nil }
        return Int(exactly: n)
    }

    mutating func apply(_ line: String) {
        guard line.first == "{", let obj = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
              let event = obj["ev"] as? String else { return }
        if event == "shaders_stale" {
            guard !stopped else { return }
            if let reason = obj["reason"] as? String, let change = CacheChange(rawValue: reason) {
                cacheChange = change
            }
            return
        }
        guard let k = Self.integer(obj["k"]), k > 0 else { return }
        if event == "stage" {
            let n = Self.integer(obj["n"])
            guard obj["n"] == nil || obj["n"] is NSNull || (n ?? 0) >= k,
                  let name = obj["name"] as? String, !name.isEmpty else { return }
            // The engine can start a new plan at k=1 or add extra stages mid-build.
            self = BuildProgress()
            number = k
            stages = n
            stage = name
            step = obj["step"] as? String ?? ""
            return
        }
        guard !stopped, k == number, (obj["name"] as? String ?? stage) == stage else { return }
        if event == "stage_end" {
            let ok = obj["ok"] as? NSNumber
            let failed = ok.map { CFGetTypeID($0) == CFBooleanGetTypeID() && !$0.boolValue } ?? false
            self = finished(status: failed ? 1 : 0, cancelled: false)
            return
        }
        guard event == "step" || event == "progress" else { return }
        // Each event reports a snapshot of one step. Do not mix the compiler's
        // item count with prewarm batches, byte offsets or an earlier estimate.
        if let next = obj["step"] as? String { step = next }
        count = nil
        eta = nil
        guard event == "progress", let done = Self.integer(obj["done"]) else { return }
        let total = Self.integer(obj["total"]).flatMap { $0 > 0 ? $0 : nil }
        let unit = obj["unit"] as? String ?? ""
        count = Count(done: done, total: total, unit: unit, estimated: obj["est"] as? Bool == true)
        if let total, done < total, let seconds = Self.number(obj["eta"]), seconds > 0 {
            eta = Int(exactly: seconds.rounded(.up))
        }
    }

    static func selfTest() -> Bool {
        var p = BuildProgress()
        for phase in [Preparation.profile, .launch] {
            p.preparation = phase
            p.apply("ERROR: failed before the first stage")
            let early = p.finished(status: 2, cancelled: false)
            guard early.stopped, early.preparation == phase, early.number == nil, early.count == nil,
                  p.finished(status: 0, cancelled: false) == BuildProgress(),
                  p.finished(status: 15, cancelled: true) == BuildProgress() else { return false }
        }
        p.apply(#"{"ev":"stage","k":1,"name":"rewrite"}"#)
        guard p.preparation == nil else { return false }
        p.apply(#"{"ev":"stage_end","k":1,"ok":true}"#)
        guard p.finished(status: 2, cancelled: false) == BuildProgress() else { return false }
        p.apply(#"{"ev":"stage","k":3,"n":5,"name":"Mac shaders","step":"checking the inputs"}"#)
        p.apply(#"{"ev":"shaders_stale","reason":"chain","count":24063}"#)
        // LEGO City build-cc4.log:17, represented as the corresponding JSON event.
        p.apply(#"{"ev":"progress","k":3,"name":"Mac shaders","step":"compiling","done":1695,"total":24063,"unit":"shaders","eta":398}"#)
        guard p.count?.remaining == 22368, p.eta == 398, p.cacheChange == .chain else { return false }
        let interrupted = p.finished(status: 23, cancelled: false)
        guard interrupted.stopped, interrupted.count == p.count, interrupted.step == "compiling",
              interrupted.eta == nil, interrupted.cacheChange == nil,
              p.finished(status: 0, cancelled: false) == BuildProgress(),
              p.finished(status: 15, cancelled: true) == BuildProgress() else { return false }
        p.apply(#"{"ev":"step","k":3,"step":"writing the library image"}"#)
        guard p.count == nil, p.eta == nil else { return false }
        p.apply(#"{"ev":"stage","k":4,"name":"address regions"}"#)
        guard p.stage == "address regions", p.stages == nil, p.cacheChange == nil else { return false }
        p.apply(#"{"ev":"stage","k":5,"n":6,"name":"Pipeline archive"}"#)
        for done in [0, 2, 3] {
            p.apply(#"{"ev":"progress","k":5,"step":"applegpu_g13s: compiling","done":\#(done),"total":3,"unit":"batches"}"#)
            guard !p.isPrewarm, p.count?.remaining == 3 - done else { return false }
            p.apply(#"{"ev":"progress","k":5,"step":"prewarm (applegpu_g13s)","done":1,"total":7,"unit":"batches"}"#)
            guard p.isPrewarm, p.count?.remaining == 6 else { return false }
        }
        p.apply(#"{"ev":"progress","k":5,"step":"compiling","done":2,"total":null,"unit":"shaders","eta":10}"#)
        guard p.count?.done == 2, p.count?.remaining == nil, p.eta == nil else { return false }
        p.apply(#"{"ev":"progress","k":5,"step":"compiling","done":2,"total":2,"est":true,"unit":"shaders"}"#)
        guard p.count?.remaining == nil else { return false }
        p.apply(#"{"ev":"progress","k":5,"done":false,"total":2,"unit":"shaders"}"#)
        guard p.count == nil else { return false }
        p.apply(#"{"ev":"stage_end","k":5,"ok":false}"#)
        p.apply(#"{"ev":"progress","k":5,"done":3,"total":3,"unit":"shaders"}"#)
        guard p.stopped, p.stage == "Pipeline archive", p.count == nil else { return false }
        p.apply(#"{"ev":"stage","k":6,"name":"Mac app"}"#)
        guard !p.stopped, p.stage == "Mac app" else { return false }
        p.apply(#"{"ev":"stage_end","k":6,"ok":true}"#)
        return p == BuildProgress() && advancing(0.7, with: 0.1) == 0.7 && advancing(0.7, with: 1) == 0.99
    }
}
