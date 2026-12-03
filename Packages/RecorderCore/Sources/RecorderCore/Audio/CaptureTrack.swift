import CoreAudio
import AudioToolbox
import Foundation

func hostFrame(_ ticks: UInt64) -> Int {
    Int((Double(AudioConvertHostTimeToNanos(ticks)) * (48_000 / 1e9)).rounded())
}

final class CaptureTrack {
    let source: Source
    let capture = HALCapture()
    var device: InputDevice?
    var exclusions: [AudioObjectID] = []
    var converter: PCMConverter?
    var timeline: SampleTimeline
    private var nextFrame: Int?
    private var expectedHostFrame: Double?
    private var archivedDrops = 0
    private var checkTime = 0
    private var checkFrames = 0
    private var scratch: [Float] = []
    private(set) var received = 0
    private(set) var nonzero = false
    var drops: Int { archivedDrops + (capture.ring?.overflows ?? 0) }
    init(_ source: Source) {
        self.source = source
        timeline = SampleTimeline(channels: source == .system ? 2 : 1)
    }

    func start(device: InputDevice, exclusions: [UInt32], queue: DispatchQueue,
               rateChanged: @escaping @Sendable (AudioObjectID) -> Void) throws {
        do {
            try capture.start(source, physical: device.id, exclusions: exclusions, queue: queue,
                              rateChanged: rateChanged) { captureLog.info("\($0, privacy: .public)") }
            let channels = capture.ring!.channels
            converter = try PCMConverter(rate: capture.rate, channels: channels, outputChannels: timeline.channels)
            scratch = Array(repeating: 0, count: 8192 * channels)
            self.device = device
            self.exclusions = exclusions
            checkTime = hostFrame(mach_absolute_time())
            checkFrames = 0
        } catch {
            try stop()
            throw error
        }
    }

    func rateMismatch(at now: Int) -> Bool {
        guard let ring = capture.ring, now - checkTime >= 480_000 else { return false }
        let pushed = ring.pushedFrames
        let fps = Double(pushed - checkFrames) * 48_000 / Double(now - checkTime)
        checkFrames = pushed
        checkTime = now
        let mismatch = abs(fps - capture.rate) > 0.02 * capture.rate
        captureLog.info("rate-check \(self.source.rawValue) fps=\(fps) expected=\(self.capture.rate) mismatch=\(mismatch)")
        return mismatch
    }

    func drain() throws {
        received = 0
        nonzero = false
        guard let ring = capture.ring, let converter else { return }
        let ticks = Double(AudioConvertNanosToHostTime(1_000_000_000)) / capture.rate
        while true {
            let read = ring.read(into: &scratch, limit: 8192, hostTicksPerFrame: ticks)
            guard read.frames > 0 else { break }
            let host = hostFrame(read.time)
            // Anchor at capture start, then follow actual timestamps on gaps or clock drift.
            if expectedHostFrame.map({ abs($0 - Double(host)) > 4 }) ?? true {
                nextFrame = host
                expectedHostFrame = Double(host)
            }
            expectedHostFrame! += Double(read.frames) * 48_000 / capture.rate
            let input = Array(scratch.prefix(read.frames * ring.channels))
            nonzero = nonzero || input.contains { $0 != 0 }
            received += read.frames
            append(try converter.convert(input))
        }
    }
    private func append(_ values: [Float]) {
        guard let frame = nextFrame, !values.isEmpty else { return }
        timeline.append(start: frame, samples: values)
        nextFrame = frame + values.count / timeline.channels
    }
    func stop() throws {
        capture.stop { captureLog.error("\($0, privacy: .public)") }
        defer {
            archivedDrops = drops
            capture.releaseRing()
            converter = nil
            nextFrame = nil
            expectedHostFrame = nil
            device = nil
        }
        try drain()
        if let converter { append(try converter.convert(nil)) }
    }
}
