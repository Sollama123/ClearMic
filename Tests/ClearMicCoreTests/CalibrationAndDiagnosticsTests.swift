import Carbon.HIToolbox
import CDSP
import ClearMicCore
import Foundation
import XCTest

final class DiagnosticsAndHotKeyTests: XCTestCase {
    private let mic = AudioDeviceInfo(id: 1, uid: "BuiltInMic", name: "MacBook Air Microphone", transport: .builtIn,
                                      inputChannels: 1, outputChannels: 0, nominalSampleRate: 48000)
    private let output = AudioDeviceInfo(id: 5, uid: "BlackHole2ch_UID", name: "BlackHole 2ch", transport: .virtual,
                                         inputChannels: 2, outputChannels: 2, nominalSampleRate: 48000)
    private let usb = AudioDeviceInfo(id: 3, uid: "USB:1", name: "USB Mic", transport: .usb,
                                      inputChannels: 2, outputChannels: 0, nominalSampleRate: 44100)

    func testDiagnosticsReportContainsAllSectionsAndNoAudio() {
        var m = EngineMetrics()
        m.framesProcessed = 12345
        m.captureRate = 48000
        m.outputRate = 48000
        m.ringFillFrames = 1196
        m.ringTargetFrames = 1200
        m.processTimeAvgUs = 250
        m.processTimeMaxUs = 900
        m.lockFreeAtomics = true
        m.gateOpen = true
        m.underrunEvents = 0
        let report = DiagnosticsFormatter.report(
            appVersion: "0.3.0-beta.1", build: "1", osVersion: "13.6", architecture: "arm64",
            state: .running, microphone: mic, virtualOutput: output,
            config: ProcessingProfile.teaching.presetConfig, metrics: m,
            devices: [mic, output, usb], launchAtLogin: "Off", hotKey: "⌃⌥⌘M",
            recentLog: ["engine started", "profile changed to Teaching"])
        for section in ["ClearMic Diagnostics", "App: ClearMic 0.3.0-beta.1 (1)", "System: macOS 13.6 | arm64",
                        "State: Running", "Routing", "Processing", "Live counters", "Audio devices (3)", "Recent events"] {
            XCTAssertTrue(report.contains(section), "missing section: \(section)")
        }
        XCTAssertTrue(report.contains("Microphone: MacBook Air Microphone [Built-in] 48000 Hz 1 ch uid=BuiltInMic"))
        XCTAssertTrue(report.contains("Virtual output: BlackHole 2ch 48000 Hz 2 ch uid=BlackHole2ch_UID"))
        XCTAssertTrue(report.contains("Frames processed: 12345"))
        XCTAssertTrue(report.contains("Ring: 1196/1200 frames"))
        XCTAssertTrue(report.contains("- USB Mic | USB | in 2 out 0 | 44100 Hz"))
        XCTAssertTrue(report.contains("mic-capable"))
        XCTAssertTrue(report.contains("virtual-output"))
        XCTAssertTrue(report.contains("profile changed to Teaching"))
        XCTAssertTrue(report.contains("No audio content is included in this report."))
        XCTAssertFalse(report.contains("NaN"))
    }

    func testDiagnosticsReportHandlesMissingDevices() {
        let report = DiagnosticsFormatter.report(
            appVersion: "0.3.0-beta.1", build: "dev", osVersion: "13.6", architecture: "arm64",
            state: .missingVirtualMicrophone, microphone: mic, virtualOutput: nil,
            config: ProcessingProfile.balanced.presetConfig, metrics: EngineMetrics(),
            devices: [mic], launchAtLogin: "Needs approval in System Settings", hotKey: "⌃⌥⌘M")
        XCTAssertTrue(report.contains("Virtual output: none installed (ClearMic Virtual Mic / BlackHole 2ch not found)"))
        XCTAssertTrue(report.contains("State: Virtual microphone not installed"))
        XCTAssertTrue(report.contains("Audio devices (1)"))
        XCTAssertFalse(report.contains("Recent events"))
    }

