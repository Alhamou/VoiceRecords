import AVFoundation

public enum SessionExport {
    public enum Selection: CaseIterable, Sendable { case both, system, mic }

    public static func write(file: URL, meta: SessionMeta, selection: Selection, to destination: URL,
                             progress: @Sendable (Double) async -> Void = { _ in }) async throws {
        await progress(0)
        try Task.checkCancellation()
        let fm = FileManager.default
        if fm.fileExists(atPath: destination.path) {
            let sourceID = try file.resolvingSymlinksInPath().resourceValues(forKeys: [.fileResourceIdentifierKey])
            let destinationID = try destination.resolvingSymlinksInPath().resourceValues(forKeys: [.fileResourceIdentifierKey])
            if file.standardizedFileURL == destination.standardizedFileURL ||
                sourceID.fileResourceIdentifier?.isEqual(destinationID.fileResourceIdentifier) == true {
                throw CocoaError(.fileWriteFileExists)
            }
        }
        let temp = destination.deletingLastPathComponent().appendingPathComponent(".export-\(UUID()).m4a")
        defer { try? fm.removeItem(at: temp) }
        if let roles = meta.finalTracks {
            let asset = AVURLAsset(url: file)
            let tracks = try await asset.loadTracks(withMediaType: .audio)
            guard roles.count == tracks.count else { throw CocoaError(.fileReadCorruptFile) }
            let selected: [AVAssetTrack]
            switch selection {
            case .both:
                guard roles.contains(.system), roles.contains(.mic) else { throw CocoaError(.fileReadUnknown) }
                selected = tracks
            case .system, .mic:
                guard let index = roles.firstIndex(of: selection == .system ? .system : .mic)
                else { throw CocoaError(.fileReadUnknown) }
                selected = [tracks[index]]
            }
            let channels = meta.finalQuality?.channels ?? 1
            try await AudioRender.render(asset: asset, streams: [
                .init(tracks: selected, channels: channels, bitrate: channels == 2 ? 128_000 : 64_000)
            ], to: temp, progress: progress)
        } else {
            guard selection == .both else { throw CocoaError(.fileReadUnknown) }
            let input = try FileHandle(forReadingFrom: file)
            defer { try? input.close() }
            let size = try input.seekToEnd()
            try input.seek(toOffset: 0)
            guard fm.createFile(atPath: temp.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
            let output = try FileHandle(forWritingTo: temp)
            defer { try? output.close() }
            var copied: UInt64 = 0
            while let data = try input.read(upToCount: 1 << 20), !data.isEmpty {
                try Task.checkCancellation()
                try output.write(contentsOf: data)
                copied += UInt64(data.count)
                await progress(min(0.999, Double(copied) / Double(max(1, size))))
            }
            try output.synchronize()
        }
        try Task.checkCancellation()
        if fm.fileExists(atPath: destination.path) { _ = try fm.replaceItemAt(destination, withItemAt: temp) }
        else { try fm.moveItem(at: temp, to: destination) }
        await progress(1)
    }
}
