import AVFAudio
import Foundation

extension RecordingStore {
    /// A finalized pair can reach disk immediately before its manifest update. An incomplete,
    /// nonempty pair is left available for salvage and its number is never reused.
    func reconcile(in folder: URL, meta: SessionMeta) throws -> SessionMeta {
        var recovered = meta
        let names = try fm.contentsOfDirectory(atPath: folder.path)
        var indices = Set<Int>()
        for name in names {
            if name.hasPrefix(".mix-"), name.hasSuffix(".m4a"),
               UUID(uuidString: String(name.dropFirst(5).dropLast(4))) != nil {
                try fm.removeItem(at: folder.appendingPathComponent(name))
                continue
            }
            guard let match = name.wholeMatch(of: /(?:mic|system)-part-([0-9]+)\.m4a/),
                  let index = Int(match.1), index > 0 else { continue }
            let url = folder.appendingPathComponent(name)
            if try url.resourceValues(forKeys: [.fileSizeKey]).fileSize == 0 {
                try fm.removeItem(at: url)
            } else { indices.insert(index) }
        }
        if meta.finalFile == "recording.m4a", let size = meta.finalBytes, size > 0 {
            let final = folder.appendingPathComponent("recording.m4a")
            if let audio = try? AVAudioFile(forReading: final), audio.length > 0,
               Int64(try final.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) == size,
               abs(Double(audio.length) / audio.fileFormat.sampleRate - meta.parts.reduce(0) { $0 + $1.duration }) <= 0.5 {
                for part in meta.parts where indices.contains(part.index) {
                    for source in ["mic", "system"] {
                        let raw = folder.appendingPathComponent(String(format: "%@-part-%03d.m4a", source, part.index))
                        if fm.fileExists(atPath: raw.path) { try fm.removeItem(at: raw) }
                    }
                }
            }
            return meta
        }
        guard meta.finalFile == nil, meta.state == .recording || meta.state == .interrupted else { return meta }
        for index in indices.subtracting(meta.parts.map(\.index)).sorted() {
            let system = String(format: "system-part-%03d.m4a", index)
            let mic = String(format: "mic-part-%03d.m4a", index)
            let sysURL = folder.appendingPathComponent(system)
            guard let s = try? AVAudioFile(forReading: sysURL),
                  let m = try? AVAudioFile(forReading: folder.appendingPathComponent(mic)),
                  s.length == m.length, s.length > 0, s.fileFormat.sampleRate == 48_000,
                  m.fileFormat.sampleRate == 48_000 else { continue }
            let date = try sysURL.resourceValues(forKeys: [.creationDateKey]).creationDate ?? meta.startedAt
            recovered.parts.append(.init(index: index, start: date, duration: Double(s.length) / 48_000,
                                         system: .init(file: system, channels: 2), mic: .init(file: mic, channels: 1)))
        }
        if recovered != meta {
            recovered.parts.sort { $0.index < $1.index }
            try save(recovered, in: folder)
        }
        return recovered
    }
}
