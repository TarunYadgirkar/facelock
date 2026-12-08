import Foundation

public enum CancelCause: String, Codable, Sendable {
    /// The owner's face cancelled the countdown.
    case owner
    /// Mouse, keyboard or "I'm here".
    case input
    /// Some face, not yet known to be the owner.
    case face
}

public enum LockOutcome: String, Codable, Sendable {
    case locked
    /// The lock call did not take; the display slept instead (locks only with "require password immediately").
    case displaySleptOnly = "display_slept_only"
    case failed
    /// `--dry-run` and demos: logged instead of locking.
    case dryRun = "dry_run"

    /// The Mac should have locked and did not.
    public var isFailure: Bool { self == .failed || self == .displaySleptOnly }
}

/// One line of ~/Library/Logs/FaceLock/checks.jsonl. No images, no embeddings, no templates and
/// nothing typed: input appears only as a whole number of seconds since the last event.
public struct CheckRecord: Codable, Equatable, Sendable {
    public enum Event: String, Codable, Sendable {
        case check, cancel, lock, stillFace = "still_face", someoneElse = "someone_else"
        /// A launch: app version, build and the thresholds in force. A copy marked `carried` opens
        /// a file whose own `start` line rotation or pruning took away.
        case start
        /// Calibration changed T, F or S; `note` says why.
        case thresholds
        /// The screen unlocked.
        case unlock
        /// The typing gate was holding the routine check off when watching stopped (lock, sleep, pause).
        case gate
    }

    public static let carriedNote = "carried"

    public var at: Date
    public var event: Event
    public var kind: CheckKind?
    public var onTime: Double?
    public var firstFrame: Double?
    public var settled: Double?
    public var frames: Int?
    public var faceCount: Int?
    public var bestScore: Float?
    public var anchorScore: Float?
    public var quality: [String]?
    public var verdict: WindowVerdict?
    public var cancel: CancelCause?
    public var outcome: LockOutcome?
    public var note: String?
    /// The camera's frame size, so a stream that isn't 640x480 shows up in the log.
    public var frameSize: String?
    public var failedFrames: Int?
    public var version: String?
    public var build: String?
    /// T, F and S.
    public var threshold: Float?
    public var floor: Float?
    public var strangerScore: Float?
    /// Whole seconds since the last keyboard or mouse event when a routine check started.
    public var idle: Int?
    /// Whole seconds the camera had been off since the owner was last seen (or the screen unlocked).
    public var sinceOwner: Int?
    /// Routine check times that passed while typing held the check off.
    public var gateSkipped: Int?
    /// The check ran because the heartbeat ended the typing gate.
    public var heartbeat: Bool?
    /// The kind of camera (built-in, external, continuity), never its name.
    public var camera: String?
    /// The capture format asked of the camera.
    public var format: String?

    public init(at: Date, event: Event, kind: CheckKind? = nil) {
        self.at = at
        self.event = event
        self.kind = kind
    }

    public static func check(_ s: WindowSummary, kind: CheckKind, at: Date) -> CheckRecord {
        var r = CheckRecord(at: at, event: .check, kind: kind)
        r.onTime = s.timing.cameraOn
        r.firstFrame = s.timing.firstFrame
        r.settled = s.timing.settled
        r.frames = s.frames
        r.faceCount = s.maxFaceCount
        r.bestScore = s.bestScore
        r.anchorScore = s.bestAnchorScore
        r.quality = s.qualityFlags.names
        r.verdict = s.verdict
        r.frameSize = s.frameSize?.text
        r.failedFrames = s.failedFrames > 0 ? s.failedFrames : nil
        r.camera = s.capture?.camera
        r.format = s.capture?.format
        return r
    }

    public static func start(version: String, build: String, thresholds: Thresholds?, at: Date) -> CheckRecord {
        var r = CheckRecord(at: at, event: .start)
        r.version = version
        r.build = build
        r.set(thresholds)
        return r
    }

    public static func thresholds(_ t: Thresholds, reason: String?, at: Date) -> CheckRecord {
        var r = CheckRecord(at: at, event: .thresholds)
        r.set(t)
        r.note = reason
        return r
    }

    public mutating func set(_ t: Thresholds?) {
        threshold = t?.accept
        floor = t?.floor
        strangerScore = t?.stranger
    }

    /// What a check or a `gate` record says about the typing gate and the wait before it.
    public mutating func set(_ c: CheckStart) {
        idle = c.idle
        sinceOwner = c.sinceOwner
        gateSkipped = c.gateSkipped
        heartbeat = c.heartbeat ? true : nil
    }

    public static func cancel(_ cause: CancelCause, at: Date) -> CheckRecord {
        var r = CheckRecord(at: at, event: .cancel, kind: .countdown)
        r.cancel = cause
        return r
    }

    public static func lock(_ outcome: LockOutcome, at: Date, note: String? = nil) -> CheckRecord {
        var r = CheckRecord(at: at, event: .lock)
        r.outcome = outcome
        r.note = note
        return r
    }
}
