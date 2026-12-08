import CryptoKit
import FaceLockCore
import Foundation
import Testing

/// Text a doc must contain, built from the constant or rule named in `source`.
struct DocClaim {
    let fragment: String
    let source: String

    init(_ fragment: String, from source: String) {
        self.fragment = fragment
        self.source = source
    }
}

/// 30 -> "30", 7.5 -> "7.5".
private func num(_ x: Double) -> String { x == x.rounded() ? String(Int(x)) : String(x) }

/// Scores and margins are quoted to two places: 0.44, 0.10.
private func score<T: BinaryFloatingPoint>(_ x: T) -> String { String(format: "%.2f", Double(x)) }

private func tenths(_ x: Double) -> String { String(format: "%.1f", x) }
private func percent(_ x: Double) -> String { "\(Int((x * 100).rounded()))%" }
private func milliseconds(_ x: TimeInterval) -> String { "\(Int((x * 1000).rounded())) ms" }
private func onOff(_ x: Bool) -> String { x ? "on" : "off" }

/// 2 -> "two", or "2nd" with `.ordinal`.
private func spelled(_ x: Int, _ style: NumberFormatter.Style = .spellOut) -> String {
    let f = NumberFormatter()
    f.numberStyle = style
    f.locale = Locale(identifier: "en_US")
    return f.string(from: x as NSNumber) ?? String(x)
}

private func times(_ x: Int) -> String { x == 1 ? "once" : x == 2 ? "twice" : "\(spelled(x)) times" }

private func tilde(_ url: URL) -> String {
    "~\(url.path.dropFirst(FileManager.default.homeDirectoryForCurrentUser.path.count))"
}

/// The docs quote each number where it is used, so a constant that changes fails here until the
/// sentence that states it changes too.
@Suite("Docs state what the code does")
struct DocsSyncTests {
    static let settings = WatcherSettings()
    static let countdownSeconds = TimeInterval(settings.countdownSeconds)
    static let presets = CadenceName.allCases.map { Cadence.named($0) }

    static func expect(_ doc: String, says claims: [DocClaim]) throws {
        let text = try String(contentsOf: RepoHygieneTests.root.appendingPathComponent(doc), encoding: .utf8)
        for c in claims {
            // A local Bool, or the failure prints the whole doc as the expression's value.
            let stated = text.contains(c.fragment)
            #expect(stated, "\(doc) should say \"\(c.fragment)\", which comes from \(c.source)")
        }
    }

    // MARK: numbers the code states through behaviour

    static func rechecks(_ c: Cadence) -> [String] {
        (1..<c.confirmChecks).map { "\(num(c.recheckDelay(misses: $0))) s" }
    }

    static func worstCase(_ c: Cadence) -> String {
        "\(Int(c.worstCaseGrace(countdownSeconds: countdownSeconds).rounded())) s"
    }

    /// When someone else keeps typing, the heartbeat takes the interval's place in the worst case.
    static func worstCaseWhileTyping(_ c: Cadence) -> String {
        let grace = c.worstCaseGrace(countdownSeconds: countdownSeconds) - c.interval + WatcherSettings.activeHeartbeat
        return "\(Int(grace.rounded())) s"
    }

    static var cameraRetries: String {
        var delays: [Double] = []
        while Cadence.cameraRetryDelay(failures: delays.count + 1) < Cadence.cameraRetryCap {
            delays.append(Cadence.cameraRetryDelay(failures: delays.count + 1))
        }
        let later = delays.dropFirst().map { num($0) }.joined(separator: ", ")
        return "retried after \(num(delays[0])) s, then \(later) and every \(num(Cadence.cameraRetryCap)) s"
    }

    /// The menu's status line for a watcher changed as given, cut to its first sentences.
    static func menu(sentences: Int = 1, _ change: (inout WatcherState) -> Void) -> String {
        var s = WatcherState()
        change(&s)
        return s.status(now: t0).text.components(separatedBy: ". ").prefix(sentences).joined(separator: ". ")
    }

    static var cameraNotResponding: String {
        let limit = WatcherState.cameraFailureLimit
        return "\(spelled(limit)) in a row the menu says \"\(menu { $0.cameraFailures = limit })\""
    }

