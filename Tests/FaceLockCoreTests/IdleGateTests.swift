import FaceLockCore
import Foundation
import Testing

/// Typing stands in for the owner only while it has been unbroken since the last owner verdict.
@Suite("Idle gate")
struct IdleGateTests {
    static let grace = WatcherSettings.activeInputGrace
    static let floor = WatcherSettings.activeRecheckFloor
    static let heartbeat = WatcherSettings.activeHeartbeat
    static let interval = Cadence.balanced.interval

    static func afterOwnerVerdict(_ settings: WatcherSettings = WatcherSettings()) -> Harness {
        var h = Harness(settings: settings)
        h.send(.start)
        h.finish(summary(.owner))
        return h
    }

    /// Fires the timer each time it comes due until a window starts, reading the idle time from
    /// `idle` (given the seconds since the verdict). Returns the seconds from the verdict to the window.
    static func runTimer(_ h: inout Harness, since verdict: Date, idle: (TimeInterval) -> TimeInterval) -> TimeInterval {
        while h.startedKind == nil, h.now.timeIntervalSince(verdict) < 2 * heartbeat, let delay = h.scheduledDelay {
            let reading = idle(h.now.timeIntervalSince(verdict) + delay)
            h.send(.timerFiredWithInput(secondsSinceInput: reading), after: delay)
        }
        return h.now.timeIntervalSince(verdict)
    }

    @Test("the owner leaves 5 s after the verdict and someone else types from 25 s on: the check still runs at the interval")
    func ownerLeavesThenSomeoneElseTypes() {
        var h = Self.afterOwnerVerdict()
        let waited = Self.runTimer(&h, since: h.now) { t in t < 25 ? max(0, t - 5) : 0.5 }
        #expect(h.startedKind == .regular)
        #expect(waited == Self.interval)
    }

    @Test("a sample that shows a 10 s gap ends the gate: the timer waits for the due time, then checks whoever is typing")
    func gapSeenAtASample() {
        var h = Self.afterOwnerVerdict()
        h.send(.timerFiredWithInput(secondsSinceInput: 10), after: 10)
        #expect(h.startedKind == nil)
        #expect(h.scheduledDelay == 20)
        h.send(.timerFiredWithInput(secondsSinceInput: 1), after: 20)
        #expect(h.startedKind == .regular)
    }

    @Test("typing that starts just after a 10 s gap, before the next sample, still ends the gate")
    func gapEndedBetweenSamples() {
        var h = Self.afterOwnerVerdict()
        let waited = Self.runTimer(&h, since: h.now) { t in t < 11 ? max(0, t - 0.5) : 0.5 }
        #expect(h.startedKind == .regular)
        #expect(waited == Self.interval)
    }

    @Test("a timer that fires late cannot hide a gap that typing has just ended")
    func gapEndedBeforeALateSample() {
        var h = Self.afterOwnerVerdict()
        h.send(.timerFiredWithInput(secondsSinceInput: 7.5), after: 8)
        #expect(h.startedKind == nil)
        #expect(h.scheduledDelay == 2.5)
        h.send(.timerFiredWithInput(secondsSinceInput: 0.5), after: 4)
        #expect(h.startedKind == nil)
        #expect(h.scheduledDelay == 18)
        h.send(.timerFiredWithInput(secondsSinceInput: 0.5), after: 18)
        #expect(h.startedKind == .regular)
    }

    @Test("a sample cannot vouch for input it did not see: one reading a whole interval after the verdict starts the check")
    func sampleAfterAnUnseenInterval() {
        var h = Self.afterOwnerVerdict()
        h.send(.timerFiredWithInput(secondsSinceInput: 1), after: Self.interval)
        #expect(h.startedKind == .regular)
    }

    @Test("unbroken typing is sampled from the verdict on and puts the check off until the heartbeat, no longer")
    func unbrokenTyping() {
        var h = Self.afterOwnerVerdict()
        let verdict = h.now, due = h.now.addingTimeInterval(Self.interval)
        #expect((h.scheduledDelay ?? .infinity) <= Self.grace)
        #expect(h.state.nextCheckAt == due)
        h.send(.timerFiredWithInput(secondsSinceInput: 0.5), after: h.scheduledDelay ?? 0)
        #expect(h.startedKind == nil)
        #expect(h.state.nextCheckAt == due)
        let waited = Self.runTimer(&h, since: verdict) { _ in 0.5 }
        #expect(h.startedKind == .regular)
        #expect(waited >= Self.heartbeat)
        #expect(waited <= Self.heartbeat + Self.floor)
    }

    @Test("once typing stops, the check it put off runs as soon as the grace has passed")
    func typingStops() {
        var h = Self.afterOwnerVerdict()
        let waited = Self.runTimer(&h, since: h.now) { t in t < 60 ? 0.5 : t - 60 }
        #expect(h.startedKind == .regular)
        #expect(waited >= 60 + Self.grace)
        #expect(waited <= 60 + Self.grace + Self.floor)
    }

    @Test("a timer with no idle reading never starts the check early: it waits for the due time")
    func noIdleReading() throws {
        var h = Self.afterOwnerVerdict()
        let early = try #require(h.scheduledDelay)
        #expect(early < Self.interval)
        h.send(.timerFired, after: early)
        #expect(h.startedKind == nil)
        #expect(h.scheduledDelay == Self.interval - early)
        h.send(.timerFired, after: Self.interval - early)
        #expect(h.startedKind == .regular)
    }

