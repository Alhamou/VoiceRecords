import AVFAudio
import Foundation
import Testing
@testable import RecorderCore

private func temp() throws -> URL {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return folder
}

@Test func manualRecoveryAndDurations() throws {
    let folder = try temp()
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = folder.appendingPathComponent("state.json")
    var state = ManualSession()
    state.start(folder: folder, boot: "first")
    try state.save(to: file)
    state = try ManualSession.load(from: file, boot: "first")
    #expect(state.state == .recording && state.sessionID == folder.lastPathComponent)
    #expect(try ManualSession.load(from: file, boot: "second").state == .idle)
    let date = Date()
    state.pause(at: date)
    #expect(state.state == .paused)
    state.resume(at: date.addingTimeInterval(7))
    #expect(state.pausedDuration(at: date.addingTimeInterval(15)) == 7)
    state.stop()
    #expect(state.state == .idle && state.sessionID == nil)
}

@Test func segmentRoll() {
    var settings = Settings()
    settings.maxSegmentMinutes = 7 / (60 * 48_000.0)
    let recorder = SessionRecorder(settings: settings)
    let values = (0..<24).map(Float.init)
    let block = AudioBlock(start: 0, system: values.flatMap { [$0, -$0] }, mic: values)
    var segments: [[Float]] = [[]]
    for event in recorder.process(block) {
        switch event {
        case .roll: segments.append([])
        case .audio(let audio): segments[segments.count-1] += audio.mic
        }
    }
    #expect(segments.map(\.count) == [7, 7, 7, 3])
    #expect(segments.flatMap { $0 } == values)

}

@Test func alignment() {
    var timeline = SampleTimeline(channels: 1)
    timeline.append(start: 98, samples: [0,1,2,3,4])
    timeline.append(start: 105, samples: [5,6,7])
    #expect(timeline.take(start: 100, frames: 6) == [2,3,4,0,0,5])
    #expect(timeline.take(start: 106, frames: 3) == [6,7,0])
}

@Test(arguments: [24_000, 44_100, 48_000]) func encodedDuration(rate: Int) throws {
    let folder = try temp()
    defer { try? FileManager.default.removeItem(at: folder) }
    for channels in [1,2] {
        let file = folder.appendingPathComponent("audio-\(channels).m4a")
        let writer = try SegmentWriter(url: file, channels: channels, bitrate: channels == 1 ? 64_000 : 96_000)
        let converter = try PCMConverter(rate: Double(rate), channels: channels, outputChannels: channels)
        var total = 0
        for _ in 0..<10 {
            let pcm = try converter.convert(Array(repeating: 0.2, count: channels * rate / 10))
            total += pcm.count / channels
            try writer.write(pcm)
        }
        let tail = try converter.convert(nil)
        total += tail.count / channels
        try writer.write(tail)
        writer.close()
        #expect(total == 48_000)
        let result = try AVAudioFile(forReading: file)
        #expect(result.length == 48_000)
        #expect(result.fileFormat.sampleRate == 48_000)
    }
}

