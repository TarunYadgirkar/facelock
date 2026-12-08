import FaceLockCore
import Foundation

/// Replays a check log to ask what a lower T would have done. Analysis only: it reads the log,
/// prints aggregates and changes nothing. Scores in the log are a window's best, and its quality
/// flags are the union over its frames, so "would have passed" is an estimate per window.
enum CalibrationReplay {
    static let candidates = stride(from: 60, through: 44, by: -1).map { Float($0) / 100 }

    struct Episode {
        var records: [CheckRecord] = []
        var checks: [CheckRecord] { records.filter { $0.event == .check } }
        /// The misses that led to the countdown, when there was one.
        var beforeCountdown: [CheckRecord]? {
            guard let i = records.firstIndex(where: { $0.event == .check && $0.kind == .countdown }) else { return nil }
            return records[..<i].filter { $0.event == .check }
        }
        var locked: Bool { records.contains { $0.event == .lock } }
        var faceInView: Bool { checks.contains { ($0.faceCount ?? 0) > 0 } }
    }

    static func run(log: URL, inForce: Float?, within: Double) throws -> [String: Any] {
        guard FileManager.default.fileExists(atPath: log.path) else { throw BenchError("no check log at \(log.path)") }
        let records = TelemetryLog(url: log).records(since: .distantPast).sorted { $0.at < $1.at }
        let checks = records.filter { $0.event == .check }
        let floor = ModelCalibration.floor
        let logged = thresholdsInForce(records)
        let ownerMin = checks.filter { $0.verdict == .owner }.compactMap(\.bestScore).min()
        // A log from before thresholds were written has none: the lowest owner score stands in.
        let fallback = inForce ?? ownerMin.map { ($0 * 100).rounded(.down) / 100 } ?? ModelCalibration.ceiling
        func threshold(at i: Int) -> Float { inForce ?? logged[i] ?? fallback }

        var corroborated: Set<Int> = []
        let indexed = records.enumerated().filter { $0.element.event == .check }
        for (n, (i, r)) in indexed.enumerated() where isClean(r) && r.verdict == .unclear && (r.bestScore ?? 1) < threshold(at: i) {
            for (_, next) in indexed[(n + 1)...] {
                let started = next.at.addingTimeInterval(-(next.onTime ?? 0))
                // Log times are whole seconds, hence the extra one.
                if started.timeIntervalSince(r.at) > within + 1 || next.verdict == .stranger { break }
                if next.verdict == .owner, [.recheck, .countdown, .confirm].contains(next.kind) {
                    corroborated.insert(i)
                    break
                }
            }
        }
        let scores = corroborated.compactMap { records[$0].bestScore }.map(Double.init)
        let episodes = self.episodes(records)
        let countdowns = episodes.compactMap(\.beforeCountdown)
        let faceLocks = episodes.filter { $0.locked && $0.faceInView }
        func passes(_ r: CheckRecord, _ c: Float) -> Bool {
            r.verdict == .unclear && (r.quality ?? []).isEmpty && (r.bestScore ?? -1) >= c && (r.anchorScore ?? -1) >= floor
        }
        let table = candidates.map { c -> [String: Any] in
            ["T": two(c),
             "countdowns_avoided": countdowns.filter { $0.contains { passes($0, c) } }.count,
             "face_in_view_locks_avoided": faceLocks.filter { $0.checks.contains { passes($0, c) } }.count,
             "uncorroborated_windows_passing": indexed.filter { passes($0.element, c) && !corroborated.contains($0.offset) }.count]
        }
        func q(_ x: Double) -> Double { scores.isEmpty ? .nan : rounded(Stats.quantile(scores, x), 3) }
        return [
            "log": ["records": records.count, "checks": checks.count, "first": iso(records.first?.at), "last": iso(records.last?.at)],
            "threshold_in_force": inForce.map { ["given": two($0)] } ?? (logged.contains { $0 != nil }
                ? ["from": "the log's start and thresholds records"] : ["inferred_from_lowest_owner_score": two(fallback)]),
            "corroborated_owner_windows": [
                "rule": "one face, no quality flag, scored below T, and a recheck, countdown or confirm recognised the owner "
                    + "within \(Int(within)) s with no stranger window between",
                "n": scores.count, "min": q(0), "p5": q(0.05), "p25": q(0.25), "median": q(0.5), "p75": q(0.75), "max": q(1),
                "per_0.01": Dictionary(grouping: scores) { String(format: "%.2f", ($0 * 100).rounded(.down) / 100) }.mapValues(\.count),
            ],
            "logged": ["countdowns": countdowns.count, "locks": episodes.filter(\.locked).count, "face_in_view_locks": faceLocks.count],
            "candidates": table,
            "floor": ["F": two(floor), "note": "F stays the hard lower bound: no candidate below it is considered, and a "
                + "window passes only with its anchor score at or above F."],
        ]
    }

    static func isClean(_ r: CheckRecord) -> Bool {
        r.faceCount == 1 && (r.quality ?? []).isEmpty && r.bestScore != nil
    }

    /// T as the log's own `start` and `thresholds` records give it, per record; nil where unknown.
    static func thresholdsInForce(_ records: [CheckRecord]) -> [Float?] {
        var current: Float?
        return records.map { r in
            if r.event == .start || r.event == .thresholds { current = r.threshold }
            return current
        }
    }

    /// The stretch from the first miss after the owner was seen to the owner verdict or lock that ends it.
    static func episodes(_ records: [CheckRecord]) -> [Episode] {
        var out: [Episode] = [], current = Episode()
        func close() {
            if !current.records.isEmpty { out.append(current) }
            current = Episode()
        }
        for r in records where [.check, .cancel, .lock].contains(r.event) {
            if r.event == .check, r.verdict == .owner {
                if r.kind == .countdown || r.kind == .confirm { current.records.append(r) }
                close()
            } else if r.event == .lock {
                current.records.append(r)
                close()
            } else if r.event == .check || !current.records.isEmpty {
                current.records.append(r)
            }
        }
        close()
        return out
    }

    static func two(_ x: Float) -> String { String(format: "%.2f", x) }

    static func iso(_ d: Date?) -> String { d.map { ISO8601DateFormatter().string(from: $0) } ?? "" }
}
