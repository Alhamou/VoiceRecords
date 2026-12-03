import AVFoundation

public enum SessionExport {
    public enum Selection: CaseIterable, Sendable { case both, system, mic }

    public static func write(file: URL, meta: SessionMeta, selection: Selection, to destination: URL) async throws {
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
            ], to: temp)
        } else {
            guard selection == .both else { throw CocoaError(.fileReadUnknown) }
            try fm.copyItem(at: file, to: temp)
        }
        if fm.fileExists(atPath: destination.path) { _ = try fm.replaceItemAt(destination, withItemAt: temp) }
        else { try fm.moveItem(at: temp, to: destination) }
    }
}
