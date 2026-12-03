import Foundation

// The manifest only indexes finalized pairs. A crash can leave an unindexed
// partial pair on disk, which remains available for manual salvage.
final class SessionFiles {
    let store: RecordingStore
    let settings: Settings
    private(set) var meta: SessionMeta
    let folder: URL
    private var part: SessionMeta.Part?
    private var system: SegmentWriter?
    private var mic: SegmentWriter?
    private var frames = 0

    init(store: RecordingStore, settings: Settings, date: Date) throws {
        self.store = store
        self.settings = settings
        (folder, meta) = try store.open(at: date)
    }

    init(store: RecordingStore, settings: Settings, folder: URL, meta: SessionMeta) {
        self.store = store
        self.settings = settings
        self.folder = folder
        self.meta = meta
    }
    var duration: Double { meta.parts.reduce(Double(frames) / 48_000) { $0 + $1.duration } }

    func write(_ block: AudioBlock, at date: Date, output: SessionMeta.Device?,
               input: SessionMeta.Device?, changes: [SessionMeta.Change], apps: Set<SessionMeta.App>) throws {
        if part == nil {
            var index = (meta.parts.last?.index ?? 0) + 1
            let existing = try FileManager.default.contentsOfDirectory(atPath: folder.path)
            while ["mic", "system"].contains(where: { existing.contains(String(format: "%@-part-%03d.m4a", $0, index)) }) {
                index += 1
            }
            func track(_ name: String, _ channels: Int, _ device: SessionMeta.Device?) -> SessionMeta.Track {
                .init(file: String(format: "%@-part-%03d.m4a", name, index), deviceName: device?.deviceName,
                      deviceUID: device?.deviceUID, channels: channels)
            }
            let pair = SessionMeta.Part(index: index, start: date, duration: 0,
                                        system: track("system", 2, output), mic: track("mic", 1, input))
            system = try SegmentWriter(url: folder.appendingPathComponent(pair.system.file), channels: 2, bitrate: settings.systemBitrate)
            mic = try SegmentWriter(url: folder.appendingPathComponent(pair.mic.file), channels: 1, bitrate: settings.micBitrate)
            part = pair
        }
        if meta.micDeviceChanges.isEmpty || meta.micDeviceChanges.last?.device != input {
            meta.micDeviceChanges.append(.init(time: date, device: input))
        }
        meta.micDeviceChanges += changes
        for app in apps where !meta.audibleApps.contains(app) { meta.audibleApps.append(app) }
        try system!.write(block.system)
        try mic!.write(block.mic)
        let systemPeak = LevelMeter(block.system).peak, micPeak = LevelMeter(block.mic).peak
        part!.system.captured = part!.system.captured == true || output != nil || systemPeak.isFinite
        part!.mic.captured = part!.mic.captured == true || input != nil || micPeak.isFinite
        if systemPeak.isFinite { part!.system.peakDb = max(part!.system.peakDb ?? -.infinity, systemPeak) }
        if micPeak.isFinite { part!.mic.peakDb = max(part!.mic.peakDb ?? -.infinity, micPeak) }
        frames += block.frames
    }

    func rename(_ title: String) throws {
        meta.title = title
        try store.save(meta, in: folder)
    }

    func roll() throws {
        system?.close()
        mic?.close()
        system = nil
        mic = nil
        if var part {
            part.duration = Double(frames) / 48_000
            meta.parts.append(part)
            self.part = nil
            frames = 0
        }
        try store.save(meta, in: folder)
    }
    func close() throws {
        try roll()
        meta.state = .needsCompression
        meta.endedAt = meta.parts.last.map { $0.start.addingTimeInterval($0.duration) } ?? meta.startedAt
        try store.save(meta, in: folder)
    }
}