    /// The fewest stranger frames that make a window "stranger".
    static var strangerFrames: Int {
        let stranger = FrameObservation(faces: [observation(score: MatchScore(union: 0.1, anchor: 0.1))])
        var window = WindowAccumulator(policy: .regular, thresholds: Thresholds(accept: 0.5))
        for count in 1...10 {
            window = window.adding(stranger)
            if window.verdict == .stranger { return count }
        }
        return 0
    }

    /// Checks in a row with a second face before "Someone else is in view".
    static var secondFaceChecks: Int {
        var h = Harness()
        h.send(.start)
        for count in 1...10 {
            h.finish(summary(.owner, secondFace: true))
            if h.has(.notify(.someoneElseInView)) { return count }
            h.send(.timerFired, after: h.scheduledDelay ?? 0)
        }
        return 0
    }

    /// Whether the retry after a camera failure in Watching also waits while someone types.
    static var cameraRetryWaitsForTyping: Bool {
        var h = Harness()
        h.send(.start)
        h.finish(summary(.owner))
        h.send(.timerFired, after: h.scheduledDelay ?? 0)
        h.finish(summary(.cameraFailed))
        h.send(.timerFiredWithInput(secondsSinceInput: 0), after: h.scheduledDelay ?? 0)
        return h.startedKind == nil
    }

    static let countdownStopWording: [StopRule: String] = [
        .owner: "Another face does not stop the countdown",
        .anyFace: "Any other face also stops it",
    ]

    /// A saved enrollment's file mode and the size of the key it is sealed with.
    static func savedEnrollment() throws -> (mode: String, keyBits: Int) {
        let keys = InMemoryKeyStore()
        let store = EnrollmentStore(url: try scratchDirectory().appendingPathComponent("enrollment.v2"), keys: keys)
        try store.save(samplePayload())
        let mode = try #require(FileManager.default.attributesOfItem(atPath: store.url.path)[.posixPermissions] as? NSNumber)
        let key = try #require(try keys.loadKey())
        return ("0\(String(mode.intValue, radix: 8))", key.bitCount)
    }

    static func forbiddenExtensions() throws -> String {
        let url = RepoHygieneTests.root.appendingPathComponent("scripts/check-no-biometrics.sh")
        let script = try String(contentsOf: url, encoding: .utf8)
        let start = try #require(script.range(of: "forbidden='\\.("), "check-no-biometrics.sh has no forbidden='\\.(...) list")
        let end = try #require(script[start.upperBound...].firstIndex(of: ")"))
        return script[start.upperBound..<end].split(separator: "|").map { "`.\($0)`" }.joined(separator: ", ")
    }

    // MARK: README.md

    @Test("README.md: how it works")
    func readmeHowItWorks() throws {
        let s = Self.settings, balanced = Cadence.balanced
        let grace = num(WatcherSettings.activeInputGrace), floor = num(WatcherSettings.activeRecheckFloor)
        let heartbeat = num(WatcherSettings.activeHeartbeat / 60)
        let typing = Self.worstCaseWhileTyping(balanced), usual = Self.worstCase(balanced)
        let rows = Self.presets.map { c -> DocClaim in
            let name = c.name == s.cadence ? "\(c.name.title) (default)" : c.name.title
            let rechecks = Self.rechecks(c).joined(separator: ", then ")
            return DocClaim("| \(name) | \(num(c.interval)) s | \(rechecks) | \(Self.worstCase(c)) |",
                            from: "Cadence.\(c.name.rawValue) and WatcherSettings().cadence")
        }
        let claims = [
            DocClaim("every \(num(Cadence.named(s.cadence).interval)) seconds", from: "the default cadence's interval"),
            DocClaim("it looks again \(times(balanced.confirmChecks - 1)) with the camera off in between",
                     from: "Cadence.balanced.confirmChecks"),
            DocClaim("then puts up a \(s.countdownSeconds) second countdown", from: "WatcherSettings().countdownSeconds"),
            DocClaim("and a \(s.countdownSeconds) s countdown", from: "WatcherSettings().countdownSeconds"),
            DocClaim("less than \(grace) s after your last key press or mouse move", from: "WatcherSettings.activeInputGrace"),
            DocClaim("until input has been quiet for \(grace) s", from: "WatcherSettings.activeInputGrace"),
            DocClaim("once \(heartbeat) minutes have passed", from: "WatcherSettings.activeHeartbeat"),
            DocClaim("up to \(heartbeat) minutes after FaceLock last saw you", from: "WatcherSettings.activeHeartbeat"),
            DocClaim("about \(typing) to a lock on Balanced instead of \(usual)",
                     from: "Cadence.balanced.worstCaseGrace with WatcherSettings.activeHeartbeat in place of the interval"),
            DocClaim("into \(embeddingSize) numbers", from: "embeddingSize"),
            DocClaim("in \(Self.strangerFrames) frames of one check", from: "WindowAccumulator.verdict's stranger rule"),
            DocClaim("after \(Self.cameraNotResponding)", from: "WatcherState.cameraFailureLimit and WatcherState.status(now:)"),
            DocClaim("every \(floor) to \(grace) s while a check is being skipped",
                     from: "WatcherSettings.activeRecheckFloor and activeInputGrace"),
        ]
        try Self.expect("README.md", says: rows + claims)
    }

