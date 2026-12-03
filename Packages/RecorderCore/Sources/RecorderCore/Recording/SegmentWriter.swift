import AVFAudio
import Foundation

// One converter per capture generation, kept across drains and segment rolls.
final class PCMConverter {
    let native: AVAudioFormat
    let output: AVAudioFormat
    private let converter: AVAudioConverter
    private var inputFrames = 0
    private var outputFrames = 0
    init(rate: Double, channels: Int, outputChannels: Int) throws {
        guard let native = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate,
                                         channels: UInt32(channels), interleaved: true),
              let output = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: UInt32(outputChannels)),
              let converter = AVAudioConverter(from: native, to: output) else { throw CocoaError(.coderInvalidValue) }
        self.native = native
        self.output = output
        self.converter = converter
        converter.downmix = true
        converter.primeMethod = .none
    }

    func convert(_ samples: [Float]?) throws -> [Float] {
        var pending: AVAudioPCMBuffer?
        if let samples {
            let count = samples.count / Int(native.channelCount)
            guard count > 0 else { return [] }
            inputFrames += count
            let buffer = AVAudioPCMBuffer(pcmFormat: native, frameCapacity: UInt32(count))!
            buffer.frameLength = UInt32(count)
            samples.withUnsafeBytes { data in
                buffer.mutableAudioBufferList.pointee.mBuffers.mData!.copyMemory(from: data.baseAddress!, byteCount: data.count)
            }
            pending = buffer
        }
        var result: [Float] = []
        let buffer = AVAudioPCMBuffer(pcmFormat: output, frameCapacity: 8192)!
        while true {
            var error: NSError?
            let status = converter.convert(to: buffer, error: &error) { _, state in
                if let next = pending {
                    pending = nil
                    state.pointee = .haveData
                    return next
                }
                state.pointee = samples == nil ? .endOfStream : .noDataNow
                return nil
            }
            if let error { throw error }
            guard status != .error else { throw CocoaError(.coderInvalidValue) }
            for frame in 0..<Int(buffer.frameLength) {
                for channel in 0..<Int(output.channelCount) { result.append(buffer.floatChannelData![channel][frame]) }
            }
            if status != .haveData || buffer.frameLength == 0 {
                // End-of-stream may include the resampling filter tail beyond the source duration.
                let expected = Int((Double(inputFrames) * output.sampleRate / native.sampleRate).rounded())
                let channels = Int(output.channelCount)
                let usable = min(result.count / channels, max(0, expected - outputFrames))
                result.removeLast(result.count - usable * channels)
                outputFrames += usable
                return result
            }
        }
    }
}

final class SegmentWriter {
    private let file: AVAudioFile
    init(url: URL, channels: Int, bitrate: Int) throws {
        file = try AVAudioFile(forWriting: url, settings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48_000,
            AVNumberOfChannelsKey: channels, AVEncoderBitRateKey: bitrate
        ], commonFormat: .pcmFormatFloat32, interleaved: false)
    }
    func write(_ samples: [Float]) throws {
        let channels = Int(file.processingFormat.channelCount)
        let frames = samples.count / channels
        guard frames > 0 else { return }
        let pcm = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: UInt32(frames))!
        pcm.frameLength = pcm.frameCapacity
        for channel in 0..<channels {
            for frame in 0..<frames { pcm.floatChannelData![channel][frame] = samples[frame * channels + channel] }
        }
        try file.write(from: pcm)
    }
    func close() { file.close() }
}
