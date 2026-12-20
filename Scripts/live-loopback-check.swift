// Live check for ClearMic Virtual Mic through the real coreaudiod + Core Audio HAL.
// Needs the driver installed (Scripts/install-driver.sh, or the app's Install Virtual Microphone…
// button) and ClearMic.app NOT running (it keeps writing to the device's output stream).
//
//   swift Scripts/live-loopback-check.swift
//
// Plays 2 s of a 1 kHz stereo sine (amplitude 0.25) into ClearMic Virtual Mic's output stream with
// AVAudioEngine and records that same device's input stream. Expects: silence before the tone,
// peak 0.250, RMS ≈ 0.18 while the tone plays. Exit 0 = LOOPBACK OK.

import AVFoundation
import CoreAudio
import Foundation

func deviceID(named name: String) -> AudioDeviceID? {
    var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices,
                                          mScope: kAudioObjectPropertyScopeGlobal,
                                          mElement: kAudioObjectPropertyElementMain)
    var size: UInt32 = 0
    AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size)
    let n = Int(size) / MemoryLayout<AudioDeviceID>.size
    var ids = [AudioDeviceID](repeating: 0, count: n)
    AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &ids)
    for id in ids {
        var a = AudioObjectPropertyAddress(mSelector: kAudioObjectPropertyName,
                                           mScope: kAudioObjectPropertyScopeGlobal,
                                           mElement: kAudioObjectPropertyElementMain)
        var cf: Unmanaged<CFString>?
        var s = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        AudioObjectGetPropertyData(id, &a, 0, nil, &s, &cf)
        if let cf, (cf.takeRetainedValue() as String) == name { return id }
    }
    return nil
}

final class Accumulator: @unchecked Sendable {
    var sumSq = 0.0
    var count = 0
    var peak: Float = 0
    func add(_ v: Float) {
        sumSq += Double(v) * Double(v)
        count += 1
        if abs(v) > peak { peak = abs(v) }
    }
    var rms: Double { count > 0 ? sqrt(sumSq / Double(count)) : 0 }
    func reset() { sumSq = 0; count = 0; peak = 0 }
}

guard let id = deviceID(named: "ClearMic Virtual Mic") else {
    print("FAIL: ClearMic Virtual Mic is not in the device list (is the driver installed / coreaudiod restarted?)")
    exit(2)
}

let engine = AVAudioEngine()
var inID = id, outID = id
let size = UInt32(MemoryLayout<AudioDeviceID>.size)
let inRC = AudioUnitSetProperty(engine.inputNode.audioUnit!, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &inID, size)
let outRC = AudioUnitSetProperty(engine.outputNode.audioUnit!, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &outID, size)
guard inRC == noErr, outRC == noErr else {
    print("FAIL: could not select ClearMic Virtual Mic for input (\(inRC)) / output (\(outRC))")
    exit(2)
}

let rate = 48000.0
let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 2, interleaved: false)!
let player = AVAudioPlayerNode()
engine.attach(player)
engine.connect(player, to: engine.mainMixerNode, format: format)

let frames = AVAudioFrameCount(rate * 2.0)
let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)!
buffer.frameLength = frames
for c in 0..<2 {
    let p = buffer.floatChannelData![c]
    for i in 0..<Int(frames) { p[i] = 0.25 * Float(sin(2.0 * Double.pi * 1000.0 * Double(i) / rate)) }
}

let acc = Accumulator()
engine.inputNode.installTap(onBus: 0, bufferSize: 1024, format: nil) { buf, _ in
    guard let ch = buf.floatChannelData?[0] else { return }
    for i in 0..<Int(buf.frameLength) { acc.add(ch[i]) }
}

do { engine.prepare(); try engine.start() } catch {
    print("FAIL: AVAudioEngine could not start: \(error)")
    exit(2)
}
usleep(400_000)
let idlePeak = acc.peak
acc.reset()
player.scheduleBuffer(buffer, at: nil, options: [])
player.play()
usleep(2_600_000)
player.stop()
usleep(300_000)
engine.stop()

let ok = idlePeak == 0 && abs(acc.peak - 0.25) < 0.01 && acc.rms > 0.115 && acc.rms < 0.19
print("idle peak \(idlePeak) | tone: samples \(acc.count) rms \(String(format: "%.4f", acc.rms)) peak \(String(format: "%.4f", acc.peak)) (expect idle 0, rms ≈ 0.136 incl. window, peak 0.250)")
print(ok ? "LOOPBACK OK" : "LOOPBACK FAILED")
exit(ok ? 0 : 1)
