import CoreAudio
import AudioToolbox
import Foundation

// Capture lifecycle and HAL property reads belong to the serial writer queue.
final class HALCapture {
    private var tap: AudioObjectID = 0
    private var aggregate: AudioObjectID = 0
    private var device: AudioObjectID = 0
    private var proc: AudioDeviceIOProcID?
    private var started = false
    private(set) var ring: RingBuffer?
    private(set) var rate = 0.0
    private var nominalRate = 0.0





    private var rateListener: AudioObjectPropertyListenerBlock?
    private var listenerQueue: DispatchQueue?

    func start(_ source: Source, physical: AudioObjectID, exclusions: [AudioObjectID], queue: DispatchQueue,
               rateChanged: @escaping @Sendable (AudioObjectID) -> Void, event: (String) -> Void) throws {
        var tapChannels = 0

        var deviceID = physical
        if source == .system {
            let outputUID = try deviceString(physical, kAudioDevicePropertyDeviceUID)
            var key = address(kAudioHardwarePropertyTranslatePIDToProcessObject)
            var process: AudioObjectID = 0
            var pid = getpid()
            var size = UInt32(MemoryLayout.size(ofValue: process))
            try check(AudioObjectGetPropertyData(hal, &key, UInt32(MemoryLayout.size(ofValue: pid)),
                                                &pid, &size, &process), "own process object")
            guard process != 0 else { throw CaptureError("HAL returned an unknown process for pid \(pid)") }
            let description = CATapDescription(stereoGlobalTapButExcludeProcesses: Array(Set(exclusions + [process])))
            description.uuid = UUID()
            description.isPrivate = true
            description.muteBehavior = .unmuted
            description.name = "VoiceRecords System Tap"
            try check(AudioHardwareCreateProcessTap(description, &tap), "create process tap")
            let format = try property(tap, kAudioTapPropertyFormat, AudioStreamBasicDescription())
            event("system tap format=\(format)")

            tapChannels = Int(format.mChannelsPerFrame)
            guard format.mChannelsPerFrame == 2 else { throw CaptureError("Expected a stereo process tap") }
            let specification: [String: Any] = [
                kAudioAggregateDeviceNameKey: "VoiceRecords Aggregate",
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
        guard !streams.isEmpty else { throw CaptureError("No active input stream") }
        let widths = try inputWidths(device)
        // This unstacked aggregate has one physical device followed by one tap.
        let physicalChannels = source == .system ? try inputWidths(physical).reduce(0, +) : 0
        let startChannel = physicalChannels + 1
        if source == .system, widths.reduce(0, +) != physicalChannels + tapChannels {
            throw CaptureError("Aggregate channels \(widths) disagree with physical inputs \(physicalChannels) + tap \(tapChannels)")
        }
        var first = 0, skipped = 0
        while first < widths.count && skipped < physicalChannels { skipped += widths[first]; first += 1 }
        guard first < widths.count, skipped == physicalChannels else {
            throw CaptureError("Input channel \(startChannel) does not begin a buffer in \(widths)")
        }
        // Streams are listed in buffer order, so the tap's stream sits at the same index as its buffer.
        // Starting-channel numbering is not reliable for an aggregate whose clock device has no inputs
        // (e.g. built-in speakers), so it is only the fallback.
        let stream: AudioStreamID
        if streams.count == widths.count {
            stream = streams[first]
        } else {
            let starts = try streams.map { try property($0, kAudioStreamPropertyStartingChannel, UInt32(0)) }
            guard let index = starts.firstIndex(of: UInt32(startChannel)), starts.filter({ $0 == UInt32(startChannel) }).count == 1 else {
                throw CaptureError("Cannot identify input stream at channel \(startChannel): streams=\(streams.count) widths=\(widths) starts=\(starts)")
            }
            stream = streams[index]
        }
        let pcm = try property(stream, kAudioStreamPropertyVirtualFormat, AudioStreamBasicDescription())
        let physicalFormat = try property(stream, kAudioStreamPropertyPhysicalFormat, AudioStreamBasicDescription())
        event("\(source.rawValue) stream=\(stream) startingChannel=\(startChannel) firstBuffer=\(first) virtual=\(pcm) physical=\(physicalFormat)")
        guard pcm.mFormatID == kAudioFormatLinearPCM, pcm.mFormatFlags & kAudioFormatFlagIsFloat != 0,
              pcm.mBitsPerChannel == 32, pcm.mSampleRate > 0, pcm.mChannelsPerFrame > 0,
              source != .system || pcm.mChannelsPerFrame == 2 else {
            throw CaptureError("Unsupported \(source.rawValue) virtual stream format: \(pcm)")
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
            if let actual = try? property(aggregate, kAudioDevicePropertyActualSampleRate, 0.0),
               actual.isFinite && actual > 0 { rate = actual }
            event("system aggregate=\(aggregate) nominal=\(nominalRate) converterInputRate=\(rate)")
        }
        guard rate.isFinite, rate > 0 else { throw CaptureError("Invalid input rate \(rate)") }
        let layout = CallbackLayout(widths, channelOffset: physicalChannels, channels: Int(pcm.mChannelsPerFrame))

        let buffer = RingBuffer(sampleRate: rate, channels: Int(pcm.mChannelsPerFrame))
        ring = buffer
        try check(AudioDeviceCreateIOProcIDWithBlock(&proc, device, nil) { _, input, time, _, _ in
            guard let callbackIndex = layout.bufferIndex(input) else { return }
            let host = time.pointee.mFlags.contains(.hostTimeValid) ? time.pointee.mHostTime : mach_absolute_time()
            buffer.push(input, first: callbackIndex, hostTime: host)
        }, "create IOProc")
        try check(AudioDeviceStart(device, proc), "start IOProc")
        started = true
    }

    func changedRate(on id: AudioObjectID) throws -> Bool {
        guard id == aggregate, aggregate != 0 else { return false }
        return try property(id, kAudioDevicePropertyNominalSampleRate, 0.0) != nominalRate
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
    guard size >= MemoryLayout<UInt32>.size else { throw CaptureError("Missing input configuration") }
    let storage = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
    defer { storage.deallocate() }
    try check(AudioObjectGetPropertyData(device, &key, 0, nil, &size, storage), "input configuration")
    return UnsafeMutableAudioBufferListPointer(storage.assumingMemoryBound(to: AudioBufferList.self))
        .map { Int($0.mNumberChannels) }
}

private struct CallbackLayout: Sendable {
    let channelOffset: Int
    let channels: Int
    let totalChannels: Int
    init(_ widths: [Int], channelOffset: Int, channels: Int) {
        self.channelOffset = channelOffset
        self.channels = channels
        totalChannels = widths.reduce(0,+)
    }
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
        return index
    }
}
