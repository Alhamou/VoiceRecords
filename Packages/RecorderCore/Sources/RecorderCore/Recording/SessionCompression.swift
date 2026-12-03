import AVFoundation

enum SessionCompression {
    static func finish(folder: URL, meta: SessionMeta, quality: Settings.Quality,
                       progress: @Sendable (Double) async -> Void = { _ in }) async throws {
        guard !meta.parts.isEmpty, meta.finalFile == nil, meta.state != .recording else { return }
        await progress(0)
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
        let ordered: [SessionMeta.Source] = [.system, .mic]
        let captured = ordered.filter { source in
            meta.parts.contains { (source == .system ? $0.system : $0.mic).captured != false }
        }
        // Preserve the recorded timeline even if neither device was available.
        let sources = captured.isEmpty ? ordered : captured
        for _ in sources {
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
            for (track, role) in zip(tracks, sources) {
                let file = role == .system ? part.system.file : part.mic.file
                let asset = AVURLAsset(url: folder.appendingPathComponent(file))
                guard let source = try await asset.loadTracks(withMediaType: .audio).first else { throw CocoaError(.fileReadCorruptFile) }
                let range = try await source.load(.timeRange)
                guard range.duration.seconds + 0.001 >= length.seconds else { throw CocoaError(.fileReadCorruptFile) }
                try track.insertTimeRange(CMTimeRange(start: range.start, duration: CMTimeMinimum(range.duration, length)), of: source, at: cursor)
            }
            cursor = cursor + length
        }
        let streams = zip(tracks, sources).map { track, source in
            AudioRender.Stream(tracks: [track], channels: source == .system ? quality.channels : 1,
                               bitrate: quality.bitrate(for: source))
        }
        try await AudioRender.render(asset: composition, streams: streams, to: temp, progress: progress)
        let result = AVURLAsset(url: temp)
        let encoded = try await result.loadTracks(withMediaType: .audio)
        guard encoded.count == streams.count else { throw CocoaError(.fileReadCorruptFile) }
        for (track, stream) in zip(encoded, streams) {
            let range = try await track.load(.timeRange)
            let formats = try await track.load(.formatDescriptions)
            guard let format = formats.first?.audioStreamBasicDescription,
                  format.mFormatID == kAudioFormatMPEG4AAC, format.mSampleRate == 48_000,
                  format.mChannelsPerFrame == stream.channels, try await track.load(.isEnabled),
                  abs(range.duration.seconds - cursor.seconds) <= 0.5 else { throw CocoaError(.fileReadCorruptFile) }
            let probe = try AVAssetReader(asset: result)
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: [AVFormatIDKey: kAudioFormatLinearPCM])
            probe.add(output)
            guard probe.startReading(), let sample = output.copyNextSampleBuffer(), sample.numSamples > 0
            else { throw probe.error ?? CocoaError(.fileReadCorruptFile) }
            probe.cancelReading()
        }
        let final = folder.appendingPathComponent("recording.m4a")
        if fm.fileExists(atPath: final.path) { _ = try fm.replaceItemAt(final, withItemAt: temp) }
        else { try fm.moveItem(at: temp, to: final) }
        pending.finalBytes = Int64(try final.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0)
        pending.finalFile = final.lastPathComponent
        pending.state = pending.interrupted == true ? .interrupted : .complete
        try store.update(in: folder) {
            $0.finalFile = pending.finalFile
            $0.finalQuality = quality
            $0.finalTracks = sources
            $0.finalBytes = pending.finalBytes
            $0.state = pending.state
        }
        for part in meta.parts {
            for track in [part.system, part.mic] { try fm.removeItem(at: folder.appendingPathComponent(track.file)) }
        }
        await progress(1)
    }
}
