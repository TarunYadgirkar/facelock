import FaceLockCore
import Foundation
import Testing

@Suite("Documented invariants")
struct DocInvariantTests {
    @Test("ModelCalibration floor matches committed LFW stranger max formula and ordering")
    func calibrationFloorFormula() {
        #expect(ModelCalibration.floor == ModelCalibration.floor(fromStrangerMax: 0.3330))
        #expect(ModelCalibration.strangerScore < ModelCalibration.floor)
        #expect(ModelCalibration.floor < ModelCalibration.ceiling)
    }

    @Test("Cadence presets stay strictly ordered from strict to relaxed")
    func cadenceOrdering() {
        let s = Cadence.strict.worstCaseGrace(countdownSeconds: 10)
        let b = Cadence.balanced.worstCaseGrace(countdownSeconds: 10)
        let r = Cadence.relaxed.worstCaseGrace(countdownSeconds: 10)
        #expect(s < b && b < r)
    }

    @Test("EnrollmentStore excludes saved enrollment from Time Machine backups")
    func enrollmentExcludedFromBackup() throws {
        let dir = try scratchDirectory()
        let store = EnrollmentStore(url: dir.appendingPathComponent("enrollment.v2"), keys: InMemoryKeyStore())
        try store.save(samplePayload())
        let values = try store.url.resourceValues(forKeys: [.isExcludedFromBackupKey])
        #expect(values.isExcludedFromBackup == true)
    }

    @Test("legacy WatcherSettings JSON without idleGated decodes with idleGated enabled")
    func legacyWatcherSettingsDecoding() throws {
        let json = Data(#"{"cadence":"balanced","countdownSeconds":10,"slowerOnBattery":false,"lockWhenSomeoneElseLooks":false,"stillFace":"observe","sound":false,"notify":true,"adaptation":true}"#.utf8)
        let decoded = try JSONDecoder().decode(WatcherSettings.self, from: json)
        #expect(decoded.idleGated == true)
    }

    /// The log's contents are a privacy statement (Settings > Privacy, `PrivacyCopy.checkLog`). A
    /// new field fails here until it is added to this list and the wording still covers it.
    @Test("the check log holds exactly the documented fields: no image, template, embedding or input event")
    func checkLogFields() throws {
        var r = CheckRecord.check(summary(.owner), kind: .regular, at: t0)
        r.set(Thresholds(accept: 0.54))
        var start = CheckStart()
        (start.idle, start.sinceOwner, start.gateSkipped, start.heartbeat) = (3, 300, 10, true)
        r.set(start)
        (r.version, r.build, r.camera, r.format) = ("2.0.0", "3", "built-in", "medium/1280x720")
        (r.cancel, r.outcome, r.note, r.failedFrames, r.frameSize) = (.owner, .locked, "n", 1, "640x480")
        let keys = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(r)) as? [String: Any]).keys
        #expect(Set(keys) == [
            "at", "event", "kind", "onTime", "firstFrame", "settled", "frames", "faceCount", "bestScore", "anchorScore",
            "quality", "verdict", "cancel", "outcome", "note", "frameSize", "failedFrames",
            "version", "build", "threshold", "floor", "strangerScore", "idle", "sinceOwner", "gateSkipped", "heartbeat",
            "camera", "format",
        ])
        let fields = Mirror(reflecting: r).children.count
        #expect(fields == keys.count, "a CheckRecord field is missing from this test")
    }
}
