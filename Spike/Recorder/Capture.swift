import AudioToolbox
import CoreAudio
import Foundation
import Synchronization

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

// Capture lifecycle and HAL property reads belong to the serial writer queue.
final class Capture {
    private var tap: AudioObjectID = 0
    private var aggregate: AudioObjectID = 0
    private var device: AudioObjectID = 0
    private var proc: AudioDeviceIOProcID?
    private var started = false
    private(set) var ring: Ring?
    private(set) var rate = 0.0
    private var nominalRate = 0.0
    private var candidateRates: [Double] = []
    private var clock: CallbackClock?

    private var layout: CallbackLayout?
    private var streamCount = 0
    private var rateListener: AudioObjectPropertyListenerBlock?
    private var listenerQueue: DispatchQueue?

    func start(_ source: Source, physical: AudioObjectID, queue: DispatchQueue,
               rateChanged: @escaping @Sendable (AudioObjectID) -> Void, event: (String) -> Void) throws {
        var tapChannels = 0
        candidateRates = []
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
            event("system tap format=\(format)")
            candidateRates.append(format.mSampleRate)
            tapChannels = Int(format.mChannelsPerFrame)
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
        let widths = try inputWidths(device)
        // This unstacked aggregate has one physical device followed by one tap.
        let physicalChannels = source == .system ? try inputWidths(physical).reduce(0, +) : 0
        let startChannel = physicalChannels + 1
        if source == .system, widths.reduce(0, +) != physicalChannels + tapChannels {
            throw SpikeError("Aggregate channels \(widths) disagree with physical inputs \(physicalChannels) + tap \(tapChannels)")
        }
        let matches = try streams.filter {
            try property($0, kAudioStreamPropertyStartingChannel, UInt32(0)) == startChannel
        }
        guard matches.count == 1, let stream = matches.first else {
            throw SpikeError("Cannot identify input stream at channel \(startChannel)")
        }
        var first = 0, skipped = 0
        while first < widths.count && skipped < physicalChannels { skipped += widths[first]; first += 1 }
        guard first < widths.count, skipped == physicalChannels else {
            throw SpikeError("Input channel \(startChannel) does not begin a buffer in \(widths)")
        }
        let pcm = try property(stream, kAudioStreamPropertyVirtualFormat, AudioStreamBasicDescription())
        let physicalFormat = try property(stream, kAudioStreamPropertyPhysicalFormat, AudioStreamBasicDescription())
        event("\(source.rawValue) stream=\(stream) startingChannel=\(startChannel) firstBuffer=\(first) virtual=\(pcm) physical=\(physicalFormat)")
        guard pcm.mFormatID == kAudioFormatLinearPCM, pcm.mFormatFlags & kAudioFormatFlagIsFloat != 0,
              pcm.mBitsPerChannel == 32, pcm.mSampleRate > 0, pcm.mChannelsPerFrame > 0,
              source != .system || pcm.mChannelsPerFrame == 2 else {
            throw SpikeError("Unsupported \(source.rawValue) virtual stream format: \(pcm)")
        }
        rate = pcm.mSampleRate
        if source == .system {
            let observed = aggregate
            var key = address(kAudioDevicePropertyNominalSampleRate)
            let listener: AudioObjectPropertyListenerBlock = { _, _ in rateChanged(observed) }
            try check(AudioObjectAddPropertyListenerBlock(aggregate, &key, queue, listener), "observe aggregate rate")
            rateListener = listener
            listenerQueue = queue
            rate = try property(aggregate, kAudioDevicePropertyNominalSampleRate, 0.0)
            nominalRate = rate
            candidateRates += [rate, pcm.mSampleRate, physicalFormat.mSampleRate, 44_100, 48_000]
            event("system aggregate=\(aggregate) nominalSampleRate=\(rate)")
        }
        guard rate.isFinite, rate > 0 else { throw SpikeError("Invalid input rate \(rate)") }
        let layout = CallbackLayout(widths, channelOffset: physicalChannels, channels: Int(pcm.mChannelsPerFrame))
        self.layout = layout
        streamCount = streams.count
        let buffer = Ring(capacity: Int(rate * 10), channels: Int(pcm.mChannelsPerFrame))
        let clock = source == .system ? CallbackClock() : nil
        self.clock = clock
        ring = buffer
        try check(AudioDeviceCreateIOProcIDWithBlock(&proc, device, nil) { _, input, time, _, _ in
            guard let callbackIndex = layout.bufferIndex(input) else { return }
            if let clock {
                let host = time.pointee.mFlags.contains(.hostTimeValid) ? time.pointee.mHostTime : mach_absolute_time()
                clock.observe(host, frames: buffer.pushedFrames)
            }
            buffer.push(input, first: callbackIndex, hostTime: time.pointee.mHostTime)
        }, "create IOProc")
        try check(AudioDeviceStart(device, proc), "start IOProc")
        started = true
    }