    @Test("README.md: setup, privacy, settings and limits")
    func readmeTheRest() throws {
        let looks = spelled(EnrollmentTarget.allCases.count).capitalized
        let views = spelled(EnrollmentSession.framesPerTarget), spacing = milliseconds(EnrollmentSession.minSpacing)
        let megabytes = TelemetryLog.maxBytes / (1024 * 1024), days = num(TelemetryLog.keepDays)
        let choices = WatcherSettings.countdownChoices.map { String($0) }
        let lengths = "\(choices.dropLast().joined(separator: ", ")) or \(choices.last ?? "")"
        let modes = StillFaceMode.allCases.map { $0.rawValue.capitalized }.joined(separator: ", ")
        let saved = try Self.savedEnrollment()
        try Self.expect("README.md", says: [
            DocClaim("\(looks) looks", from: "EnrollmentTarget.allCases"),
            DocClaim("A look fills after \(views) clear views at least \(spacing) apart",
                     from: "EnrollmentSession.framesPerTarget and minSpacing"),
            DocClaim("A second person looks at the camera for \(num(SomeoneElseCheck.seconds)) s", from: "SomeoneElseCheck.seconds"),
            DocClaim("\(num(TeachSession.lightSeconds)) seconds in different light", from: "TeachSession.lightSeconds"),
            DocClaim("`\(tilde(EnrollmentStore.defaultURL))`", from: "EnrollmentStore.defaultURL"),
            DocClaim("lists of \(embeddingSize) numbers", from: "embeddingSize"),
            DocClaim("File mode \(saved.mode)", from: "the mode EnrollmentStore.save(_:) writes"),
            DocClaim("`\(tilde(TelemetryLog.defaultURL))`", from: "TelemetryLog.defaultURL"),
            DocClaim("Rotated at \(megabytes) MB; no line is kept longer than \(days) days", from: "TelemetryLog.maxBytes and keepDays"),
            DocClaim("countdown length (\(lengths) s)", from: "WatcherSettings.countdownChoices"),
            DocClaim("the still-face check (\(modes))", from: "StillFaceMode.allCases"),
            DocClaim("it ships in \(Self.settings.stillFace.rawValue) mode", from: "WatcherSettings().stillFace"),
        ])
    }

    // MARK: docs/how-it-decides.md

