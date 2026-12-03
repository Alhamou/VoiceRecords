import AVFoundation

public enum Waveform {
    public static func peaks(for file: URL) async throws -> [Float] {
        let cache = file.deletingLastPathComponent().appendingPathComponent("waveform.json")
        if let data = try? Data(contentsOf: cache), let peaks = try? JSONDecoder().decode([Float].self, from: data),
           peaks.count == 600 { return peaks }
        let asset = AVURLAsset(url: file)
        let duration = try await asset.load(.duration).seconds
        guard duration > 0, let track = try await asset.loadTracks(withMediaType: .audio).first else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMIsFloatKey: true, AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsNonInterleaved: false])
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
