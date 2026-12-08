import Foundation

public enum WatcherEvent: Equatable, Sendable {
    case start
    case timerFired
    /// Timer fired with observed HID idle seconds so active typing can defer routine camera opens.
    case timerFiredWithInput(secondsSinceInput: TimeInterval)
    case windowFinished(id: Int, summary: WindowSummary)
    /// Input during the countdown (CGEventSource poll) or the "I'm here" button.
    case userInput
    case lockResult(LockOutcome)
    case screenLocked, screenUnlocked
    case displaySlept, displayWoke
    case systemWillSleep, systemDidWake
    case cameraAvailable(Bool)
    /// A setup screen takes the camera; checks resume with one at once when it hands it back.
    case setupStarted, setupEnded
    case pause(Pause)
    case resume
    case checkNow
    case block(NotProtectingReason)
    case unblock
    case settingsChanged(WatcherSettings)
    case powerSourceChanged(onBattery: Bool)
}

public enum WatcherEffect: Equatable, Sendable {
    case startWindow(id: Int, kind: CheckKind, policy: WindowPolicy)
    case abortWindow
    case schedule(at: Date)
    case cancelSchedule
    case showCountdown(endsAt: Date, reason: CountdownReason)
    case hideCountdown
    case startInputMonitor
    case stopInputMonitor
    case lock
    case notify(Notice)
    case record(CheckRecord)
    /// An owner frame the controller may add to the adaptive pool after the safeguards.
    case considerAdaptation(AdaptationCandidate)
}

public struct Transition: Equatable, Sendable {
    public let state: WatcherState
    public let effects: [WatcherEffect]
}

/// The pure presence state machine: no camera, no clock, no timers. The controller feeds it
/// events with the current time and performs the effects it returns.
public enum Watcher {
    public static func reduce(_ state: WatcherState, _ event: WatcherEvent, now: Date) -> Transition {
        var step = Step(s: state, now: now)
        step.handle(event)
        return Transition(state: step.s, effects: step.effects)
    }
}

private struct Step {
    var s: WatcherState
    let now: Date
    var effects: [WatcherEffect] = []

    init(s: WatcherState, now: Date) {
        self.s = s
        self.now = now
    }

    mutating func handle(_ event: WatcherEvent) {
        switch event {
        case .start: if s.isActive { begin(.regular) }
        case .timerFired: timerFired(secondsSinceInput: nil)
        case let .timerFiredWithInput(idle): timerFired(secondsSinceInput: idle)
        case let .windowFinished(id, summary): windowFinished(id, summary)
        case .userInput: userInput()
        case let .lockResult(outcome): lockResult(outcome)
        case .screenLocked: changeAvailability { $0.suppressions.insert(.screenLocked) }
        case .screenUnlocked: screenUnlocked()
        case .displaySlept: changeAvailability { $0.suppressions.insert(.displayAsleep) }
        // Whoever wakes the display gets the normal miss and countdown sequence at once, not a
        // full interval first; a pause that ended during sleep ends now.
        case .displayWoke: wake(.displayAsleep)
        case .systemWillSleep: changeAvailability { $0.suppressions.insert(.systemAsleep) }
        case .systemDidWake: wake(.systemAsleep)
        case let .cameraAvailable(ok):
            if ok {
                changeAvailability(immediate: true) { $0.suppressions.remove(.cameraUnavailable) }
            } else {
                changeAvailability { $0.suppressions.insert(.cameraUnavailable) }
            }
        case .setupStarted: changeAvailability { $0.suppressions.insert(.setup) }
        case .setupEnded: changeAvailability(immediate: true) { $0.suppressions.remove(.setup) }
        case let .pause(p): pause(p)
        case .resume: changeAvailability(immediate: true) { $0.pause = nil }
        case .checkNow: checkNow()
        case let .block(reason): changeAvailability { $0.blocked = reason }
        case .unblock: changeAvailability(immediate: true) { $0.blocked = nil }
        case let .settingsChanged(settings): s.settings = settings
        case let .powerSourceChanged(onBattery): s.onBattery = onBattery
        }
    }

