import ClearMicCore
import Foundation
import XCTest

@MainActor
final class AppSettingsTests: XCTestCase {
    private var suiteName = ""
    private var defaults: UserDefaults!

    override func setUp() async throws {
        suiteName = "clearmic.tests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)!
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
    }

    func testFreshDefaultsComeFromTheBalancedPreset() {
        let s = AppSettings(defaults: defaults)
        let preset = ProcessingProfile.balanced.presetConfig
        XCTAssertEqual(s.profile, .balanced)
        XCTAssertEqual(s.isolationStrength, Double(preset.isolationStrength), accuracy: 1e-9)
        XCTAssertEqual(s.levelerEnabled, preset.levelerEnabled)
        XCTAssertEqual(s.transientSuppressionEnabled, preset.transientEnabled)
        XCTAssertEqual(s.lowPowerMode, preset.lowPower)
        XCTAssertEqual(s.outputGainDb, 0, accuracy: 1e-9)
        XCTAssertFalse(s.bypass)
        XCTAssertFalse(s.muted)
        XCTAssertTrue(s.hotkeyEnabled)
        XCTAssertFalse(s.isolationCustomized)
        XCTAssertNil(s.microphoneUID)
        XCTAssertEqual(s.testRecordingSeconds, 8)
    }

    func testLowPowerProfileMigratesToBalancedPlusBatterySwitch() {
        defaults.set("low_power", forKey: AppSettings.Key.profile)
        defaults.set(0.5, forKey: AppSettings.Key.isolationStrength)
        let s = AppSettings(defaults: defaults)
        XCTAssertEqual(s.profile, .balanced)
        XCTAssertTrue(s.lowPowerMode)
        XCTAssertFalse(s.levelerEnabled)
        XCTAssertEqual(s.isolationStrength, 0.5, "saved values are kept")
        XCTAssertTrue(AppSettings(defaults: defaults).lowPowerMode)
    }

    func testEverySettingPersistsAcrossInstances() {
        let s = AppSettings(defaults: defaults)
        s.microphoneUID = "BuiltInMic-uid"
        s.selectProfile(.teaching)
        s.levelerEnabled = false
        s.transientSuppressionEnabled = false
        s.lowPowerMode = true
        s.outputGainDb = 4.5
        s.bypass = true
        s.muted = true
        s.hotkeyEnabled = false
        s.testRecordingSeconds = 12
        s.setIsolationStrength(0.5)

        let r = AppSettings(defaults: defaults)
        XCTAssertEqual(r.microphoneUID, "BuiltInMic-uid")
        XCTAssertEqual(r.profile, .teaching)
        XCTAssertEqual(r.isolationStrength, 0.5, accuracy: 1e-9)
        XCTAssertTrue(r.isolationCustomized)
        XCTAssertFalse(r.levelerEnabled)
        XCTAssertFalse(r.transientSuppressionEnabled)
        XCTAssertTrue(r.lowPowerMode)
        XCTAssertEqual(r.outputGainDb, 4.5, accuracy: 1e-9)
        XCTAssertFalse(r.bypass, "bypass must not survive a relaunch")
        XCTAssertFalse(r.hotkeyEnabled)
        XCTAssertEqual(r.testRecordingSeconds, 12)
        // Mute is a live control, not a preference: it must never come back after a relaunch.
        XCTAssertFalse(r.muted, "mute must not survive a relaunch")
    }

    func testMuteNeverSurvivesRelaunch() {
        let s = AppSettings(defaults: defaults)
        s.muted = true
        XCTAssertTrue(s.effectiveConfig.muted)
        defaults.set(true, forKey: AppSettings.Key.muted) // value left behind by an older build
        let r = AppSettings(defaults: defaults)
        XCTAssertFalse(r.muted)
        XCTAssertFalse(r.effectiveConfig.muted)
        XCTAssertNil(defaults.object(forKey: AppSettings.Key.muted), "stale persisted mute must be cleaned up")
    }

    func testClearingMicrophoneUIDRemovesItFromDefaults() {
        let s = AppSettings(defaults: defaults)
        s.microphoneUID = "abc"
        XCTAssertEqual(defaults.string(forKey: AppSettings.Key.microphoneUID), "abc")
        s.microphoneUID = nil
        XCTAssertNil(defaults.string(forKey: AppSettings.Key.microphoneUID))
    }