@Test func recoveryAndRetention() throws {
    let folder = try temp()
    defer { try? FileManager.default.removeItem(at: folder) }
    let store = RecordingStore(root: folder)
    let now = Date()
    let (dir, initial) = try store.open(at: now.addingTimeInterval(-100_000))
    var meta = initial
    let track = SessionMeta.Track(file: "mic-part-001.m4a", channels: 1)
    meta.parts = [.init(index: 1, start: meta.startedAt, duration: 60, system: track, mic: track)]
    meta.micDeviceChanges = [.init(time: meta.startedAt, device: .init(deviceName: "USB", deviceUID: "usb", sampleRate: 44_100))]
    meta.audibleApps = [.init(bundleID: "test", name: "test")]
    try store.save(meta, in: dir)
    #expect(try store.sessions().first?.1 == meta)
    try store.recover()
    let recovered = try #require(store.sessions().first?.1)
    #expect(recovered.state == .interrupted)
    #expect(recovered.endedAt == meta.startedAt.addingTimeInterval(60))
    var settings = Settings()
    settings.retentionDays = 1
    let (fresh, original) = try store.open(at: now)
    var recent = original
    recent.state = .complete
    try store.save(recent, in: fresh)
    let (star, saved) = try store.open(at: now.addingTimeInterval(-200_000))
    var starred = saved
    starred.state = .complete
    starred.starred = true
    try store.save(starred, in: star)
    var removed: [URL] = []
    let manager = RetentionManager(store: store)
    try manager.run(now: now, settings: settings) { removed.append($0) }
    #expect(removed.map(\.lastPathComponent) == [meta.id])
    settings.maxStorageGB = 1e-9   // a few bytes: everything unstarred is over the limit
    removed = []
    try manager.run(now: now, settings: settings) { removed.append($0) }
    #expect(removed.map(\.lastPathComponent) == [meta.id, recent.id])
    // 0 means "no limit": nothing may be deleted.
    settings.maxStorageGB = 0
    settings.retentionDays = 0
    removed = []
    try manager.run(now: now, settings: settings) { removed.append($0) }
    #expect(removed.isEmpty)
    #expect(RetentionManager.lowDisk(1_999_999_999))
}

@Test func micSelection() {
    let devices = [InputDevice(id: 1, uid: "bt", name: "", transport: .bluetooth),
                   InputDevice(id: 2, uid: "usb", name: "", transport: .usb),
                   InputDevice(id: 3, uid: "mac", name: "", transport: .builtIn),
                   InputDevice(id: 4, uid: "virtual", name: "", transport: .virtual)]
    var settings = Settings()
    func pick(_ id: UInt32, _ calls: [UInt32]) -> UInt32? {
        MicCapture.select(devices: devices, defaultID: id, calls: calls, settings: settings)?.id
    }
    #expect(pick(1, []) == 2)
    #expect(pick(2, [1]) == 1)
    #expect(pick(1, [4]) == 1)
    settings.preferredMicUID = "mac"
    #expect(pick(1, []) == 3)
    settings.bluetoothMic = .always
    #expect(pick(1, []) == 1)
    settings.bluetoothMic = .never
    #expect(pick(1, [1]) == 3)
}