    // MARK: scheduling

    mutating func schedule(after delay: TimeInterval) {
        let at = now.addingTimeInterval(delay)
        s.nextCheckAt = at
        effects.append(.schedule(at: at))
    }

    /// Wakes the timer with the camera off; the menu keeps counting down to the routine check.
    mutating func sampleInput(after delay: TimeInterval, due: Date) {
        let at = now.addingTimeInterval(delay)
        s.nextCheckAt = max(at, due)
        effects.append(.schedule(at: at))
    }

    /// After an owner verdict the routine check is due an interval later. Typing can put it off
    /// only while it has been unbroken since this verdict, and only sampling can tell, so with the
    /// idle gate on the timer wakes before the grace has run out and `timerFired` samples from there.
    mutating func scheduleRoutineCheck() {
        let interval = s.cadence.interval
        let due = now.addingTimeInterval(interval)
        s.routineDueAt = due
        s.inputUnbrokenAt = now
        s.routinePutOff = false
        sampleInput(after: s.settings.idleGated ? min(interval, Self.sampleAfter) : interval, due: due)
    }

    mutating func begin(_ kind: CheckKind, start: CheckStart? = nil) {
        s.lastWindowID += 1
        s.activeWindow = ActiveWindow(id: s.lastWindowID, kind: kind, start: start)
        s.nextCheckAt = nil
        s.routineDueAt = nil
        s.inputUnbrokenAt = nil
        s.routinePutOff = false
        let policy = WindowPolicy.forKind(kind, countdownSeconds: TimeInterval(s.settings.countdownSeconds))
        switch kind {
        case .countdown:
            s.phase = .countdown
            let ends = now.addingTimeInterval(policy.duration)
            s.countdownEndsAt = ends
            effects += [.showCountdown(endsAt: ends, reason: .away), .startInputMonitor]
        case .challenge:
            s.phase = .challenge
            let ends = now.addingTimeInterval(policy.duration)
            s.countdownEndsAt = ends
            effects.append(.showCountdown(endsAt: ends, reason: .headTurn))
        case .confirm:
            break
        case .regular, .recheck, .manual:
            s.phase = .checking(kind)
        }
        effects.append(.startWindow(id: s.lastWindowID, kind: kind, policy: policy))
    }

    mutating func endCountdownUI() {
        s.countdownEndsAt = nil
        s.checkingShown = false
        effects += [.hideCountdown, .stopInputMonitor]
    }

    /// Swaps the countdown for "Checking for you" while the confirm check runs, so the panel
    /// never vanishes right before a lock.
    mutating func showChecking() {
        s.countdownEndsAt = nil
        s.checkingShown = true
        let ends = now.addingTimeInterval(WindowPolicy.recheck.maxOnTime)
        effects += [.stopInputMonitor, .showCountdown(endsAt: ends, reason: .checking)]
    }

    mutating func lock() {
        s.phase = .locking
        s.misses = 0
        s.nextCheckAt = nil
        effects.append(.lock)
    }

    mutating func backToWatching() {
        s.phase = .present
        s.misses = 0
        s.lockFailed = false
        s.lastOwnerSeen = now
        scheduleRoutineCheck()
    }

    // MARK: events

    mutating func timerFired(secondsSinceInput: TimeInterval?) {
        s.nextCheckAt = nil
        if let p = s.pause {
            if p.isExpired(at: now.addingTimeInterval(0.5)) {
                changeAvailability(immediate: true) { $0.pause = nil }
            } else if case let .until(end) = p {
                // Fired early, e.g. after the clock moved back: wait for the end again.
                s.nextCheckAt = end
                effects.append(.schedule(at: end))
            }
            return
        }
        guard s.isActive, s.activeWindow == nil else { return }
        if s.phase == .present, let due = s.routineDueAt, routineCheckWaits(due: due, idle: secondsSinceInput) { return }
        switch s.phase {
        case .present: begin(.regular, start: checkStart(idle: secondsSinceInput))
        case .looking, .stranger: begin(.recheck)
        default: break
        }
    }