    @Test("docs/how-it-decides.md: one check, and when the camera fails")
    func howItDecidesChecks() throws {
        let check = WindowPolicy.regular, recheck = WindowPolicy.recheck
        let frames = check.maxFrames.map { String($0) } ?? "any number of"
        try Self.expect("docs/how-it-decides.md", says: [
            DocClaim("(mean luma at least \(num(check.minSettledLuma)))", from: "WindowPolicy.minSettledLuma"),
            DocClaim("for at most \(num(check.settleCap)) s after the first frame arrives", from: "WindowPolicy.settleCap"),
            DocClaim("no closer than \(milliseconds(check.minFrameSpacing)) apart", from: "WindowPolicy.minFrameSpacing"),
            DocClaim("after \(tenths(check.duration)) s of settled frames or \(frames) processed frames",
                     from: "WindowPolicy.regular"),
            DocClaim("(\(tenths(recheck.duration)) s for a recheck)", from: "WindowPolicy.recheck"),
            DocClaim("the windows end after \(frames) frames", from: "WindowPolicy.regular.maxFrames"),
            DocClaim("sends no frame within \(num(WindowPolicy.openTimeout)) s", from: "WindowPolicy.openTimeout"),
            DocClaim("logged as `\(WindowVerdict.cameraFailed.rawValue)`", from: "WindowVerdict.cameraFailed"),
            DocClaim(Self.cameraRetries, from: "Cadence.cameraRetryDelay(failures:)"),
            DocClaim(Self.cameraNotResponding, from: "WatcherState.cameraFailureLimit and WatcherState.status(now:)"),
        ])
    }

    @Test("docs/how-it-decides.md: verdicts")
    func howItDecidesVerdicts() throws {
        let flags = QualityFlags.named.map { $0.1.replacingOccurrences(of: "_", with: " ") }.joined(separator: ", ")
        let strangers = Self.strangerFrames
        try Self.expect("docs/how-it-decides.md", says: [
            DocClaim("score at most S = \(score(ModelCalibration.strangerScore))", from: "ModelCalibration.strangerScore"),
            DocClaim("mean cosine of the \(Scorer.k) closest stored looks", from: "Scorer.k"),
            DocClaim("(\(flags))", from: "QualityFlags.named"),
            DocClaim("at least \(strangers) of its frames are stranger frames", from: "WindowAccumulator.verdict's stranger rule"),
            DocClaim("\(strangers)+ stranger frames", from: "WindowAccumulator.verdict's stranger rule"),
        ])
    }

    @Test("docs/how-it-decides.md: from missing to locked, and pauses")
    func howItDecidesCadence() throws {
        let s = Self.settings, balanced = Cadence.balanced
        let countdown = WindowPolicy.countdown(seconds: Self.countdownSeconds)
        let grace = num(WatcherSettings.activeInputGrace), floor = num(WatcherSettings.activeRecheckFloor)
        let heartbeat = num(WatcherSettings.activeHeartbeat / 60)
        let typing = Self.worstCaseWhileTyping(balanced), usual = Self.worstCase(balanced)
        let stopWording = Self.countdownStopWording[countdown.stopRule] ?? "a countdown paragraph for stop rule \(countdown.stopRule.rawValue)"
        let cameraRetry = Self.cameraRetryWaitsForTyping ? "the retry after a camera failure there included"
            : "the retry after a camera failure always runs"
        let lockFailed = Self.menu(sentences: 2) {
            $0.phase = .looking
            $0.lockFailed = true
        }
        let rows = Self.presets.map { c -> DocClaim in
            let rechecks = Self.rechecks(c).joined(separator: ", ")
            let row = "| \(c.name.title) | \(num(c.interval)) s | \(rechecks) | \(num(c.strangerInterval)) s | \(c.confirmChecks) | \(Self.worstCase(c)) |"
            return DocClaim(row, from: "Cadence.\(c.name.rawValue)")
        }
        let claims = [
            DocClaim("and a \(s.countdownSeconds) s countdown", from: "WatcherSettings().countdownSeconds"),
            DocClaim("was under \(grace) s ago", from: "WatcherSettings.activeInputGrace"),
            DocClaim("until input has been quiet for \(grace) s", from: "WatcherSettings.activeInputGrace"),
            DocClaim("once \(heartbeat) minutes have passed", from: "WatcherSettings.activeHeartbeat"),
            DocClaim("as late as \(heartbeat) minutes after FaceLock last saw you", from: "WatcherSettings.activeHeartbeat"),
            DocClaim("about \(typing) on Balanced instead of \(usual)",
                     from: "Cadence.balanced.worstCaseGrace with WatcherSettings.activeHeartbeat in place of the interval"),
            DocClaim("\"Skip routine checks while typing\" in Settings > General, \(onOff(s.idleGated)) by default",
                     from: "WatcherSettings().idleGated"),
            DocClaim(cameraRetry, from: "the watcher's idle gate on a camera retry while Watching"),
            DocClaim("at about \(num(1 / countdown.minFrameSpacing)) frames a second",
                     from: "WindowPolicy.countdown(seconds:).minFrameSpacing"),
            DocClaim(stopWording, from: "WindowPolicy.countdown(seconds:).stopRule"),
            DocClaim("every \(floor) to \(grace) s while a routine check is being skipped",
                     from: "WatcherSettings.activeRecheckFloor and activeInputGrace"),
            DocClaim("(the next \(Pause.morningHour):00 AM)", from: "Pause.morningHour"),
            DocClaim("the menu says \"\(lockFailed)\"", from: "WatcherState.status(now:) after a failed lock"),
        ]
        try Self.expect("docs/how-it-decides.md", says: rows + claims)
    }

