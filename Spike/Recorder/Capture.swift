import CoreAudio
import Foundation

struct SpikeError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

func check(_ status: OSStatus, _ operation: String) throws {
    guard status != noErr else { return }
    let bytes = withUnsafeBytes(of: status.bigEndian) { Array($0) }
    let code = bytes.allSatisfy { (32...126).contains($0) } ? String(decoding: bytes, as: UTF8.self) : "----"
    throw SpikeError("\(operation): \(status) '\(code)'")
}

let hal = AudioObjectID(kAudioObjectSystemObject)
func address(_ selector: AudioObjectPropertySelector,
             _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
    .init(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
}

func property<T: BitwiseCopyable>(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector, _ initial: T) throws -> T {
    var key = address(selector)
    var value = initial
    var size = UInt32(MemoryLayout<T>.size)
    try check(AudioObjectGetPropertyData(id, &key, 0, nil, &size, &value), "read property \(selector) on \(id)")
    return value
}

func deviceString(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) throws -> String {
    let value = try property(id, selector, Optional<Unmanaged<CFString>>.none)
    guard let value else { throw SpikeError("Missing device string on \(id)") }
    return value.takeRetainedValue() as String
}

enum Source: String, CaseIterable {
    case system, mic
    var selector: AudioObjectPropertySelector {
        self == .system ? kAudioHardwarePropertyDefaultOutputDevice : kAudioHardwarePropertyDefaultInputDevice
    }
}

private func inputStreams(_ id: AudioObjectID) throws -> [AudioStreamID] {
    var key = address(kAudioDevicePropertyStreams, kAudioObjectPropertyScopeInput)
    var size: UInt32 = 0
    try check(AudioObjectGetPropertyDataSize(id, &key, 0, nil, &size), "input stream count")
    guard size > 0 else { throw SpikeError("No input streams on device \(id)") }
    var streams = [AudioStreamID](repeating: 0, count: Int(size) / 4)
    try check(AudioObjectGetPropertyData(id, &key, 0, nil, &size, &streams), "input stream IDs")
    return Array(streams.prefix(Int(size) / 4))
}

// Owned by the writer queue. Only the ring is captured by the IOProc.
final class Capture {
    private var tap: AudioObjectID = 0
    private var aggregate: AudioObjectID = 0
    private var device: AudioObjectID = 0
    private var proc: AudioDeviceIOProcID?
    private var started = false
    private(set) var ring: Ring?
    private(set) var rate = 0.0

    func start(_ source: Source, physical: AudioObjectID) throws {
        var deviceID = physical
        if source == .system {
            let outputUID = try deviceString(physical, kAudioDevicePropertyDeviceUID)
            var key = address(kAudioHardwarePropertyTranslatePIDToProcessObject)
            var process: AudioObjectID = 0
            var pid = getpid()
            var size = UInt32(MemoryLayout.size(ofValue: process))
            try check(AudioObjectGetPropertyData(hal, &key, UInt32(MemoryLayout.size(ofValue: pid)),
                                                &pid, &size, &process), "own process object")
            guard process != 0 else { throw SpikeError("HAL returned an unknown process for pid \(pid)") }
            let description = CATapDescription(stereoGlobalTapButExcludeProcesses: [process])
            description.uuid = UUID()
            description.isPrivate = true
            description.muteBehavior = .unmuted
            description.name = "VoiceRecords System Tap"
            try check(AudioHardwareCreateProcessTap(description, &tap), "create process tap")
            let format = try property(tap, kAudioTapPropertyFormat, AudioStreamBasicDescription())
            guard format.mChannelsPerFrame == 2 else { throw SpikeError("Expected a stereo process tap") }
            let specification: [String: Any] = [
                kAudioAggregateDeviceNameKey: "VoiceRecords Spike Aggregate",
                kAudioAggregateDeviceUIDKey: UUID().uuidString,
                kAudioAggregateDeviceMainSubDeviceKey: outputUID,
                kAudioAggregateDeviceIsPrivateKey: true,
                kAudioAggregateDeviceIsStackedKey: false,
                kAudioAggregateDeviceTapAutoStartKey: true,
                kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: outputUID]],
                kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: description.uuid.uuidString,
                                                  kAudioSubTapDriftCompensationKey: true]]
            ]
            try check(AudioHardwareCreateAggregateDevice(specification as CFDictionary, &aggregate), "create aggregate")
            deviceID = aggregate
        }
        device = deviceID
        let streams = try inputStreams(device)
        guard !streams.isEmpty else { throw SpikeError("No active input stream") }
        // Physical sub-device inputs precede the single stereo sub-tap stream.
        let first = source == .system ? streams.count - 1 : 0
        let pcm = try property(streams[first], kAudioStreamPropertyVirtualFormat, AudioStreamBasicDescription())
        guard pcm.mFormatID == kAudioFormatLinearPCM, pcm.mFormatFlags & kAudioFormatFlagIsFloat != 0,
              pcm.mBitsPerChannel == 32, pcm.mSampleRate > 0, pcm.mChannelsPerFrame > 0,
              source != .system || pcm.mChannelsPerFrame == 2 else {
            throw SpikeError("Unsupported \(source.rawValue) virtual stream format: \(pcm)")
        }
        rate = pcm.mSampleRate
        let buffer = Ring(capacity: Int(rate * 10), channels: Int(pcm.mChannelsPerFrame))
        ring = buffer
        try check(AudioDeviceCreateIOProcIDWithBlock(&proc, device, nil) { _, input, time, _, _ in
            buffer.push(input, first: first, hostTime: time.pointee.mHostTime)
        }, "create IOProc")
        try check(AudioDeviceStart(device, proc), "start IOProc")
        started = true
    }

    func releaseRing() { ring = nil }

    func stop(report: (String) -> Void) {
        func cleanup(_ status: OSStatus, _ name: String) {
            do { try check(status, name) } catch { report(error.localizedDescription) }
        }
        if started { cleanup(AudioDeviceStop(device, proc), "stop IOProc"); started = false }
        if let proc { cleanup(AudioDeviceDestroyIOProcID(device, proc), "destroy IOProc"); self.proc = nil }
        if aggregate != 0 { cleanup(AudioHardwareDestroyAggregateDevice(aggregate), "destroy aggregate"); aggregate = 0 }
        if tap != 0 { cleanup(AudioHardwareDestroyProcessTap(tap), "destroy tap"); tap = 0 }
    }
}