    /// A sample comes this long after the newest input: while typing goes on, the next sample
    /// then finds input well inside the grace of this one, even when the timer fires late.
    static let sampleAfter = WatcherSettings.activeInputGrace - WatcherSettings.activeRecheckFloor

    /// The timer fired before the routine check that follows an owner verdict: true when the check
    /// does not start now. Unbroken typing puts it off, up to the heartbeat; otherwise it runs when due.
    mutating func routineCheckWaits(due: Date, idle reading: TimeInterval?) -> Bool {
        // A reading that is not a time counts as none, so it can neither gate nor start a check early.
        let idle = Self.usable(reading)
        if let idle { noteInput(idle) }
        if let idle, s.settings.idleGated, s.inputUnbrokenAt != nil, let seen = s.lastOwnerSeen,
           now.timeIntervalSince(seen) < WatcherSettings.activeHeartbeat {
            let floor = WatcherSettings.activeRecheckFloor, grace = WatcherSettings.activeInputGrace
            // Sample again when the newest input is `sampleAfter` old; once that is under the floor
            // away, when it is a full grace old, which is the moment a gap shows.
            let early = Self.sampleAfter - idle
            let untilSample = early >= floor ? early : max(floor, grace - idle)
            let untilHeartbeat = max(floor, WatcherSettings.activeHeartbeat - now.timeIntervalSince(seen))
            if now.addingTimeInterval(0.5) >= due { s.routinePutOff = true }
            sampleInput(after: min(untilSample, untilHeartbeat), due: due)
            return true
        }
        // The same half second of slack as the end of a pause.
        guard now.addingTimeInterval(0.5) < due else { return false }
        sampleInput(after: due.timeIntervalSince(now), due: due)
        return true
    }

    static func usable(_ reading: TimeInterval?) -> TimeInterval? {
        reading.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
    }

    /// For the log, read before `begin` clears the gate: how long the camera has been off, and
    /// what the typing gate did with the routine check that was due.
    func checkStart(idle reading: TimeInterval? = nil) -> CheckStart {
        var c = CheckStart()
        c.idle = Self.usable(reading).map { Int($0.rounded()) }
        c.sinceOwner = s.lastOwnerSeen.map { Int(now.timeIntervalSince($0).rounded()) }
        if s.routinePutOff, let due = s.routineDueAt {
            c.gateSkipped = Int(max(0, now.timeIntervalSince(due)) / s.cadence.interval) + 1
            c.heartbeat = s.inputUnbrokenAt != nil
                && s.lastOwnerSeen.map { now.timeIntervalSince($0) >= WatcherSettings.activeHeartbeat } == true
        }
        return c
    }

    /// One reading of the time since the last input. Input is unbroken while each sample's newest
    /// input is less than the grace after the one before (the owner verdict at first) and less than
    /// the grace old. Comparing samples catches a gap that typing ended just before a late timer.
    mutating func noteInput(_ idle: TimeInterval) {
        guard let last = s.inputUnbrokenAt else { return }
        let grace = WatcherSettings.activeInputGrace
        let input = now.addingTimeInterval(-idle)
        let broken = idle >= grace || input.timeIntervalSince(last) >= grace
        s.inputUnbrokenAt = broken ? nil : max(last, input)
    }

    mutating func checkNow() {
        guard s.isActive, s.activeWindow == nil else { return }
        switch s.phase {
        case .present, .looking, .stranger:
            effects.append(.cancelSchedule)
            begin(.manual, start: s.routinePutOff ? checkStart() : nil)
        default: break
        }
    }