    @Test("docs/how-it-decides.md: thresholds and learning")
    func howItDecidesThresholds() throws {
        let percentile = spelled(Int((Calibrator.ownerLowQuantile * 100).rounded()), .ordinal)
        let other = score(Calibrator.someoneElseMargin)
        let learning = AdaptationPolicy.standard
        try Self.expect("docs/how-it-decides.md", says: [
            DocClaim("F, the floor (\(score(ModelCalibration.floor)))", from: "ModelCalibration.floor"),
            DocClaim("plus \(score(ModelCalibration.floorMargin)), rounded up", from: "ModelCalibration.floorMargin"),
            DocClaim("within \(num(Calibrator.blockOutSeconds)) s of it", from: "Calibrator.blockOutSeconds"),
            DocClaim("T is the \(percentile) percentile of those scores minus \(score(Calibrator.ownerMargin))",
                     from: "Calibrator.ownerLowQuantile and ownerMargin"),
            DocClaim("kept between F and C = \(score(ModelCalibration.ceiling))", from: "ModelCalibration.ceiling"),
            DocClaim("A second person in front of the camera for \(num(SomeoneElseCheck.seconds)) s", from: "SomeoneElseCheck.seconds"),
            DocClaim("comes within \(other) of T, T rises to that score plus \(other)", from: "Calibrator.someoneElseMargin"),
            DocClaim("a separate pool of at most \(learning.maxTemplates), each kept \(num(learning.maxAge / 86_400)) days",
                     from: "AdaptationPolicy.maxTemplates and maxAge"),
            DocClaim("(cosine below \(score(learning.noveltyCeiling)))", from: "AdaptationPolicy.noveltyCeiling"),
            DocClaim("in the last \(num(learning.inputWithin)) s", from: "AdaptationPolicy.inputWithin"),
            DocClaim("in the last \(num(learning.minInterval / 60)) minutes or \(learning.maxPerDay) in the last day",
                     from: "AdaptationPolicy.minInterval and maxPerDay"),
        ])
    }

    @Test("docs/how-it-decides.md: a second face, photos and video")
    func howItDecidesExtraChecks() throws {
        let s = Self.settings
        let eyes = num(VerdictRules.secondFaceMinInterOcular)
        let minutes = num(StillFaceDetector.minSpan / 60), motion = num(StillFaceDetector.maxRMSMotion)
        let turn = num(HeadTurnChallenge.requiredRange), within = num(WindowPolicy.challenge.duration)
        try Self.expect("docs/how-it-decides.md", says: [
            DocClaim("(eyes at least \(eyes) px apart) appear in \(Self.secondFaceChecks) checks in a row",
                     from: "VerdictRules.secondFaceMinInterOcular and the watcher's second-face count"),
            DocClaim("the menu bar says \"\(Self.menu { $0.someoneElseInView = true })\"",
                     from: "WatcherState.status(now:) with someone else in view"),
            DocClaim("\"Lock when someone else is looking\" is \(onOff(s.lockWhenSomeoneElseLooks)) by default",
                     from: "WatcherSettings().lockWhenSomeoneElseLooks"),
            DocClaim("flags \(StillFaceDetector.minChecks) present checks over at least \(minutes) minutes",
                     from: "StillFaceDetector.minChecks and minSpan"),
            DocClaim("move less than \(motion) px RMS", from: "StillFaceDetector.maxRMSMotion"),
            DocClaim("size changes less than \(percent(StillFaceDetector.maxScaleChange))", from: "StillFaceDetector.maxScaleChange"),
            DocClaim("It ships in \(s.stillFace.rawValue) mode", from: "WatcherSettings().stillFace"),
            DocClaim("must change by \(turn) within \(within) s", from: "HeadTurnChallenge.requiredRange and WindowPolicy.challenge"),
        ])
    }

