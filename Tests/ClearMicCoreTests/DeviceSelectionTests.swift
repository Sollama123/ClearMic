import ClearMicCore
import CoreAudio
import Foundation
import XCTest

final class DeviceSelectionTests: XCTestCase {
    private func device(_ id: UInt32, _ uid: String, _ name: String, _ transport: TransportType,
                        input: Int = 1, output: Int = 0, rate: Double = 48000, alive: Bool = true) -> AudioDeviceInfo {
        AudioDeviceInfo(id: id, uid: uid, name: name, transport: transport,
                        inputChannels: input, outputChannels: output, nominalSampleRate: rate, isAlive: alive)
    }

    private func standardDevices() -> [AudioDeviceInfo] {
        [
            device(1, "BuiltInMicrophoneDevice", "MacBook Air Microphone", .builtIn),
            device(2, "AppleHDAEngineOutput:1B,0,1,2:0", "MacBook Air Speakers", .builtIn, input: 0, output: 2),
            device(3, "USB-Mic-BrandA:12345678", "USB Mic", .usb, rate: 44100),
            device(4, "USB-Mic-BrandA:87654321", "USB Mic", .usb), // same name, different UID
            device(5, "BlackHole2ch_UID", "BlackHole 2ch", .virtual, input: 2, output: 2),
            device(6, "Aggregate-1", "Multi-Output Device", .aggregate, input: 2, output: 2),
            device(7, "Old-Bluetooth", "AirPods", .bluetooth, input: 1, output: 2, alive: false),
        ]
    }

    func testResolveMicrophoneIsStrictlyByUIDAndNeverFallsBack() {
        let devices = standardDevices()
        XCTAssertEqual(DeviceSelection.resolveMicrophone(uid: "USB-Mic-BrandA:87654321", from: devices)?.id, 4)
        XCTAssertEqual(DeviceSelection.resolveMicrophone(uid: "USB-Mic-BrandA:12345678", from: devices)?.id, 3)
        // Same human-readable name, different UID: must never resolve to the other one.
        XCTAssertNil(DeviceSelection.resolveMicrophone(uid: "USB-Mic-BrandA:00000000", from: devices))
        XCTAssertNil(DeviceSelection.resolveMicrophone(uid: nil, from: devices))
        XCTAssertNil(DeviceSelection.resolveMicrophone(uid: "", from: devices))
    }

    func testVirtualAggregateAndDeadDevicesAreNotSelectableAsMicrophones() {
        let devices = standardDevices()
        XCTAssertNil(DeviceSelection.resolveMicrophone(uid: "BlackHole2ch_UID", from: devices), "routing from the virtual cable would loop")
        XCTAssertNil(DeviceSelection.resolveMicrophone(uid: "Aggregate-1", from: devices))
        XCTAssertNil(DeviceSelection.resolveMicrophone(uid: "Old-Bluetooth", from: devices), "dead devices must not resolve")
        XCTAssertFalse(devices[4].isSelectableAsMicrophone)
        XCTAssertFalse(devices[5].isSelectableAsMicrophone)
        XCTAssertFalse(devices[6].isSelectableAsMicrophone)
        XCTAssertTrue(devices[0].isSelectableAsMicrophone)
    }

    func testMicrophoneListIsBuiltInFirstThenAlphabeticalAndKeepsDuplicates() {
        let list = DeviceSelection.microphones(from: standardDevices())
        XCTAssertEqual(list.map(\.id), [1, 3, 4], "built-in first, then the two USB mics sorted by name, then UID")
        XCTAssertEqual(Set(list.map(\.uid)).count, 3, "two devices may share a name; UIDs stay distinct")
        XCTAssertFalse(list.contains { $0.id == 5 })
    }

    func testPreferredFirstRunMicrophonePrefersBuiltInThenSystemDefault() {
        XCTAssertEqual(DeviceSelection.preferredFirstRunMicrophone(from: standardDevices())?.id, 1)

        let noBuiltIn = [
            device(3, "usb-a", "USB A", .usb),
            device(4, "usb-b", "USB B", .usb),
            device(5, "BlackHole2ch_UID", "BlackHole 2ch", .virtual, input: 2, output: 2),
        ]
        XCTAssertEqual(DeviceSelection.preferredFirstRunMicrophone(from: noBuiltIn, defaultInputID: 4)?.id, 4)
        XCTAssertEqual(DeviceSelection.preferredFirstRunMicrophone(from: noBuiltIn, defaultInputID: 99)?.id, 3)
        XCTAssertNil(DeviceSelection.preferredFirstRunMicrophone(from: [noBuiltIn[2]]))
    }

