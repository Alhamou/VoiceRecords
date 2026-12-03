import AVFAudio
import Foundation

// All conversion, metering, encoding and retention run on the serial writer queue.
final class Track {
    let source: Source
    let directory: URL
    let format: AVAudioFormat
    var name = "unavailable"
    var device: AudioObjectID = 0
    let capture = Capture()
    private var converter: AVAudioConverter?
    private var input: AVAudioPCMBuffer?
    private var file: AVAudioFile?
    private var written = 0
    private var sum = 0.0
    private var samples = 0
    private var priorOverflows = 0
    var overflows: Int { priorOverflows + (capture.ring?.overflows ?? 0) }

    init(_ source: Source, directory: URL) {
        self.source = source
        self.directory = directory
        format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: source == .system ? 2 : 1)!
    }

    private var started = DispatchTime.now()
    private var lastSample = DispatchTime.now()
    private var priorFrames = 0
    private var checkedRate = false

    func fps(at now: DispatchTime, event: (String) -> Void) -> Int {
        guard let ring = capture.ring else { return 0 }
        let frames = ring.pushedFrames
        let seconds = Double(now.uptimeNanoseconds - lastSample.uptimeNanoseconds) / 1e9
        let elapsed = Double(now.uptimeNanoseconds - started.uptimeNanoseconds) / 1e9
        if !checkedRate && elapsed >= 10 {
            let mean = Double(frames) / elapsed
            let verdict = abs(mean - capture.rate) <= capture.rate * 0.02 ? "ok" : "MISMATCH"
            event("rate-check \(source.rawValue) fps=\(Int(mean.rounded())) expected=\(capture.rate) \(verdict)")
            checkedRate = true
        }
        defer { priorFrames = frames; lastSample = now }
        return seconds > 0 ? Int((Double(frames - priorFrames) / seconds).rounded()) : 0
    }

    func configure(_ id: AudioObjectID, queue: DispatchQueue,
                   rateChanged: @escaping @Sendable (AudioObjectID) -> Void, event: (String) -> Void) throws {
        device = id
        try capture.start(source, physical: id, queue: queue, rateChanged: rateChanged, event: event)
        started = .now()
        lastSample = started
        priorFrames = 0
        checkedRate = false
    }

    private func configureConverter() throws {
        guard let ring = capture.ring,
              let native = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: capture.rate,
                                         channels: AVAudioChannelCount(ring.channels), interleaved: true),
              let pcm = AVAudioPCMBuffer(pcmFormat: native, frameCapacity: 8192),
              let conversion = AVAudioConverter(from: native, to: format) else {
            throw SpikeError("Cannot initialize \(source.rawValue) PCM conversion")
        }
        conversion.downmix = true
        input = pcm
        converter = conversion
    }

    func stop(event: (String) -> Void) {
        capture.stop(report: event)
        do {
            try drain(event: event, stopping: true)
            if let converter { try convert(converter, buffer: nil) }
        } catch { event(error.localizedDescription) }
        priorOverflows = overflows
        capture.releaseRing()
        input = nil
        converter = nil
        device = 0
    }

    func drain(event: (String) -> Void, stopping: Bool = false) throws {
        capture.reportLayout { event("\(source.rawValue) " + $0) }
        if converter == nil, let ring = capture.ring, ring.pushedFrames > 0 {
            // Hold startup frames in the ring while the timestamp measurement settles.
            let useFallback = stopping || DispatchTime.now() >= started + .seconds(2)
            guard capture.resolveRate(useFallback: useFallback, event: event) else { return }
            try configureConverter()
        }
        guard let ring = capture.ring, let input, let converter else { return }
        let data = input.mutableAudioBufferList.pointee.mBuffers.mData!.assumingMemoryBound(to: Float.self)
        while true {
            let result = ring.read(into: data, limit: Int(input.frameCapacity))
            guard result.frames > 0 else { return }
            input.frameLength = AVAudioFrameCount(result.frames)
            let count = result.frames * ring.channels
            for i in 0..<count {
                let value = Double(data[i])
                sum += value * value
            }
            samples += count
            try convert(converter, buffer: input)
        }
    }

    private func convert(_ converter: AVAudioConverter, buffer: AVAudioPCMBuffer?) throws {
        var pending = buffer
        let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 8192)!
        while true {
            var error: NSError?
            let status = converter.convert(to: output, error: &error) { _, state in
                if let next = pending {
                    pending = nil
                    state.pointee = .haveData
                    return next
                }
                state.pointee = buffer == nil ? .endOfStream : .noDataNow
                return nil
            }
            if let error { throw error }
            if status == .error { throw SpikeError("PCM conversion failed") }
            if output.frameLength > 0 { try append(output) }
            if status != .haveData || output.frameLength == 0 { return }
        }
    }

    private func append(_ pcm: AVAudioPCMBuffer) throws {
        let segmentFrames = 20 * 48_000
        var offset = 0
        while offset < pcm.frameLength {
            if file == nil {
                let stamp = Date.now.ISO8601Format(.iso8601.year().month().day().time(includingFractionalSeconds: true).timeZone(separator: .omitted))
                    .replacingOccurrences(of: ":", with: "-")
                let url = directory.appendingPathComponent("\(source.rawValue)-\(stamp).m4a")
                file = try AVAudioFile(forWriting: url, settings: [
                    AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48_000,
                    AVNumberOfChannelsKey: Int(format.channelCount),
                    AVEncoderBitRateKey: source == .system ? 96_000 : 64_000
                ], commonFormat: .pcmFormatFloat32, interleaved: false)
                try prune()
            }
            let count = min(Int(pcm.frameLength) - offset, segmentFrames - written)
            let part = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count))!
            part.frameLength = part.frameCapacity
            for channel in 0..<Int(format.channelCount) {
                part.floatChannelData![channel].update(from: pcm.floatChannelData![channel] + offset, count: count)
            }
            try file!.write(from: part)
            written += count
            offset += count
            if written == segmentFrames { finish() }
        }
    }

    func finish() { file?.close(); file = nil; written = 0 }

    func prune() throws {
        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix(source.rawValue + "-") && $0.pathExtension == "m4a" }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
        for old in files.dropFirst(15) { try FileManager.default.removeItem(at: old) }
    }

    func meter() -> (db: String, zero: Bool) {
        defer { sum = 0; samples = 0 }
        let db = samples > 0 && sum > 0 ? String(format: "%.1f", 10 * log10(sum / Double(samples))) : "-inf"
        return (db, samples > 0 && sum == 0)
    }
}