    // MARK: the other docs

    @Test("docs/privacy.md")
    func privacy() throws {
        let megabytes = TelemetryLog.maxBytes / (1024 * 1024), days = num(TelemetryLog.keepDays)
        let extensions = try Self.forbiddenExtensions(), saved = try Self.savedEnrollment()
        try Self.expect("docs/privacy.md", says: [
            DocClaim("`\(tilde(EnrollmentStore.defaultURL))`", from: "EnrollmentStore.defaultURL"),
            DocClaim("`\(tilde(TelemetryLog.defaultURL))`", from: "TelemetryLog.defaultURL"),
            DocClaim("\(embeddingSize) numbers each", from: "embeddingSize"),
            DocClaim("with a \(saved.keyBits)-bit key", from: "the key EnrollmentStore.save(_:) creates"),
            DocClaim("file mode \(saved.mode); excluded from Time Machine", from: "the mode EnrollmentStore.save(_:) writes"),
            DocClaim("rotated at \(megabytes) MB; no record kept longer than \(days) days", from: "TelemetryLog.maxBytes and keepDays"),
            DocClaim(extensions, from: "the forbidden list in scripts/check-no-biometrics.sh"),
        ])
    }

    @Test("ROADMAP.md")
    func roadmap() throws {
        let q = QualityThresholds.standard
        let gate = "eyes \(num(q.minInterOcular)) px apart, \(num(q.maxRollDegrees))° roll, \(num(q.maxYawProxy)) yaw, luma \(num(q.minFaceLuma))"
        try Self.expect("ROADMAP.md", says: [
            DocClaim("S = \(score(ModelCalibration.strangerScore))", from: "ModelCalibration.strangerScore"),
            DocClaim("the quality gate (\(gate), \(percent(q.sharpnessFraction)) of the enrollment's sharpness)",
                     from: "QualityThresholds()"),
            DocClaim("It ships in \(Self.settings.stillFace.rawValue.capitalized) mode", from: "WatcherSettings().stillFace"),
        ])
    }

    @Test("docs/benchmarks.md")
    func benchmarks() throws {
        try Self.expect("docs/benchmarks.md", says: [
            DocClaim("Score = mean of the \(Scorer.k) closest templates", from: "Scorer.k"),
            DocClaim("+ \(score(ModelCalibration.floorMargin))) = **\(score(ModelCalibration.floor))**",
                     from: "ModelCalibration.floorMargin and floor"),
            DocClaim("S = \(score(ModelCalibration.strangerScore))", from: "ModelCalibration.strangerScore"),
        ])
    }

    @Test("someone who keeps typing puts the routine check off until the heartbeat, and no longer")
    func typingDefersToTheHeartbeat() {
        var h = Harness()
        h.send(.start)
        h.finish(summary(.owner))
        let seen = h.now
        for _ in 0..<1000 where h.startedKind == nil {
            h.send(.timerFiredWithInput(secondsSinceInput: 0), after: h.scheduledDelay ?? 0)
        }
        let waited = h.now.timeIntervalSince(seen)
        #expect(h.startedKind == .regular)
        #expect(waited >= WatcherSettings.activeHeartbeat)
        #expect(waited <= WatcherSettings.activeHeartbeat + WatcherSettings.activeRecheckFloor)
    }
}