    // Use input timestamps to arbitrate when HAL's reported clocks disagree.
    func resolveRate(useFallback: Bool, event: (String) -> Void) -> Bool {
        guard let clock else { return true }
        let measured = Double(bitPattern: clock.estimate.load(ordering: .acquiring))
        guard measured > 0 else {
            guard useFallback else { return false }
            event("system timestamp measurement unavailable converterInputRate=\(rate) (aggregate nominal)")
            self.clock = nil
            return true
        }
        if let closest = candidateRates.filter({ $0.isFinite && $0 > 0 }).min(by: {
            abs($0 - measured) < abs($1 - measured)
        }), abs(closest - measured) < closest * 0.01 { rate = closest }
        event("system timestampFps=\(Int(measured.rounded())) converterInputRate=\(rate)")
        self.clock = nil
        return true
    }

    func changedRate(on id: AudioObjectID) throws -> Bool {
        guard id == aggregate, aggregate != 0 else { return false }
        return try property(id, kAudioDevicePropertyNominalSampleRate, 0.0) != nominalRate
    }

    func reportLayout(event: (String) -> Void) {
        guard let layout else { return }
        let count = layout.count.load(ordering: .acquiring)
        guard count >= 0 else { return }
        let details = (0..<min(count, layout.capacity)).map {
            "buffer[\($0)] mNumberChannels=\(layout.snapshot[$0].mNumberChannels) mDataByteSize=\(layout.snapshot[$0].mDataByteSize)"
        }
        event("inputStreams=\(streamCount) inInputData.buffers=\(count) configuredWidths=\(layout.widths) callbackBuffer=\(layout.firstBuffer) " + details.joined(separator: " "))
        self.layout = nil
    }

    func releaseRing() { ring = nil }

    func stop(report: (String) -> Void) {
        func cleanup(_ status: OSStatus, _ name: String) {
            do { try check(status, name) } catch { report(error.localizedDescription) }
        }
        if let rateListener {
            var key = address(kAudioDevicePropertyNominalSampleRate)
            cleanup(AudioObjectRemovePropertyListenerBlock(aggregate, &key, listenerQueue, rateListener), "remove aggregate rate listener")
            self.rateListener = nil
            listenerQueue = nil
        }
        if started { cleanup(AudioDeviceStop(device, proc), "stop IOProc"); started = false }
        if let proc { cleanup(AudioDeviceDestroyIOProcID(device, proc), "destroy IOProc"); self.proc = nil }
        if aggregate != 0 { cleanup(AudioHardwareDestroyAggregateDevice(aggregate), "destroy aggregate"); aggregate = 0 }
        if tap != 0 { cleanup(AudioHardwareDestroyProcessTap(tap), "destroy tap"); tap = 0 }
    }
}

