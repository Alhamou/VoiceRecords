import CoreAudio
import Synchronization

// One IOProc publishes chunks. One writer copies them out. Atomic sample words
// keep even a concurrent overwrite race-free. The reservation watermark lets
// the reader discard a copy if the producer lapped it during the copy.
public final class RingBuffer: @unchecked Sendable {
    let capacity: Int
    public let channels: Int
    private let samples: UnsafeMutablePointer<Atomic<UInt32>>
    private let times: UnsafeMutablePointer<Atomic<UInt64>>
    private let offsets: UnsafeMutablePointer<Atomic<Int>>
    private let reserved = Atomic<Int>(0)
    private let published = Atomic<Int>(0)
    private let consumed = Atomic<Int>(0)
    private let drops = Atomic<Int>(0)
    public var pushedFrames: Int { published.load(ordering: .acquiring) }
    public var overflows: Int { drops.load(ordering: .relaxed) }

    /// Allocate ten seconds at the source clock rate before starting the IOProc.
    public convenience init(sampleRate: Double, channels: Int) {
        precondition(sampleRate.isFinite && sampleRate > 0)
        self.init(capacity: Int((sampleRate * 10).rounded(.up)), channels: channels)
    }

    public init(capacity: Int, channels: Int) {
        precondition(capacity > 0 && channels > 0)
        self.capacity = capacity
        self.channels = channels
        samples = .allocate(capacity: capacity * channels)
        offsets = .allocate(capacity: capacity)
        for i in 0..<capacity { (offsets + i).initialize(to: Atomic(0)) }
        times = .allocate(capacity: capacity)
        for i in 0..<(capacity * channels) { (samples + i).initialize(to: Atomic(0)) }
        for i in 0..<capacity { (times + i).initialize(to: Atomic(0)) }
    }

    deinit {
        samples.deinitialize(count: capacity * channels)
        samples.deallocate()
        times.deinitialize(count: capacity)
        times.deallocate()
        offsets.deinitialize(count: capacity)
        offsets.deallocate()
    }

    public func push(_ input: UnsafePointer<AudioBufferList>, first: Int, hostTime: UInt64) {
        let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
        guard first >= 0, first < buffers.count else { return }
        let width = Int(buffers[first].mNumberChannels)
        guard width > 0, channels % width == 0 else { return }
        let planes = channels / width
        guard first + planes <= buffers.count else { return }
        let frames = Int(buffers[first].mDataByteSize) / (4 * width)
        guard frames > 0 else { return }
        for plane in 0..<planes {
            let buffer = buffers[first + plane]
            guard buffer.mNumberChannels == width, buffer.mData != nil,
                  Int(buffer.mDataByteSize) >= frames * width * 4 else { return }
        }

        let start = published.load(ordering: .relaxed)
        let end = start + frames
        reserved.store(end, ordering: .sequentiallyConsistent)
        if end - consumed.load(ordering: .relaxed) > capacity {
            drops.wrappingAdd(1, ordering: .relaxed)
        }
        let skip = max(0, frames - capacity)
        for plane in 0..<planes {
            let source = buffers[first + plane].mData!.assumingMemoryBound(to: Float.self)
            for frame in skip..<frames {
                let slot = (start + frame) % capacity
                if plane == 0 {
                    times[slot].store(hostTime, ordering: .sequentiallyConsistent)
                    offsets[slot].store(frame, ordering: .sequentiallyConsistent)
                }
                for channel in 0..<width {
                    samples[slot * channels + plane * width + channel].store(
                        source[frame * width + channel].bitPattern, ordering: .sequentiallyConsistent)
                }
            }
        }
        published.store(end, ordering: .sequentiallyConsistent)
    }

    // Interleaved destination belongs to the writer. Returns the first chunk's host time.
    public func read(into output: UnsafeMutablePointer<Float>, limit: Int, hostTicksPerFrame: Double = 0) -> (frames: Int, time: UInt64) {
        let oldest = max(0, reserved.load(ordering: .sequentiallyConsistent) - capacity)
        let start = max(oldest, consumed.load(ordering: .relaxed))
        let count = min(limit, published.load(ordering: .sequentiallyConsistent) - start)
        guard count > 0 else { return (0, 0) }
        let time = times[start % capacity].load(ordering: .sequentiallyConsistent) +
            UInt64((Double(offsets[start % capacity].load(ordering: .sequentiallyConsistent)) * hostTicksPerFrame).rounded())
        for frame in 0..<count {
            let slot = (start + frame) % capacity
            for channel in 0..<channels {
                output[frame * channels + channel] = Float(bitPattern:
                    samples[slot * channels + channel].load(ordering: .sequentiallyConsistent))
            }
        }
        guard reserved.load(ordering: .sequentiallyConsistent) - start <= capacity else { return (0, 0) }
        consumed.store(start + count, ordering: .relaxed)
        return (count, time)
    }
}