    func testSelectProfileAppliesPresetDefaultsAndClearsCustomization() {
        let s = AppSettings(defaults: defaults)
        s.setIsolationStrength(0.33)
        XCTAssertTrue(s.isolationCustomized)
        s.selectProfile(.lowPower)
        let p = ProcessingProfile.lowPower.presetConfig
        XCTAssertEqual(s.profile, .lowPower)
        XCTAssertEqual(s.isolationStrength, Double(p.isolationStrength), accuracy: 1e-9)
        XCTAssertFalse(s.lowPowerMode, "the battery switch is independent of the strength")
        XCTAssertEqual(s.levelerEnabled, p.levelerEnabled)
        XCTAssertEqual(s.transientSuppressionEnabled, p.transientEnabled)
        XCTAssertFalse(s.isolationCustomized)

        // Selecting the profile that is already active changes nothing.
        s.setIsolationStrength(0.42)
        s.selectProfile(.lowPower)
        XCTAssertEqual(s.isolationStrength, 0.42, accuracy: 1e-9)
        XCTAssertTrue(s.isolationCustomized)
    }

    func testIsolationStrengthClampsAndTracksCustomization() {
        let s = AppSettings(defaults: defaults)
        s.setIsolationStrength(5)
        XCTAssertEqual(s.isolationStrength, 1.0, accuracy: 1e-9)
        XCTAssertTrue(s.isolationCustomized)
        s.setIsolationStrength(-2)
        XCTAssertEqual(s.isolationStrength, 0.0, accuracy: 1e-9)
        s.setIsolationStrength(ProcessingProfile.balanced.defaultIsolationStrength)
        XCTAssertFalse(s.isolationCustomized)
    }

    func testResetProfileDefaultsRestoresThePresetAndClearsGain() {
        let s = AppSettings(defaults: defaults)
        s.selectProfile(.maximum)
        s.setIsolationStrength(0.1)
        s.levelerEnabled = false
        s.outputGainDb = 9
        s.resetProfileDefaults()
        let p = ProcessingProfile.maximum.presetConfig
        XCTAssertEqual(s.isolationStrength, Double(p.isolationStrength), accuracy: 1e-9)
        XCTAssertEqual(s.levelerEnabled, p.levelerEnabled)
        XCTAssertEqual(s.transientSuppressionEnabled, p.transientEnabled)
        XCTAssertEqual(s.outputGainDb, 0, accuracy: 1e-9)
        XCTAssertFalse(s.isolationCustomized)
    }

    func testUnknownSavedProfileFallsBackToBalanced() {
        defaults.set("does-not-exist", forKey: AppSettings.Key.profile)
        let s = AppSettings(defaults: defaults)
        XCTAssertEqual(s.profile, .balanced)
    }

    func testTestRecordingLengthIsClampedOnLoad() {
        defaults.set(1, forKey: AppSettings.Key.testRecordingSeconds)
        XCTAssertEqual(AppSettings(defaults: defaults).testRecordingSeconds, 3)
        defaults.set(500, forKey: AppSettings.Key.testRecordingSeconds)
        XCTAssertEqual(AppSettings(defaults: defaults).testRecordingSeconds, 20)
    }

    func testEffectiveConfigReflectsSettingsAndStaysInsideClamp() {
        let s = AppSettings(defaults: defaults)
        s.setIsolationStrength(0.7)
        s.outputGainDb = 60 // out of range on purpose
        s.bypass = true
        let c = s.effectiveConfig
        XCTAssertEqual(c.isolationStrength, 0.7, accuracy: 1e-6)
        XCTAssertEqual(c.outputGainDb, 24, accuracy: 1e-6, "output gain must be clamped to ±24 dB")
        XCTAssertTrue(c.bypass)
        XCTAssertEqual(c.gateThreshold, ProcessingProfile.balanced.presetConfig.gateThreshold, accuracy: 1e-6)

        s.bypass = false
        s.outputGainDb = -100
        XCTAssertEqual(s.effectiveConfig.outputGainDb, -24, accuracy: 1e-6)
        s.outputGainDb = 3
        XCTAssertEqual(s.effectiveConfig.outputGainDb, 3, accuracy: 1e-6)
        XCTAssertEqual(s.effectiveConfig.transientDepthDb, ProcessingProfile.balanced.presetConfig.transientDepthDb, accuracy: 1e-6)
    }

    func testOnChangeFiresForEveryPersistedEdit() {
        let s = AppSettings(defaults: defaults)
        var count = 0
        s.onChange = { count += 1 }
        s.muted = true
        s.selectProfile(.natural)
        s.setIsolationStrength(0.2)
        s.outputGainDb = 1
        XCTAssertGreaterThanOrEqual(count, 4, "each persisted edit must notify the engine controller")
    }
}