// HAL describes the IOProc's buffer boundaries in its input stream configuration.
private func inputWidths(_ device: AudioObjectID) throws -> [Int] {
    var key = address(kAudioDevicePropertyStreamConfiguration, kAudioObjectPropertyScopeInput)
    var size: UInt32 = 0
    try check(AudioObjectGetPropertyDataSize(device, &key, 0, nil, &size), "input configuration size")
    guard size >= MemoryLayout<UInt32>.size else { throw SpikeError("Missing input configuration") }
    let storage = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
    defer { storage.deallocate() }
    try check(AudioObjectGetPropertyData(device, &key, 0, nil, &size, storage), "input configuration")
    return UnsafeMutableAudioBufferListPointer(storage.assumingMemoryBound(to: AudioBufferList.self))
        .map { Int($0.mNumberChannels) }
}

// Single IOProc producer. Snapshot sizes once, publish to the writer via release/acquire.
private final class CallbackLayout: @unchecked Sendable {
    let widths: [Int]
    let snapshot: UnsafeMutablePointer<AudioBuffer>
    let count = Atomic<Int>(-1)
    let capacity: Int
    let channelOffset: Int
    let channels: Int
    let totalChannels: Int
    private(set) var firstBuffer = -1

    init(_ widths: [Int], channelOffset: Int, channels: Int) {
        self.widths = widths
        self.channelOffset = channelOffset
        self.channels = channels
        totalChannels = widths.reduce(0, +)
        capacity = max(totalChannels, widths.count)
        snapshot = .allocate(capacity: capacity)
        snapshot.initialize(repeating: AudioBuffer(), count: capacity)
    }

    deinit { snapshot.deinitialize(count: capacity); snapshot.deallocate() }

    func bufferIndex(_ input: UnsafePointer<AudioBufferList>) -> Int? {
        let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
        var offset = 0
        var index: Int?
        var endsAtBoundary = false
        for i in buffers.indices {
            let width = Int(buffers[i].mNumberChannels)
            if offset == channelOffset && width > 0 { index = i }
            offset += width
            if offset == channelOffset + channels { endsAtBoundary = true }
        }
        if offset != totalChannels || !endsAtBoundary { index = nil }
        if count.load(ordering: .relaxed) < 0 {
            firstBuffer = index ?? -1
            for i in 0..<min(capacity, buffers.count) {
                snapshot[i] = AudioBuffer(mNumberChannels: buffers[i].mNumberChannels,
                                          mDataByteSize: buffers[i].mDataByteSize, mData: nil)
            }
            count.store(buffers.count, ordering: .releasing)
        }
        return index
    }
}

// Compare frame boundaries against HAL input host time before the writer drains the ring.
// Only the IOProc mutates the baseline. Publish the completed estimate once.
private final class CallbackClock: @unchecked Sendable {
    let estimate = Atomic<UInt64>(0)
    private var start: UInt64 = 0
    private var firstFrame = 0
    private var previousHost: UInt64 = 0
    private var previousFrame = 0
    private let interval = AudioConvertNanosToHostTime(500_000_000)

    func observe(_ host: UInt64, frames: Int) {
        guard estimate.load(ordering: .relaxed) == 0 else { return }
        // A missed callback must not masquerade as a lower sample rate. Start a
        // new window when the latest interval disagrees with the running cadence.
        defer { previousHost = host; previousFrame = frames }
        var continuous = host > previousHost && frames > previousFrame
        if continuous && previousHost > start {
            let recent = Double(frames - previousFrame) / Double(host - previousHost)
            let average = Double(previousFrame - firstFrame) / Double(previousHost - start)
            continuous = abs(recent - average) <= average * 0.02
        }
        if start == 0 || !continuous {
            start = host
            firstFrame = frames
        } else if host - start >= interval && frames > firstFrame {
            let nanos = AudioConvertHostTimeToNanos(host - start)
            let fps = Double(frames - firstFrame) * 1e9 / Double(nanos)
            estimate.store(fps.bitPattern, ordering: .releasing)
        }
    }
}
