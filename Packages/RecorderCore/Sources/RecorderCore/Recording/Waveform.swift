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
        let asset = AVURLAsset(url: file)
        let duration = try await asset.load(.duration).seconds
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        guard duration > 0, !tracks.isEmpty else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderAudioMixOutput(audioTracks: tracks, audioSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMIsFloatKey: true, AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsNonInterleaved: false, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 1])
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? CocoaError(.fileReadUnknown) }
        var peaks = [Float](repeating: 0, count: 600)
        var frame = 0
        while let sample = output.copyNextSampleBuffer() {
            try Task.checkCancellation()
            guard let data = sample.dataBuffer, let format = sample.formatDescription,
                  let info = CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee else {
                throw CocoaError(.fileReadCorruptFile)
            }
            let values = try data.dataBytes()
            values.withUnsafeBytes { bytes in
                let samples = bytes.bindMemory(to: Float.self)
                let channels = Int(info.mChannelsPerFrame)
                for i in 0..<sample.numSamples {
                    let index = min(599, Int(Double(frame + i) * 600 / (duration * info.mSampleRate)))
                    for channel in 0..<channels { peaks[index] = max(peaks[index], abs(samples[i * channels + channel])) }
                }
            }
            frame += sample.numSamples
        }
        guard reader.status == .completed else { throw reader.error ?? CocoaError(.fileReadUnknown) }
        try JSONEncoder().encode(peaks).write(to: cache, options: .atomic)
        return peaks
    }
}