    mutating func windowFinished(_ id: Int, _ summary: WindowSummary) {
        guard let w = s.activeWindow, w.id == id else { return }
        s.activeWindow = nil
        var record = CheckRecord.check(summary, kind: w.kind, at: now)
        if let start = w.start { record.set(start) }
        effects.append(.record(record))
        if summary.verdict == .cameraFailed { return cameraFailed(w.kind) }
        s.cameraFailures = 0
        switch w.kind {
        case .regular, .recheck, .manual:
            s.lastUnclearFlags = summary.verdict == .unclear ? summary.qualityFlags : []
            afterCheck(summary)
        case .countdown:
            if summary.verdict != .unclear { s.lastUnclearFlags = [] }
            afterCountdown(summary)
        case .confirm:
            s.lastUnclearFlags = []
            endCountdownUI()
            summary.verdict == .owner ? backToWatching() : lock()
        case .challenge:
            s.lastUnclearFlags = []
            afterChallenge(summary)
        }
    }

    /// A window without a usable frame says nothing about the owner: no miss, no lock. The
    /// countdown (if any) stands down, and the same check is retried with backoff.
    mutating func cameraFailed(_ kind: CheckKind) {
        s.cameraFailures += 1
        switch kind {
        case .countdown, .confirm, .challenge:
            endCountdownUI()
            s.phase = .looking
        case .regular, .recheck, .manual:
            s.phase = s.misses > 0 ? .looking : .present
        }
        schedule(after: Cadence.cameraRetryDelay(failures: s.cameraFailures))
    }

    mutating func afterCheck(_ summary: WindowSummary) {
        guard summary.verdict != .owner else { return ownerSeen(summary) }
        s.misses += 1
        s.secondFaceWindows = 0
        s.someoneElseInView = false
        s.stillFace = s.stillFace.reset()
        if summary.verdict != .away { s.strangerOrUnclearSinceUnlock = true }
        if s.misses >= s.cadence.confirmChecks { return begin(.countdown) }
        s.phase = summary.verdict == .stranger ? .stranger : .looking
        schedule(after: s.cadence.delay(after: summary.verdict, misses: s.misses))
    }

    mutating func ownerSeen(_ summary: WindowSummary) {
        s.phase = .present
        s.misses = 0
        s.lockFailed = false
        s.lastOwnerSeen = now
        s.secondFaceWindows = summary.secondFace ? s.secondFaceWindows + 1 : 0
        if !summary.secondFace { s.someoneElseInView = false }
        if s.secondFaceWindows == 2 {
            s.someoneElseInView = true
            effects += [.notify(.someoneElseInView), .record(CheckRecord(at: now, event: .someoneElse))]
            if s.settings.lockWhenSomeoneElseLooks { return lock() }
        }
        if let o = summary.owner {
            if s.settings.adaptation, !summary.secondFace {
                effects.append(.considerAdaptation(AdaptationCandidate(
                    embedding: o.embedding, qualityPassed: true, faceCount: o.faceCount, anchorScore: o.score.anchor,
                    sharpness: Float(o.sharpness))))
            }
            if stillFaceFlagged(o) { return }
        }
        scheduleRoutineCheck()
    }

    /// True when the flag started the head-turn challenge.
    mutating func stillFaceFlagged(_ o: OwnerSample) -> Bool {
        guard s.settings.stillFace != .off else { return false }
        s.stillFace = s.stillFace.adding(StillFaceSample(at: now, landmarks: o.landmarks, boxWidth: o.boxWidth))
        guard s.stillFace.isFlagged else { return false }
        s.stillFace = s.stillFace.reset()
        let observeOnly = s.settings.stillFace == .observe
        var r = CheckRecord(at: now, event: .stillFace)
        r.note = observeOnly ? "observe" : "challenge"
        effects += [.record(r), .notify(.stillFaceFlagged(observeOnly: observeOnly))]
        guard !observeOnly else { return false }
        begin(.challenge)
        return true
    }