    @Test("a reading that is not a time is no reading: the check waits for the due time", arguments: [TimeInterval.nan, -5])
    func readingThatIsNotATime(_ reading: TimeInterval) throws {
        var h = Self.afterOwnerVerdict()
        let early = try #require(h.scheduledDelay)
        h.send(.timerFiredWithInput(secondsSinceInput: reading), after: early)
        #expect(h.startedKind == nil)
        #expect(h.scheduledDelay == Self.interval - early)
        h.send(.timerFiredWithInput(secondsSinceInput: reading), after: Self.interval - early)
        #expect(h.startedKind == .regular)
    }

    @Test("the retry after a camera failure in Watching keeps its backoff, typing or not")
    func cameraRetryIsNotGated() {
        var h = Self.afterOwnerVerdict()
        h.send(.timerFired, after: Self.interval)
        h.finish(summary(.cameraFailed))
        #expect(h.state.watchState == .present)
        let retry = Cadence.cameraRetryDelay(failures: 1)
        #expect(h.scheduledDelay == retry)
        h.send(.timerFiredWithInput(secondsSinceInput: 0.5), after: retry)
        #expect(h.startedKind == .regular)
    }

    @Test("the first check after an unlock is not put off by typing")
    func afterUnlock() {
        var h = Self.afterOwnerVerdict()
        h.send(.screenLocked, after: 5)
        h.send(.screenUnlocked, after: 60)
        #expect(h.scheduledDelay == Self.interval)
        h.send(.timerFiredWithInput(secondsSinceInput: 0.5), after: Self.interval)
        #expect(h.startedKind == .regular)
    }

    @Test("with the gate off the timer after an owner verdict is the interval, and typing changes nothing")
    func gateOff() {
        var settings = WatcherSettings()
        settings.idleGated = false
        var h = Self.afterOwnerVerdict(settings)
        #expect(h.scheduledDelay == Self.interval)
        #expect(h.state.nextCheckAt == h.now.addingTimeInterval(Self.interval))
        h.send(.timerFiredWithInput(secondsSinceInput: 0.5), after: Self.interval)
        #expect(h.startedKind == .regular)
    }

    @Test("turning the gate off while typing puts the check back on its due time")
    func gateTurnedOffMidWait() {
        var h = Self.afterOwnerVerdict()
        var settings = WatcherSettings()
        settings.idleGated = false
        h.send(.settingsChanged(settings), after: 1)
        h.send(.timerFiredWithInput(secondsSinceInput: 0.5), after: 7)
        #expect(h.startedKind == nil)
        #expect(h.scheduledDelay == 22)
        h.send(.timerFiredWithInput(secondsSinceInput: 0.5), after: 22)
        #expect(h.startedKind == .regular)
    }

    // MARK: what the log says about the gate

    @Test("a routine check logs whole seconds since the last input and since the owner; no gate fields when it ran on time")
    func idleLoggedOnRoutineCheck() {
        var h = Self.afterOwnerVerdict()
        _ = Self.runTimer(&h, since: h.now) { t in t - 2.4 < 0 ? t : 12.6 }
        #expect(h.startedKind == .regular)
        h.finish(summary(.owner), after: 0.4)
        let r = h.records.first { $0.event == .check }
        #expect(r?.idle == 13 && r?.sinceOwner == Int(Self.interval))
        #expect(r?.gateSkipped == nil && r?.heartbeat == nil)
    }

    @Test("unbroken typing to the heartbeat: the check that ends it logs the camera-free stretch and the checks skipped")
    func heartbeatLogged() {
        var h = Self.afterOwnerVerdict()
        let waited = Self.runTimer(&h, since: h.now) { _ in 0.5 }
        #expect(waited == Self.heartbeat)
        h.finish(summary(.owner), after: 0.4)
        let r = h.records.first { $0.event == .check }
        #expect(r?.heartbeat == true && r?.sinceOwner == Int(Self.heartbeat) && r?.idle == 1)
        #expect(r?.gateSkipped == Int((Self.heartbeat - Self.interval) / Self.interval) + 1)
    }

    @Test("typing that stops after the due time: the late check logs the skips, not a heartbeat")
    func gateEndedByAGapLogged() {
        var h = Self.afterOwnerVerdict()
        let waited = Self.runTimer(&h, since: h.now) { t in max(0.5, t - 70) }
        #expect(waited > 70 && waited < Self.heartbeat)
        h.finish(summary(.owner), after: 0.4)
        let r = h.records.first { $0.event == .check }
        #expect(r?.heartbeat == nil && r?.gateSkipped == 2 && r?.sinceOwner == Int(waited.rounded()))
    }

    @Test("the screen locking while typing holds the check off leaves a gate record; an unlock leaves an unlock record")
    func gateRecordWhenWatchingStops() {
        var h = Self.afterOwnerVerdict()
        var fired = 0.0
        while fired < 60, let delay = h.scheduledDelay {
            h.send(.timerFiredWithInput(secondsSinceInput: 0.5), after: delay)
            fired += delay
        }
        h.send(.screenLocked, after: 1)
        let g = h.records.first { $0.event == .gate }
        #expect(g?.gateSkipped == 2 && g?.sinceOwner == Int((fired + 1).rounded()) && g?.verdict == nil)
        h.send(.screenUnlocked, after: 5)
        #expect(h.records.map(\.event) == [.unlock])
        var plain = Self.afterOwnerVerdict()
        plain.send(.screenLocked, after: 5)
        #expect(plain.records.isEmpty)
    }
}
