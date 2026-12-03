import CoreAudio
import Dispatch
import Synchronization
import Testing
import RecorderCore

private func push(_ ring: RingBuffer, _ values: [Float], _ time: UInt64) {
    values.withUnsafeBytes { bytes in
        var list = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(
            mNumberChannels: UInt32(ring.channels), mDataByteSize: UInt32(bytes.count),
            mData: UnsafeMutableRawPointer(mutating: bytes.baseAddress)))
        ring.push(&list, first: 0, hostTime: time)
    }
}

@Test func wrapAndOverflow() {
    let ring = RingBuffer(capacity: 4, channels: 1)
    var out = [Float](repeating: 0, count: 4)
    push(ring, [1, 2, 3], 12)
    #expect(ring.read(into: &out, limit: 2).time == 12)
    push(ring, [4, 5, 6], 23)
    #expect(ring.read(into: &out, limit: 4).frames == 4)
    #expect(out == [3, 4, 5, 6])
    #expect(ring.overflows == 0)
    push(ring, [7, 8, 9, 10, 11], 34)
    #expect(ring.read(into: &out, limit: 4).time == 34)
    #expect(out == [8, 9, 10, 11])
    #expect(ring.overflows == 1)
}

@Test func concurrentOverwrite() {
    let ring = RingBuffer(capacity: 67, channels: 2)
    let complete = Atomic<Bool>(false)
    DispatchQueue.global().async {
        for start in stride(from: 1, through: 50_000, by: 25) {
            push(ring, (start..<(start + 25)).flatMap { [Float($0), -Float($0)] }, UInt64(start))
        }
        complete.store(true, ordering: .releasing)
    }
    var previous: Float = 0
    var out = [Float](repeating: 0, count: 40)
    while true {
        let finished = complete.load(ordering: .acquiring)
        let (count, _) = ring.read(into: &out, limit: 20)
        if finished && count == 0 { break }
        for frame in 0..<count {
            let left = out[frame * 2]
            #expect(left > previous && left == -out[frame * 2 + 1])
            previous = left
        }
    }
    #expect(previous == 50_000)
}

@Test func sourceRateCapacityAndChunkTimes() {
    let ring = RingBuffer(sampleRate: 2, channels: 1)
    var out = [Float](repeating: 0, count: 20)
    push(ring, Array(repeating: 1, count: 18), 100)
    push(ring, [2, 3], 200)
    #expect(ring.overflows == 0)
    push(ring, [4], 300)
    #expect(ring.overflows == 1)
    let first = ring.read(into: &out, limit: 17)
    #expect(first.frames == 17 && first.time == 100)
    #expect(ring.read(into: &out, limit: 2).time == 200)
    #expect(Array(out.prefix(2)) == [2, 3])
    #expect(ring.read(into: &out, limit: 1).time == 300)
    #expect(out[0] == 4)
}