    mutating func afterCountdown(_ summary: WindowSummary) {
        if summary.verdict == .owner {
            endCountdownUI()
            effects.append(.record(.cancel(.owner, at: now)))
            return backToWatching()
        }
        guard summary.sawFace else {
            endCountdownUI()
            return lock()
        }
        effects.append(.record(.cancel(.face, at: now)))
        s.phase = .confirming(.face)
        showChecking()
        begin(.confirm)
    }

    mutating func afterChallenge(_ summary: WindowSummary) {
        endCountdownUI()
        summary.verdict == .owner && HeadTurnChallenge.passed(yawRange: summary.yawRange) ? backToWatching() : lock()
    }

    /// Input cancels the countdown once: the forced check that follows locks unless it sees the owner.
    mutating func userInput() {
        guard s.phase == .countdown, s.activeWindow != nil else { return }
        s.activeWindow = nil
        effects.append(.abortWindow)
        effects.append(.record(.cancel(.input, at: now)))
        s.phase = .confirming(.input)
        showChecking()
        begin(.confirm)
    }

    /// After a lock that took, the screen-locked notice follows at once. After one that didn't
    /// (or a dry run's pretend lock) the owner is still away, so FaceLock keeps looking.
    mutating func lockResult(_ outcome: LockOutcome) {
        effects.append(.record(.lock(outcome, at: now)))
        if outcome.isFailure { effects.append(.notify(.lockFailed(outcome))) }
        guard s.phase == .locking else { return }
        s.misses = 0
        s.lockFailed = outcome.isFailure
        s.phase = outcome == .locked ? .present : .looking
        if s.isActive { schedule(after: outcome == .locked ? s.cadence.interval : s.cadence.recheckInterval) }
    }

    mutating func screenUnlocked() {
        let t = now
        effects.append(.record(CheckRecord(at: now, event: .unlock)))
        changeAvailability {
            $0.suppressions.remove(.screenLocked)
            $0.strangerOrUnclearSinceUnlock = false
            $0.lastUnclearFlags = []
            $0.lockFailed = false
            if $0.pause == .untilUnlock || $0.pause?.isExpired(at: t) == true { $0.pause = nil }
        }
        s.lastOwnerSeen = now
    }

    mutating func wake(_ suppression: Suppression) {
        let t = now
        changeAvailability(immediate: true) {
            $0.suppressions.remove(suppression)
            if $0.pause?.isExpired(at: t) == true { $0.pause = nil }
        }
    }

    mutating func pause(_ p: Pause) {
        changeAvailability { $0.pause = p }
        if case let .until(end) = p {
            s.nextCheckAt = end
            effects.append(.schedule(at: end))
        }
    }

    /// Applies a change to pause, block or suppression state, stopping everything when watching
    /// becomes impossible and starting again when it becomes possible.
    mutating func changeAvailability(immediate: Bool = false, _ change: (inout WatcherState) -> Void) {
        let was = s.isActive
        change(&s)
        if was && !s.isActive { stopEverything() }
        if !was && s.isActive {
            s.phase = .present
            s.misses = 0
            immediate ? begin(.regular) : schedule(after: s.cadence.interval)
        }
    }

    mutating func stopEverything() {
        if s.routinePutOff {
            var r = CheckRecord(at: now, event: .gate)
            r.set(checkStart())
            effects.append(.record(r))
        }
        if s.activeWindow != nil { effects.append(.abortWindow) }
        if s.countdownEndsAt != nil || s.checkingShown { endCountdownUI() }
        s.activeWindow = nil
        s.nextCheckAt = nil
        s.routineDueAt = nil
        s.inputUnbrokenAt = nil
        s.routinePutOff = false
        s.phase = .present
        s.misses = 0
        s.secondFaceWindows = 0
        s.someoneElseInView = false
        s.lastUnclearFlags = []
        effects.append(.cancelSchedule)
    }
}
