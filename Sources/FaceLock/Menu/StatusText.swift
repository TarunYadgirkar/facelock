import FaceLockCore
import Foundation

/// The menu header's wording: a short pill label, a headline and a detail line, split from the
/// engine's one-sentence status.
struct StatusText: Equatable {
    let pill: String
    let headline: String
    let detail: String?

    static func make(_ state: WatcherState, line: StatusLine, now: Date) -> StatusText {
        let (head, rest) = split(line.text)
        var detail = rest
        if state.watchState == .present || state.watchState == .checking, let next = state.nextCheckAt {
            let secs = max(0, Int(next.timeIntervalSince(now).rounded()))
            let tail = "Next check in \(secs) s."
            detail = detail.map { "\($0). \(tail)" } ?? tail
        } else if state.watchState == .looking, let hint = unclearHint(state.lastUnclearFlags) {
            detail = detail.map { "\($0). \(hint)" } ?? hint
        }
        return StatusText(pill: pill(state.watchState), headline: head, detail: detail)
    }

    static func unclearHint(_ flags: QualityFlags) -> String? {
        if flags.contains(.dark) { return "More light may help." }
        if flags.contains(.cutOff) { return "Center your face in the camera." }
        if flags.contains(.tooSmall) { return "Move closer to the camera." }
        if flags.contains(.blurry) { return "Hold still for a moment." }
        if flags.contains(.turned) { return "Face the camera." }
        if flags.contains(.tilted) { return "Keep your head level." }
        return nil
    }

    /// "Watching. You were here 12 s ago" and "Not protecting: camera access is off" each
    /// become a headline and a detail.
    static func split(_ text: String) -> (String, String?) {
        for separator in [": ", ". "] {
            if let r = text.range(of: separator) {
                let rest = String(text[r.upperBound...])
                return (String(text[..<r.lowerBound]), rest.prefix(1).uppercased() + rest.dropFirst())
            }
        }
        return (text, nil)
    }

    static func pill(_ s: WatchState) -> String {
        switch s {
        case .present: return "Watching"
        case .checking: return "Checking"
        case .looking: return "Looking"
        case .stranger: return "Not you"
        case .countdown: return "Locking"
        case .paused: return "Paused"
        case .notProtecting: return "Off"
        case .suspended: return "Resting"
        }
    }

    static func fixTitle(_ fix: StatusFix) -> String {
        switch fix {
        case .openCameraSettings: return "Turn On Camera Access"
        case .startEnrollment: return "Set Up FaceLock"
        case .reenroll: return "Set Up Again"
        case .downloadModel: return "Download the Face Model…"
        }
    }
}