    func testStateDescriptionsAreHumanReadable() {
        XCTAssertEqual(DiagnosticsFormatter.describe(.stopped), "Stopped")
        XCTAssertEqual(DiagnosticsFormatter.describe(.starting), "Starting")
        XCTAssertEqual(DiagnosticsFormatter.describe(.running), "Running")
        XCTAssertEqual(DiagnosticsFormatter.describe(.needsPermission), "Microphone permission required")
        XCTAssertEqual(DiagnosticsFormatter.describe(.waitingForDevice("gone")), "Waiting for microphone — gone")
        XCTAssertEqual(DiagnosticsFormatter.describe(.missingVirtualMicrophone), "Virtual microphone not installed")
        XCTAssertEqual(DiagnosticsFormatter.describe(.failed("boom")), "Failed — boom")
    }

    func testSystemInfoIsSane() {
        XCTAssertFalse(SystemInfo.architecture.isEmpty)
        XCTAssertFalse(SystemInfo.osVersion.isEmpty)
        XCTAssertFalse(SystemInfo.appVersion.isEmpty)
        XCTAssertFalse(SystemInfo.build.isEmpty)
    }

    func testDefaultHotKeyIsControlOptionCommandM() {
        let spec = HotKeySpec.defaultSpec
        XCTAssertEqual(spec.displayString, "⌃⌥⌘M")
        XCTAssertEqual(spec.keyCode, UInt32(kVK_ANSI_M))
        XCTAssertEqual(spec.modifiers & UInt32(controlKey), UInt32(controlKey))
        XCTAssertEqual(spec.modifiers & UInt32(optionKey), UInt32(optionKey))
        XCTAssertEqual(spec.modifiers & UInt32(cmdKey), UInt32(cmdKey))
        XCTAssertEqual(spec.modifiers & UInt32(shiftKey), 0)
    }

    func testHotKeyDisplayOrderIsControlOptionShiftCommand() {
        let all = HotKeySpec(keyCode: UInt32(kVK_ANSI_K),
                             modifiers: UInt32(controlKey | optionKey | shiftKey | cmdKey))
        XCTAssertEqual(all.displayString, "⌃⌥⇧⌘K")
        let plain = HotKeySpec(keyCode: UInt32(kVK_ANSI_Q), modifiers: 0)
        XCTAssertEqual(plain.displayString, "Q")
        XCTAssertEqual(HotKeySpec(keyCode: UInt32(kVK_Space), modifiers: UInt32(optionKey)).displayString, "⌥Space")
        XCTAssertEqual(HotKeySpec(keyCode: 42, modifiers: 0).displayString, "Key 42")
        XCTAssertEqual(HotKeySpec.keyName(for: UInt32(kVK_F14)), "F14")
    }

    func testHotKeyIdentitySignatureIsCLMC() {
        XCTAssertEqual(HotKeyIdentity.signature, 0x434C_4D43)
        XCTAssertEqual(String(bytes: [0x43, 0x4C, 0x4D, 0x43], encoding: .ascii), "CLMC")
        XCTAssertEqual(HotKeyIdentity.id, 1)
    }

    func testEveryProfileHasDistinctIdentityAndDisplayMetadata() {
        let ids = ProcessingProfile.allCases.map(\.rawValue)
        XCTAssertEqual(ids.sorted(), ids.sorted()) // ids come from CaseIterable, uniqueness asserted below
        for i in ids.indices { for j in ids.indices where j > i { XCTAssertNotEqual(ids[i], ids[j]) } }
        let names = ProcessingProfile.allCases.map(\.displayName)
        for i in names.indices { for j in names.indices where j > i { XCTAssertNotEqual(names[i], names[j]) } }
        for p in ProcessingProfile.allCases {
            XCTAssertNotNil(ProcessingProfile(rawValue: p.rawValue))
            XCTAssertFalse(p.detail.isEmpty)
            XCTAssertEqual(Int(p.cValue.rawValue), Int(p.cIndex))
            XCTAssertEqual(String(cString: cm_profile_identifier(p.cValue)), p.rawValue)
            XCTAssertEqual(String(cString: cm_profile_name(p.cValue)), p.displayName)
        }
        // Raw identifiers are stable (they are persisted in UserDefaults).
        XCTAssertEqual(ProcessingProfile.lowPower.rawValue, "low_power")
        let strengths = ProcessingProfile.allCases.map(\.defaultIsolationStrength)
        for i in strengths.indices {
            for j in strengths.indices where j > i {
                XCTAssertNotEqual(strengths[i], strengths[j], "profiles must not share an isolation strength")
            }
        }
    }
}