    func testBlackHoleOutputDetection() {
        let devices = standardDevices()
        XCTAssertEqual(DeviceSelection.blackHoleOutput(from: devices)?.id, 5)
        XCTAssertEqual(DeviceSelection.blackHoleOutputs(from: devices).map(\.id), [5])
        XCTAssertTrue(devices[4].isSelectableAsVirtualOutput)
        XCTAssertFalse(devices[0].isSelectableAsVirtualOutput)

        // Name-only match (some installs expose a different UID form) still resolves.
        let namedOnly = [device(9, "SomeVendorUID", "BlackHole 2ch", .virtual, input: 2, output: 2)]
        XCTAssertEqual(DeviceSelection.blackHoleOutput(from: namedOnly)?.id, 9)

        // A BlackHole device with no output channels cannot be fed.
        let noOut = [device(9, "BlackHole2ch_UID", "BlackHole 2ch", .virtual, input: 2, output: 0)]
        XCTAssertNil(DeviceSelection.blackHoleOutput(from: noOut))

        // Not installed at all.
        XCTAssertNil(DeviceSelection.blackHoleOutput(from: Array(devices[0..<4])))
    }

    func testClearMicVirtualMicIsPreferredOverBlackHole() {
        let own = device(20, "ClearMicVirtualMic_UID", "ClearMic Virtual Mic", .virtual, input: 2, output: 2)
        let bh = device(5, "BlackHole2ch_UID", "BlackHole 2ch", .virtual, input: 2, output: 2)
        XCTAssertTrue(own.isClearMicVirtualMic)
        XCTAssertTrue(own.isSelectableAsVirtualOutput)
        XCTAssertFalse(own.isSelectableAsMicrophone, "ClearMic's own virtual driver must never be selectable as an input source (feedback loop)")
        XCTAssertEqual(DeviceSelection.virtualOutput(from: [bh, own])?.id, 20, "our own driver wins when both are installed")
        XCTAssertEqual(DeviceSelection.virtualOutput(from: [own])?.id, 20, "our own driver alone is enough")
        XCTAssertEqual(DeviceSelection.virtualOutput(from: [bh])?.id, 5, "BlackHole 2ch still works as a fallback")
        XCTAssertNil(DeviceSelection.virtualOutput(from: [device(1, "BuiltInMicrophoneDevice", "MacBook Air Microphone", .builtIn)]))
        XCTAssertEqual(DeviceSelection.virtualOutputs(from: [bh, own]).map(\.id), [5, 20], "both are listed as virtual outputs")
        XCTAssertEqual(DeviceSelection.blackHoleOutputs(from: [bh, own]).map(\.id), [5], "BlackHole helpers stay BlackHole-only")
        // Name-only recognition (a different UID in some future build) and missing output channels.
        let namedOnly = device(21, "SomeOtherUID", "ClearMic Virtual Mic", .virtual, input: 2, output: 2)
        XCTAssertTrue(namedOnly.isClearMicVirtualMic)
        XCTAssertEqual(DeviceSelection.virtualOutput(from: [namedOnly])?.id, 21)
        let noOut = device(22, "ClearMicVirtualMic_UID", "ClearMic Virtual Mic", .virtual, input: 2, output: 0)
        XCTAssertFalse(noOut.isSelectableAsVirtualOutput)
        XCTAssertNil(DeviceSelection.virtualOutput(from: [noOut]))
        let dead = device(23, "ClearMicVirtualMic_UID", "ClearMic Virtual Mic", .virtual, input: 2, output: 2, alive: false)
        XCTAssertNil(DeviceSelection.virtualOutput(from: [dead]))
    }

    func testBlackHoleVariantSelectionPrefers2chOverOtherVariants() {
        let variants = [
            device(10, "BlackHole16ch_UID", "BlackHole 16ch", .virtual, input: 16, output: 16),
            device(11, "BlackHole2ch_UID", "BlackHole 2ch", .virtual, input: 2, output: 2),
            device(12, "BlackHole64ch_UID", "BlackHole 64ch", .virtual, input: 64, output: 64),
        ]
        XCTAssertEqual(DeviceSelection.blackHoleOutput(from: variants)?.id, 11, "ClearMic targets the 2-channel device")
        XCTAssertEqual(DeviceSelection.virtualDevices(from: variants).count, 3)
    }

    func testTransportFourCCMapping() {
        XCTAssertEqual(TransportType(fourCC: kAudioDeviceTransportTypeBuiltIn), .builtIn)
        XCTAssertEqual(TransportType(fourCC: kAudioDeviceTransportTypeUSB), .usb)
        XCTAssertEqual(TransportType(fourCC: kAudioDeviceTransportTypeVirtual), .virtual)
        XCTAssertEqual(TransportType(fourCC: kAudioDeviceTransportTypeAggregate), .aggregate)
        XCTAssertEqual(TransportType(fourCC: 0x12345678), .unknown)
    }

    func testLiveEnumerationIsConsistentWithDeviceSelectionRules() {
        // Informational on machines without audio hardware: whatever Core Audio returns must
        // obey the invariants the selection logic relies on. No device is required to exist.
        let devices = AudioDeviceManager.enumerateDevices()
        XCTAssertEqual(Set(devices.map(\.id)).count, devices.count, "device IDs must be unique")
        for d in devices {
            XCTAssertFalse(d.uid.isEmpty, "\(d.name) has no UID")
            if d.isVirtual && d.isBlackHole2ch == false {
                XCTAssertFalse(d.isSelectableAsMicrophone, "virtual devices are never microphones")
            }
            if d.transport == .aggregate {
                XCTAssertFalse(d.isSelectableAsMicrophone)
            }
        }
    }
}
