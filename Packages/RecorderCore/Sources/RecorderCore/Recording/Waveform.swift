import AVFoundation

public enum Waveform {
    static func cacheURL(for file: URL) -> URL {
        let name = file.lastPathComponent == "recording.m4a" ? "waveform.json" : file.lastPathComponent + ".waveform.json"
        return file.deletingLastPathComponent().appendingPathComponent(name)
    }

    public static func peaks(for file: URL) async throws -> [Float] {
        let cache = cacheURL(for: file)
        if let data = try? Data(contentsOf: cache), let peaks = try? JSONDecoder().decode([Float].self, from: data),
           peaks.count == 600 { return peaks }
        let peaks = try await read(file, interval: nil, count: 600)
        try Task.checkCancellation()
        try JSONEncoder().encode(peaks).write(to: cache, options: .atomic)
        return peaks
    }

    /// Resolve detail from just the visible audio without replacing the overview cache.
    public static func peaks(for file: URL, in window: WaveformWindow) async throws -> [Float] {
        try await read(file, interval: window.start..<window.end, count: 1_200)
    }

    private static func read(_ file: URL, interval: Range<Double>?, count: Int) async throws -> [Float] {
        try Task.checkCancellation()
        let asset = AVURLAsset(url: file)
        let duration = try await asset.load(.duration).seconds
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        guard duration.isFinite, duration > 0, !tracks.isEmpty else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let reader = try AVAssetReader(asset: asset)
        let start = CMTime(seconds: interval?.lowerBound ?? 0, preferredTimescale: 48_000)
        let end = CMTime(seconds: min(interval?.upperBound ?? duration, duration), preferredTimescale: 48_000)
        guard end > start else { throw CocoaError(.fileReadCorruptFile) }
        if interval != nil { reader.timeRange = CMTimeRange(start: start, end: end) }
        let frames = Int(end.value - start.value)
        let output = AVAssetReaderAudioMixOutput(audioTracks: tracks, audioSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMIsFloatKey: true, AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsNonInterleaved: false, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 1])
        guard reader.canAdd(output) else { throw CocoaError(.fileReadUnknown) }
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? CocoaError(.fileReadUnknown) }
        defer { if reader.status == .reading { reader.cancelReading() } }
        var peaks = [Float](repeating: 0, count: count)
        while let sample = output.copyNextSampleBuffer() {
            try Task.checkCancellation()
            guard let data = sample.dataBuffer, sample.presentationTimeStamp.isNumeric else {
                throw CocoaError(.fileReadCorruptFile)
            }
            // AudioMixOutput is 48 kHz mono. Account for partial buffers on
            // either side of a seek using the actual sample timestamps.
            let first = Int(sample.presentationTimeStamp.convertScale(48_000, method: .default).value - start.value)
            let lower = max(0, -first)
            let upper = min(sample.numSamples, frames - first)
            guard lower < upper else { continue }
            let values = try data.dataBytes()
            try values.withUnsafeBytes { bytes in
                let samples = bytes.bindMemory(to: Float.self)
                guard samples.count >= upper else { throw CocoaError(.fileReadCorruptFile) }
                for i in lower..<upper {
                    let index = (first + i) * count / frames
                    peaks[index] = max(peaks[index], abs(samples[i]))
                }
            }
        }
        guard reader.status == .completed else { throw reader.error ?? CocoaError(.fileReadUnknown) }
        return peaks
    }
}
