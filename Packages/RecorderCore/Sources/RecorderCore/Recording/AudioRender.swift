import AVFoundation

/// Each stream becomes one enabled AAC track. A stream may mix multiple source tracks.
enum AudioRender {
    struct Stream {
        let tracks: [AVAssetTrack]
        let channels: Int
        let bitrate: Int
    }

    static func render(asset: AVAsset, streams: [Stream], to url: URL,
                       progress: @Sendable (Double) async -> Void) async throws {
        let duration = try await asset.load(.duration).seconds
        guard duration.isFinite, duration > 0 else { throw CocoaError(.fileReadCorruptFile) }
        let reader = try AVAssetReader(asset: asset)
        let writer = try AVAssetWriter(url: url, fileType: .m4a)
        defer {
            if reader.status == .reading { reader.cancelReading() }
            if writer.status == .writing { writer.cancelWriting() }
        }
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
        var processedFrames = 0
        let totalFrames = duration * 48_000 * Double(streams.count)
        var lastProgress = 0.0
        var lastUpdate = ContinuousClock.now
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
                    processedFrames += sample.numSamples
                } else {
                    input.markAsFinished()
                    pipes.remove(at: i)
                }
            }
            // Each output is 48 kHz PCM. Count frames across all writer inputs so a
            // faster track cannot report completion while another is still draining.
            let fraction = min(Double(processedFrames) / totalFrames, 0.999)
            if fraction > lastProgress && (fraction - lastProgress >= 0.01 || lastUpdate.duration(to: .now) >= .milliseconds(200)) {
                await progress(fraction)
                lastProgress = fraction
                lastUpdate = .now
            }
            if !advanced { try await Task.sleep(for: .milliseconds(4)) }
        }
        guard reader.status == .completed else { throw reader.error ?? CocoaError(.fileReadCorruptFile) }
        try Task.checkCancellation()
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
    }

    static func verify(_ url: URL, streams: [Stream], expectedDuration: Double, tolerance: Double) async throws {
        let result = AVURLAsset(url: url)
        let encoded = try await result.loadTracks(withMediaType: .audio)
        guard encoded.count == streams.count else { throw CocoaError(.fileReadCorruptFile) }
        for (track, stream) in zip(encoded, streams) {
            let range = try await track.load(.timeRange)
            let formats = try await track.load(.formatDescriptions)
            guard let format = formats.first?.audioStreamBasicDescription,
                  format.mFormatID == kAudioFormatMPEG4AAC, format.mSampleRate == 48_000,
                  format.mChannelsPerFrame == stream.channels, try await track.load(.isEnabled),
                  abs(range.duration.seconds - expectedDuration) <= tolerance else { throw CocoaError(.fileReadCorruptFile) }
            let probe = try AVAssetReader(asset: result)
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: [AVFormatIDKey: kAudioFormatLinearPCM])
            probe.add(output)
            guard probe.startReading(), let sample = output.copyNextSampleBuffer(), sample.numSamples > 0
            else { throw probe.error ?? CocoaError(.fileReadCorruptFile) }
            probe.cancelReading()
        }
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
