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
}
