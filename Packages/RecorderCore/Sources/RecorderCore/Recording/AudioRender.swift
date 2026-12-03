import AVFoundation

/// Each stream becomes one enabled AAC track. A stream may mix multiple source tracks.
enum AudioRender {
    struct Stream {
        let tracks: [AVAssetTrack]
        let channels: Int
        let bitrate: Int
    }

    static func render(asset: AVAsset, streams: [Stream], to url: URL) async throws {
        let reader = try AVAssetReader(asset: asset)
        let writer = try AVAssetWriter(url: url, fileType: .m4a)
        var pipes: [(AVAssetReaderAudioMixOutput, AVAssetWriterInput, Bool)] = []
        for stream in streams {
            let output = AVAssetReaderAudioMixOutput(audioTracks: stream.tracks, audioSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48_000,
                AVNumberOfChannelsKey: stream.channels, AVLinearPCMIsFloatKey: true,
                AVLinearPCMBitDepthKey: 32, AVLinearPCMIsNonInterleaved: false])
            let mixed = stream.tracks.count > 1
            if mixed {
                let mix = AVMutableAudioMix()
                mix.inputParameters = stream.tracks.map {
                    let parameter = AVMutableAudioMixInputParameters(track: $0)
                    parameter.setVolume(pow(10, -3.0 / 20), at: .zero)
                    return parameter
                }
                output.audioMix = mix
            }
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48_000,
                AVNumberOfChannelsKey: stream.channels, AVEncoderBitRateKey: stream.bitrate])
            input.marksOutputTrackAsEnabled = true
            guard reader.canAdd(output), writer.canAdd(input) else { throw CocoaError(.fileWriteUnknown) }
            reader.add(output)
            writer.add(input)
            pipes.append((output, input, mixed))
        }
        guard writer.startWriting(), reader.startReading() else { throw writer.error ?? reader.error ?? CocoaError(.fileWriteUnknown) }
        writer.startSession(atSourceTime: .zero)
        while !pipes.isEmpty {
            try Task.checkCancellation()
            guard writer.status == .writing else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
            var advanced = false
            for i in pipes.indices.reversed() {
                let (output, input, mixed) = pipes[i]
                guard input.isReadyForMoreMediaData else { continue }
                advanced = true
                if let sample = output.copyNextSampleBuffer() {
                    if mixed { try limit(sample) }
                    guard input.append(sample) else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
                } else {
                    input.markAsFinished()
                    pipes.remove(at: i)
                }
            }
            if !advanced { try await Task.sleep(for: .milliseconds(4)) }
        }
        guard reader.status == .completed else { throw reader.error ?? CocoaError(.fileReadCorruptFile) }
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
    }

    /// Preserve quiet samples and smoothly approach full scale above the knee.
    private static func limit(_ sample: CMSampleBuffer) throws {
        guard let block = sample.dataBuffer else { throw CocoaError(.fileReadCorruptFile) }
        var bytes = try block.dataBytes()
        try bytes.withUnsafeMutableBytes { raw in
            let samples = raw.bindMemory(to: Float.self)
            for i in samples.indices {
                let value = samples[i]
                let excess = abs(value) - 0.85
                if excess > 0 {
                    samples[i] = copysign(0.85 + 0.15 * excess / (0.15 + excess), value)
                }
            }
            guard let base = raw.baseAddress,
                  CMBlockBufferReplaceDataBytes(with: base, blockBuffer: block, offsetIntoDestination: 0,
                                                dataLength: raw.count) == noErr else { throw CocoaError(.fileWriteUnknown) }
        }
    }
}
