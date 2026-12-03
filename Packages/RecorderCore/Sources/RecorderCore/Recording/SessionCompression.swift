import AVFoundation

enum SessionCompression {
    static func finish(folder: URL, meta: SessionMeta, quality: Settings.Quality) async throws {
        guard !meta.parts.isEmpty, meta.finalFile == nil, meta.state != .recording else { return }
        let store = RecordingStore(root: folder.deletingLastPathComponent())
        var pending = meta
        pending.interrupted = meta.state == .interrupted || meta.interrupted == true
        pending.state = .needsCompression
        try store.update(in: folder) { $0.interrupted = pending.interrupted; $0.state = pending.state }
        let fm = FileManager.default
        let temp = folder.appendingPathComponent(".mix-\(UUID()).m4a")
        defer { try? fm.removeItem(at: temp) }
        let composition = AVMutableComposition()
        var tracks: [AVMutableCompositionTrack] = []
        for _ in 0..<2 {
            guard let track = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
            else { throw CocoaError(.fileWriteUnknown) }
            tracks.append(track)
        }
        var cursor = CMTime.zero
        for part in meta.parts.sorted(by: { $0.index < $1.index }) {
            guard part.index > 0, part.system.file == String(format: "system-part-%03d.m4a", part.index),
                  part.mic.file == String(format: "mic-part-%03d.m4a", part.index) else {
                throw CocoaError(.fileReadCorruptFile)
            }
            let length = CMTime(seconds: part.duration, preferredTimescale: 48_000)
            for (track, file) in zip(tracks, [part.system.file, part.mic.file]) {
                let asset = AVURLAsset(url: folder.appendingPathComponent(file))
                guard let source = try await asset.loadTracks(withMediaType: .audio).first else { throw CocoaError(.fileReadCorruptFile) }
                let range = try await source.load(.timeRange)
                guard range.duration.seconds + 0.001 >= length.seconds else { throw CocoaError(.fileReadCorruptFile) }
                try track.insertTimeRange(CMTimeRange(start: range.start, duration: CMTimeMinimum(range.duration, length)), of: source, at: cursor)
            }
            cursor = cursor + length
        }
        let mix = AVMutableAudioMix()
        mix.inputParameters = tracks.map {
            let p = AVMutableAudioMixInputParameters(track: $0)
            p.setVolume(0.5, at: .zero)
            return p
        }
        let reader = try AVAssetReader(asset: composition)
        let output = AVAssetReaderAudioMixOutput(audioTracks: tracks, audioSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48_000,
            AVNumberOfChannelsKey: quality.channels, AVLinearPCMIsFloatKey: false, AVLinearPCMBitDepthKey: 16])
        output.audioMix = mix
        let writer = try AVAssetWriter(url: temp, fileType: .m4a)
        let input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48_000,
            AVNumberOfChannelsKey: quality.channels, AVEncoderBitRateKey: quality.bitrate])
        guard reader.canAdd(output), writer.canAdd(input) else { throw CocoaError(.fileWriteUnknown) }
        reader.add(output)
        writer.add(input)
        guard writer.startWriting(), reader.startReading() else { throw writer.error ?? reader.error ?? CocoaError(.fileWriteUnknown) }
        writer.startSession(atSourceTime: .zero)
        while reader.status == .reading {
            guard writer.status == .writing else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
            if !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(4)); continue }
            guard let buffer = output.copyNextSampleBuffer() else { break }
            guard input.append(buffer) else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        }
        guard reader.status == .completed else { throw reader.error ?? CocoaError(.fileReadCorruptFile) }
        input.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        let result = try AVAudioFile(forReading: temp)
        let format = result.fileFormat
        guard format.streamDescription.pointee.mFormatID == kAudioFormatMPEG4AAC,
              format.sampleRate == 48_000, format.channelCount == quality.channels,
              abs(Double(result.length) / format.sampleRate - cursor.seconds) <= 0.5,
              result.length > 0, let probe = AVAudioPCMBuffer(pcmFormat: result.processingFormat, frameCapacity: 1024)
        else { throw CocoaError(.fileReadCorruptFile) }
        try result.read(into: probe)
        guard probe.frameLength > 0 else { throw CocoaError(.fileReadCorruptFile) }
        let final = folder.appendingPathComponent("recording.m4a")
        if fm.fileExists(atPath: final.path) { _ = try fm.replaceItemAt(final, withItemAt: temp) }
        else { try fm.moveItem(at: temp, to: final) }
        pending.finalBytes = Int64(try final.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0)
        pending.finalFile = final.lastPathComponent
        pending.state = pending.interrupted == true ? .interrupted : .complete
        try store.update(in: folder) {
            $0.finalFile = pending.finalFile
            $0.finalBytes = pending.finalBytes
            $0.state = pending.state
        }
        for part in meta.parts {
            for track in [part.system, part.mic] { try fm.removeItem(at: folder.appendingPathComponent(track.file)) }
        }
    }
}
