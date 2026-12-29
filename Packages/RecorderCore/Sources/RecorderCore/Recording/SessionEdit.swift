import AVFoundation

public enum SessionEdit {
    public enum Result: Sendable { case saved, originalKeptInFolder }

    enum EditError: LocalizedError {
        case invalidRange, changed
        var errorDescription: String? {
            switch self {
            case .invalidRange: "Select a shorter section and leave at least 0.05 seconds of audio."
            case .changed: "This recording changed during editing. Select the section again."
            }
        }
    }

    /// Publish a verified file by switching the manifest atomically. The old file
    /// stays playable until that succeeds, including on cancellation or disk errors.
    public static func remove(_ selection: Range<Double>, from folder: URL, meta: SessionMeta,
                              trash: @Sendable (URL) throws -> Void = {
                                  try FileManager.default.trashItem(at: $0, resultingItemURL: nil)
                              },
                              progress: @Sendable (Double) async -> Void = { _ in }) async throws -> Result {
        guard meta.state == .complete || meta.state == .interrupted,
              let name = meta.finalFile, name == "recording.m4a" ||
                (name.hasPrefix("recording-") && name.hasSuffix(".m4a") &&
                 UUID(uuidString: String(name.dropFirst(10).dropLast(4))) != nil)
        else { throw CocoaError(.fileReadCorruptFile) }
        let file = folder.appendingPathComponent(name)
        let info = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard info.isRegularFile == true, info.isSymbolicLink != true else { throw CocoaError(.fileReadCorruptFile) }
        await progress(0)
        try Task.checkCancellation()
        let asset = AVURLAsset(url: file)
        let duration = try await asset.load(.duration)
        guard duration.seconds.isFinite, selection.lowerBound >= 0, selection.upperBound <= duration.seconds,
              !selection.isEmpty else { throw EditError.invalidRange }
        let start = CMTime(seconds: selection.lowerBound, preferredTimescale: 48_000)
        let end = CMTimeMinimum(duration, CMTime(seconds: selection.upperBound, preferredTimescale: 48_000))
        let remaining = duration - (end - start)
        guard end > start, remaining.seconds >= 0.05 else { throw EditError.invalidRange }

        let sources = try await asset.loadTracks(withMediaType: .audio)
        guard !sources.isEmpty, sources.count == (meta.finalTracks?.count ?? 1) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let composition = AVMutableComposition()
        var streams: [AudioRender.Stream] = []
        for (index, source) in sources.enumerated() {
            guard let track = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid),
                  let format = try await source.load(.formatDescriptions).first?.audioStreamBasicDescription,
                  (1...2).contains(format.mChannelsPerFrame) else { throw CocoaError(.fileReadCorruptFile) }
            if start > .zero {
                try track.insertTimeRange(CMTimeRange(start: .zero, end: start), of: source, at: .zero)
            }
            if end < duration {
                try track.insertTimeRange(CMTimeRange(start: end, end: duration), of: source, at: start)
            }
            let channels = Int(format.mChannelsPerFrame)
            let bitrate = meta.finalTracks.map { (meta.finalQuality ?? .balanced).bitrate(for: $0[index]) }
            streams.append(.init(tracks: [track], channels: channels, bitrate: bitrate ?? (channels == 2 ? 128_000 : 64_000)))
        }

        let edited = folder.appendingPathComponent("recording-\(UUID()).m4a")
        var published = false
        defer { if !published { try? FileManager.default.removeItem(at: edited) } }
        try await AudioRender.render(asset: composition, streams: streams, to: edited, progress: progress)
        try await AudioRender.verify(edited, streams: streams, expectedDuration: remaining.seconds, tolerance: 0.05)
        let bytes = try edited.resourceValues(forKeys: [.fileSizeKey]).fileSize
        let length = try await AVURLAsset(url: edited).load(.duration).seconds
        try Task.checkCancellation()
        let store = RecordingStore(root: folder.deletingLastPathComponent())
        try store.update(in: folder) { current in
            guard current.id == meta.id, current.finalFile == name, current.state == meta.state else {
                throw EditError.changed
            }
            current.finalFile = edited.lastPathComponent
            current.finalBytes = bytes.map(Int64.init)
            current.editedDuration = length
        }
        published = true
        try? FileManager.default.removeItem(at: Waveform.cacheURL(for: file))
        let result: Result
        do {
            try trash(file)
            result = .saved
        } catch {
            result = .originalKeptInFolder
        }
        await progress(1)
        return result
    }
}
