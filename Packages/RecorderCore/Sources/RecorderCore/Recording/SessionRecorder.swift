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
    enum Event { case audio(AudioBlock), roll }
    private let segmentFrames: Int
    private var written = 0
    init(settings: Settings) {
        segmentFrames = max(1, Int((settings.maxSegmentMinutes * 60 * 48_000).rounded()))
    }
    func process(_ block: AudioBlock) -> [Event] {
        var events: [Event] = []
        var offset = 0
        while offset < block.frames {
            if written == segmentFrames { events.append(.roll); written = 0 }
            let n = min(segmentFrames - written, block.frames - offset)
            events.append(.audio(n == block.frames ? block : block.slice(offset..<offset+n)))
            written += n
            offset += n
        }
        return events
    }
}