@Test func partialSettings() throws {
    let folder = try temp()
    defer { try? FileManager.default.removeItem(at: folder) }
    let url = folder.appendingPathComponent("settings.json")
    #expect(try Settings.load(from: url).bluetoothMic == .duringCallsOnly)
    try Data(#"{"tapClock":"defaultOutput"}"#.utf8).write(to: url)
    let loaded = try Settings.load(from: url)
    #expect(loaded.tapClock == .defaultOutput && loaded.quality == .balanced)
}

@Test func resumeIntoNewPart() throws {
    let root = try temp()
    defer { try? FileManager.default.removeItem(at: root) }
    let store = RecordingStore(root: root)
    let date = Date()
    let first = try SessionFiles(store: store, settings: Settings(), date: date)
    let silence = AudioBlock(start: 0, system: Array(repeating: 0, count: 9600),
                             mic: Array(repeating: 0, count: 4800))
    try first.write(silence, at: date, output: nil, input: nil, changes: [], apps: [])
    try first.roll()
    try Data([1]).write(to: first.folder.appendingPathComponent("mic-part-002.m4a"))
    try store.recover(except: first.meta.id)
    let (folder, meta) = try #require(store.sessions().first)
    let reopened = SessionFiles(store: store, settings: Settings(), folder: folder, meta: meta)
    try reopened.write(silence, at: date.addingTimeInterval(12), output: nil, input: nil, changes: [], apps: [])
    try reopened.close()
    #expect(reopened.meta.parts.map(\.index) == [1, 3])
    #expect(reopened.duration == 0.2)
}

@Test(arguments: Settings.Quality.allCases) func finalCompression(quality: Settings.Quality) async throws {
    let root = try temp()
    defer { try? FileManager.default.removeItem(at: root) }
    let store = RecordingStore(root: root)
    let date = Date()
    let files = try SessionFiles(store: store, settings: Settings(), date: date)
    var seed: UInt32 = 42
    for second in 0..<10 {
        let mic = (0..<48_000).map { Float(sin(2 * Double.pi * 440 * Double($0) / 48_000)) * 0.25 }
        let system = (0..<96_000).map { _ -> Float in
            seed = seed &* 1664525 &+ 1013904223
            return (Float(seed) / Float(UInt32.max) - 0.5) * 0.1
        }
        try files.write(AudioBlock(start: second * 48_000, system: system, mic: mic),
                        at: date.addingTimeInterval(Double(second)), output: nil, input: nil, changes: [], apps: [])
        if second == 4 { try files.roll() }
    }
    try files.close()
    try await SessionCompression.finish(folder: files.folder, meta: files.meta, quality: quality)
    let meta = try #require(store.browse().first?.meta)
    let final = try AVAudioFile(forReading: files.folder.appendingPathComponent("recording.m4a"))
    #expect(final.fileFormat.streamDescription.pointee.mFormatID == kAudioFormatMPEG4AAC)
    #expect(final.fileFormat.channelCount == quality.channels && final.fileFormat.sampleRate == 48_000)
    #expect(abs(Double(final.length) / 48_000 - 10) <= 0.5)
    let bytes = try #require(meta.finalBytes)
    if quality == .balanced { #expect(bytes > 0 && bytes < 120_000) }
    #expect(meta.state == .complete)
    #expect(try FileManager.default.contentsOfDirectory(atPath: files.folder.path).sorted() == ["meta.json", "recording.m4a"])
    let peaks = try await Waveform.peaks(for: files.folder.appendingPathComponent("recording.m4a"))
    #expect(peaks.count == 600 && peaks.allSatisfy { $0 > 0 })
    #expect(try await Waveform.peaks(for: files.folder.appendingPathComponent("recording.m4a")) == peaks)
}

@Test func launchCleanupAndCompressionRetry() async throws {
    #expect(!(try ManualSession.bootID()).isEmpty)
    let root = try temp()
    defer { try? FileManager.default.removeItem(at: root) }
    let store = RecordingStore(root: root)
    let files = try SessionFiles(store: store, settings: Settings(), date: Date())
    let empty = files.folder.appendingPathComponent("mic-part-002.m4a")
    try Data().write(to: empty)
    let samples = [Float](repeating: 0.1, count: 4800)
    try files.write(AudioBlock(start: 0, system: samples + samples, mic: samples), at: Date(),
                    output: nil, input: nil, changes: [], apps: [])
    let beforeRoll = files.meta
    try files.roll()
    try store.save(beforeRoll, in: files.folder)
    try store.recover()
    let meta = try #require(store.browse().first?.meta)
    #expect(meta.state == .interrupted && meta.parts.count == 1)
    #expect(!FileManager.default.fileExists(atPath: empty.path))
    let mic = files.folder.appendingPathComponent("mic-part-001.m4a")
    let data = try Data(contentsOf: mic)
    try Data([0]).write(to: mic)
    await #expect(throws: (any Error).self) {
        try await SessionCompression.finish(folder: files.folder, meta: meta, quality: .balanced)
    }
    let pending = try #require(store.browse().first?.meta)
    #expect(pending.state == .needsCompression)
    #expect(FileManager.default.fileExists(atPath: files.folder.appendingPathComponent("system-part-001.m4a").path))
    try data.write(to: mic)
    try await SessionCompression.finish(folder: files.folder, meta: pending, quality: .balanced)
    #expect(store.browse().first?.meta.state == .interrupted)
}
