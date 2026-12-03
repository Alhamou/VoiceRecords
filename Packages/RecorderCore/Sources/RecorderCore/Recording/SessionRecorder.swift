import Foundation

// All positions are sample frames on one host-time-derived 48 kHz timeline.
struct AudioBlock {
    let start: Int
    let system: [Float]
    let mic: [Float]
    var frames: Int { mic.count }
    func slice(_ range: Range<Int>) -> Self {
        Self(start: start + range.lowerBound,
             system: Array(system[(2 * range.lowerBound)..<(2 * range.upperBound)]),
             mic: Array(mic[range]))
    }
}

struct SampleTimeline {
    let channels: Int
    private var chunks: [(start: Int, samples: [Float])] = []
    init(channels: Int) { self.channels = channels }
    mutating func append(start: Int, samples: [Float]) {
        chunks.append((start, samples))
    }
    mutating func take(start: Int, frames: Int) -> [Float] {
        let end = start + frames
        var result = [Float](repeating: 0, count: frames * channels)
        for chunk in chunks {
            let lower = max(start, chunk.start)
            let upper = min(end, chunk.start + chunk.samples.count / channels)
            guard lower < upper else { continue }
            let src = (lower - chunk.start) * channels
            let dst = (lower - start) * channels
            let n = (upper - lower) * channels
            result.replaceSubrange(dst..<dst+n, with: chunk.samples[src..<src+n])
        }
        chunks.removeAll { $0.start + $0.samples.count / channels <= end }
        return result
    }
}

final class SessionRecorder {
    enum Event { case open(Int), audio(AudioBlock), roll, close }
    let settings: Settings
    private let segmentFrames: Int
    private let timeout: Int
    private var history: [AudioBlock] = []
    private var held: [AudioBlock] = []
    private var quiet = 0
    private var written = 0
    private(set) var recording = false
    private(set) var paused = false
    private var until: Date?
    static let tail = 96_000

    init(settings: Settings) {
        self.settings = settings
        segmentFrames = max(1, Int((settings.maxSegmentMinutes * 60 * 48_000).rounded()))
        timeout = max(1, Int((settings.silenceTimeoutSec * 48_000).rounded()))
    }

    func pause(until: Date?) -> [Event] {
        self.until = until
        paused = true
        return finish()
    }
    func resume() { paused = false; until = nil }

    func finish() -> [Event] {
        let events: [Event] = recording ? [.close] : []
        recording = false
        history.removeAll()
        held.removeAll()
        quiet = 0
        written = 0
        return events
    }

    private func remember(_ block: AudioBlock) {
        history.append(block)
        let cutoff = block.start + block.frames - Self.tail
        history.removeAll { $0.start + $0.frames <= cutoff }
        if let first = history.first, first.start < cutoff {
            history[0] = first.slice((cutoff - first.start)..<first.frames)
        }
    }

    func process(_ block: AudioBlock, at date: Date, active: Bool) -> [Event] {
        if paused, let until, date >= until { resume() }
        guard !paused else { return [] }
        var events: [Event] = []
        func write(_ block: AudioBlock) {
            var offset = 0
            while offset < block.frames {
                if written == segmentFrames { events.append(.roll); written = 0 }
                let n = min(segmentFrames - written, block.frames - offset)
                events.append(.audio(n == block.frames ? block : block.slice(offset..<offset+n)))
                written += n
                offset += n
            }
        }
        if active || settings.continuousMode {
            if !recording {
                events.append(.open(history.first?.start ?? block.start))
                recording = true
                history.forEach(write)
            }
            held.forEach(write)
            held.removeAll()
            history.removeAll()
            quiet = 0
            write(block)
        } else {
            remember(block)
            if recording {
                let keep = min(block.frames, max(0, min(timeout, Self.tail) - quiet))
                if keep > 0 { write(block.slice(0..<keep)) }
                if keep < block.frames { held.append(block.slice(keep..<block.frames)) }
                quiet += block.frames
                if quiet >= timeout {
                    let preRoll = history
                    events += finish()
                    history = preRoll
                }
            }
        }
        return events
    }
}
