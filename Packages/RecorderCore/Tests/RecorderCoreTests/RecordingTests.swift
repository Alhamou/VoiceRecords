import AVFoundation
import Foundation
import Testing
@testable import RecorderCore

private func temp() throws -> URL {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return folder
}

@Test func automaticAndCustomRecordingTitles() {
    let date = Date()
    var meta = SessionMeta(id: "title", startedAt: date, appVersion: "test")
    #expect(meta.hasDefaultTitle)
    meta.title = meta.displayTitle
    #expect(meta.hasDefaultTitle)
    meta.title = "Recording my notes"
    #expect(!meta.hasDefaultTitle)
    #expect(meta.displayTitle == "Recording my notes")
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
    #expect(loaded.menuBarIcon == .signal)
    var next = loaded
    for icon in Settings.MenuBarIcon.allCases {
        next.menuBarIcon = icon
        try next.save(to: url)
        #expect(try Settings.load(from: url) == next)
        var snapshot = RecorderStatus()
        snapshot.menuBarIcon = icon
        let data = try JSONEncoder().encode(snapshot)
        #expect(try JSONDecoder().decode(RecorderStatus.self, from: data).menuBarIcon == icon)
    }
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

private actor ProgressHistory {
    var values: [Double] = []
    func record(_ fraction: Double) { values.append(fraction) }
    func checkCompleted() {
        #expect(values.first == 0 && values.last == 1)
        #expect(values.contains { $0 > 0 && $0 < 1 })
        #expect(values == values.sorted())
    }
}

// AVFoundation can stall when many multi-track readers start at once.
@Suite(.serialized)
struct AudioFileTests {
    @Test(arguments: Settings.Quality.allCases) func finalCompression(quality: Settings.Quality) async throws {
        let root = try temp()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = RecordingStore(root: root)
        let date = Date()
        let files = try SessionFiles(store: store, settings: Settings(), date: date)
        var seed: UInt32 = 42
        for second in 0..<10 {
            let mic = (0..<48_000).map { Float(sin(2 * Double.pi * 440 * Double($0) / 48_000)) * (second == 2 ? 0 : 0.25) }
            let system = (0..<96_000).map { _ -> Float in
                seed = seed &* 1664525 &+ 1013904223
                return (Float(seed) / Float(UInt32.max) - 0.5) * (second == 7 ? 0 : 0.1)
            }
            try files.write(AudioBlock(start: second * 48_000, system: system, mic: mic),
                            at: date.addingTimeInterval(Double(second)), output: nil, input: nil, changes: [], apps: [])
            if second == 4 { try files.roll() }
        }
        try files.close()
        let compression = ProgressHistory()
        try await SessionCompression.finish(folder: files.folder, meta: files.meta, quality: quality) {
            await compression.record($0)
        }
        await compression.checkCompleted()
        let meta = try #require(store.browse().first?.meta)
        let file = files.folder.appendingPathComponent("recording.m4a")
        #expect(meta.finalTracks == [.system, .mic])
        let tracks = try await AVURLAsset(url: file).loadTracks(withMediaType: .audio)
        #expect(tracks.count == 2)
        for (index, track) in tracks.enumerated() {
            #expect(try await track.load(.isEnabled))
            try await checkTrack(track, channels: index == 0 ? quality.channels : 1, duration: 10)
        }
        let preview = try await SessionEdit.preview(4.25..<6.75, file: file, meta: meta)
        #expect(preview.startTime == 1.25)
        #expect(preview.originalTime(at: 4.25) == 6.75)
        #expect(abs(preview.duration - 7.5) < 0.05)
        let bytes = try #require(meta.finalBytes)
        if quality == .balanced { #expect(bytes > 0 && bytes < 140_000) }
        #expect(meta.state == .complete)
        #expect(try FileManager.default.contentsOfDirectory(atPath: files.folder.path).sorted() == ["meta.json", "recording.m4a"])
        for selection in SessionExport.Selection.allCases {
            let destination = root.appendingPathComponent("export.m4a")
            let export = ProgressHistory()
            try await SessionExport.write(file: file, meta: meta, selection: selection, to: destination) {
                await export.record($0)
            }
            await export.checkCompleted()
            let exported = try await AVURLAsset(url: destination).loadTracks(withMediaType: .audio)
            #expect(exported.count == 1)
            try await checkTrack(try #require(exported.first), channels: quality.channels, duration: 10)
            // At 2 s only the system sounds. At 7 s only the microphone sounds.
            let audio = try AVAudioFile(forReading: destination)
            let buffer = try #require(AVAudioPCMBuffer(pcmFormat: audio.processingFormat, frameCapacity: 4096))
            for second in [2, 7] {
                audio.framePosition = AVAudioFramePosition(second * 48_000 + 4096)
                try audio.read(into: buffer)
                let samples = UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength))
                let audible = samples.contains { abs($0) > 0.003 }
                #expect(audible == (selection == .both || selection == (second == 2 ? .system : .mic)))
            }
        }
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

    private func checkTrack(_ track: AVAssetTrack, channels: Int, duration: Double) async throws {
        let formats = try await track.load(.formatDescriptions)
        let format = try #require(formats.first?.audioStreamBasicDescription)
        #expect(format.mFormatID == kAudioFormatMPEG4AAC)
        #expect(format.mChannelsPerFrame == channels && format.mSampleRate == 48_000)
        let range = try await track.load(.timeRange)
        #expect(abs(range.duration.seconds - duration) <= 0.5)
    }

    @Test(arguments: [SessionMeta.Source.mic, .system]) func oneActiveSource(source: SessionMeta.Source) async throws {
        let root = try temp()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = RecordingStore(root: root)
        let files = try SessionFiles(store: store, settings: Settings(), date: Date())
        let device = SessionMeta.Device(deviceName: "Test", deviceUID: "test", sampleRate: 48_000)
        let silence = [Float](repeating: 0, count: 48_000)
        try files.write(.init(start: 0, system: silence + silence, mic: silence), at: Date(),
                        output: source == .system ? device : nil, input: source == .mic ? device : nil,
                        changes: [], apps: [])
        try files.close()
        try await SessionCompression.finish(folder: files.folder, meta: files.meta, quality: .balanced)
        var meta = try #require(store.browse().first?.meta)
        #expect(meta.finalTracks == [source])
        let file = files.folder.appendingPathComponent("recording.m4a")
        let tracks = try await AVURLAsset(url: file).loadTracks(withMediaType: .audio)
        #expect(tracks.count == 1)
        let destination = root.appendingPathComponent("export.m4a")
        try await SessionExport.write(file: file, meta: meta, selection: source == .mic ? .mic : .system, to: destination)
        await #expect(throws: (any Error).self) {
            try await SessionExport.write(file: file, meta: meta, selection: source == .mic ? .system : .mic, to: destination)
        }
        // A v1 manifest has no source mapping and exports its original mixed file byte for byte.
        meta.finalTracks = nil
        meta.finalQuality = nil
        try await SessionExport.write(file: file, meta: meta, selection: .both, to: destination)
        #expect(try Data(contentsOf: file) == Data(contentsOf: destination))
    }

    @Test(arguments: [false, true]) func cancelExportRemovesPartialFile(legacy: Bool) async throws {
        let root = try temp()
        defer { try? FileManager.default.removeItem(at: root) }
        let files = try SessionFiles(store: RecordingStore(root: root), settings: Settings(), date: Date())
        let samples = [Float](repeating: 0.125, count: 48_000)
        try files.write(.init(start: 0, system: samples + samples, mic: samples), at: Date(),
                        output: nil, input: nil, changes: [], apps: [])
        try files.close()
        let source = files.folder.appendingPathComponent(files.meta.parts[0].mic.file)
        var meta = files.meta
        meta.finalTracks = legacy ? nil : [.mic]
        let destination = root.appendingPathComponent("export.m4a")
        let original = Data("existing destination".utf8)
        try original.write(to: destination)
        let contents = try FileManager.default.contentsOfDirectory(atPath: root.path).sorted()
        let job = Task {
            try await SessionExport.write(file: source, meta: meta, selection: legacy ? .both : .mic, to: destination) { fraction in
                if fraction > 0 && fraction < 1 {
                    withUnsafeCurrentTask { $0?.cancel() }
                }
            }
        }
        await #expect(throws: CancellationError.self) { try await job.value }
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).sorted() == contents)
        #expect(try Data(contentsOf: destination) == original)
    }

    private func cutFixture(_ store: RecordingStore, legacy: Bool = false) async throws -> (URL, SessionMeta) {
        let files = try SessionFiles(store: store, settings: Settings(), date: Date())
        let tone = (0..<48_000).map { Float(sin(Double($0) * 0.1)) * 0.4 }
        let quiet = [Float](repeating: 0, count: tone.count)
        for second in 0..<3 {
            let system = second == 2 || legacy ? quiet : tone
            try files.write(.init(start: second * 48_000, system: system.flatMap { [$0, $0] },
                                  mic: second == 0 ? quiet : tone), at: Date(),
                            output: nil, input: nil, changes: [], apps: [])
        }
        try files.close()
        try await SessionCompression.finish(folder: files.folder, meta: files.meta, quality: .high)
        if legacy { try store.update(in: files.folder) { $0.finalTracks = nil; $0.finalQuality = nil } }
        return (files.folder, try #require(store.browse().first?.meta))
    }

    @Test func zoomReadsPreciseIntervalWithoutReplacingOverview() async throws {
        let root = try temp()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("recording.m4a")
        let writer = try SegmentWriter(url: file, channels: 1, bitrate: 96_000)
        var pcm = [Float](repeating: 0, count: 48_000 * 5)
        for i in 192_000..<192_960 { pcm[i] = sin(Float(i) * 0.1) * 0.4 }
        try writer.write(pcm)
        writer.close()
        let overview = try await Waveform.peaks(for: file)
        var window = WaveformWindow(duration: 5)
        window.show(length: 0.25, centeredAt: 4.063)
        let detail = try await Waveform.peaks(for: file, in: window)
        #expect(detail.count == 1_200)
        let first = try #require(detail.firstIndex { $0 > 0.1 })
        let last = try #require(detail.lastIndex { $0 > 0.1 })
        #expect(abs(window.time(at: Double(first) / 1_200) - 4) < 0.002)
        #expect(abs(window.time(at: Double(last) / 1_200) - 4.02) < 0.002)
        window.move(to: 4.75)
        let tail = try await Waveform.peaks(for: file, in: window)
        #expect(tail.allSatisfy { $0 < 0.01 })
        #expect(try await Waveform.peaks(for: file) == overview)
    }

    @Test func previewSplicesTracksWithoutChangingRecording() async throws {
        let root = try temp()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = RecordingStore(root: root)
        let (folder, meta) = try await cutFixture(store)
        let file = folder.appendingPathComponent("recording.m4a")
        let data = try Data(contentsOf: file)
        let before = try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
        let preview = try await SessionEdit.preview(1..<2, file: file, meta: meta)
        #expect(preview.startTime == 0)
        #expect(preview.originalTime(at: 0.99) == 0.99)
        #expect(preview.originalTime(at: 1) == 2)
        #expect(preview.originalTime(at: 1.5) == 2.5)
        let duration = try await preview.composition.load(.duration)
        #expect(abs(duration.seconds - 2) < 0.05)
        let tracks = try await preview.composition.loadTracks(withMediaType: .audio)
        let sources = try await AVURLAsset(url: file).loadTracks(withMediaType: .audio)
        #expect(tracks.count == 2)
        for (index, track) in tracks.enumerated() {
            let id = sources[index].trackID
            #expect(track.trackID == id)
            // The first remaining second is system only, the second is mic only.
            let destination = root.appendingPathComponent("audition-\(index).m4a")
            try await AudioRender.render(asset: preview.composition,
                                         streams: [.init(tracks: [track], channels: 1, bitrate: 64_000)],
                                         to: destination, progress: { _ in })
            let peaks = try await Waveform.peaks(for: destination)
            #expect((peaks[150] > 0.1) == (index == 0))
            #expect((peaks[450] > 0.1) == (index == 1))
        }
        #expect(store.browse().first?.meta == meta)
        #expect(try Data(contentsOf: file) == data)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted() == before)
    }

    @Test func previewHeadAndTailOfSingleTrack() async throws {
        let root = try temp()
        defer { try? FileManager.default.removeItem(at: root) }
        let (folder, meta) = try await cutFixture(RecordingStore(root: root), legacy: true)
        let file = folder.appendingPathComponent("recording.m4a")
        let duration = try await AVURLAsset(url: file).load(.duration).seconds
        let head = try await SessionEdit.preview(0..<1, file: file, meta: meta)
        #expect(head.originalTime(at: 0) == 1 && head.startTime == 0)
        let tail = try await SessionEdit.preview(2..<duration, file: file, meta: meta)
        #expect(tail.originalTime(at: 2) == 2 && tail.duration == 2)
        await #expect(throws: SessionEdit.EditError.invalidRange) {
            _ = try await SessionEdit.preview(0..<duration, file: file, meta: meta)
        }
    }

    @Test func cutMiddleAndExportBothTracks() async throws {
        let root = try temp()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = RecordingStore(root: root)
        let (folder, meta) = try await cutFixture(store)
        let original = folder.appendingPathComponent("recording.m4a")
        let saved = root.appendingPathComponent("original.m4a")
        let data = try Data(contentsOf: original)
        _ = try await Waveform.peaks(for: original)
        try store.update(in: folder) { $0.starred = true; $0.title = "Keep me" }
        let progress = ProgressHistory()
        let result = try await SessionEdit.remove(1..<2, from: folder, meta: meta, trash: {
            try FileManager.default.moveItem(at: $0, to: saved)
        }) { await progress.record($0) }
        #expect(result == .saved)
        await progress.checkCompleted()
        #expect(try Data(contentsOf: saved) == data)
        #expect(!FileManager.default.fileExists(atPath: Waveform.cacheURL(for: original).path))
        try store.recover()
        let updated = try #require(store.browse().first?.meta)
        #expect(updated.id == meta.id && updated.starred && updated.title == "Keep me")
        #expect(abs(updated.playbackDuration - 2) < 0.05)
        #expect(updated.finalTracks == [.system, .mic])
        let edited = folder.appendingPathComponent(try #require(updated.finalFile))
        #expect(try Data(contentsOf: edited).count == Int(updated.finalBytes ?? 0))
        let tracks = try await AVURLAsset(url: edited).loadTracks(withMediaType: .audio)
        #expect(tracks.count == 2)
        for (index, track) in tracks.enumerated() {
            try await checkTrack(track, channels: index == 0 ? 2 : 1, duration: 2)
            let url = root.appendingPathComponent("export-\(index).m4a")
            try await SessionExport.write(file: edited, meta: updated, selection: index == 0 ? .system : .mic, to: url)
            let peaks = try await Waveform.peaks(for: url)
            #expect((peaks[150] > 0.1) == (index == 0))
            #expect((peaks[450] > 0.1) == (index == 1))
            try FileManager.default.removeItem(at: Waveform.cacheURL(for: url))
        }
    }

    @Test func cutEdgesOfLegacyRecording() async throws {
        let root = try temp()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = RecordingStore(root: root)
        let (folder, original) = try await cutFixture(store, legacy: true)
        var meta = original
        for start in [true, false] {
            let range = start ? 0.0..<0.75 : 1.25..<meta.playbackDuration
            let result = try await SessionEdit.remove(range, from: folder, meta: meta, trash: { _ in
                throw CocoaError(.fileWriteNoPermission)
            })
            #expect(result == .originalKeptInFolder)
            meta = try #require(store.browse().first?.meta)
            #expect(abs(meta.playbackDuration - (start ? 2.25 : 1.25)) < 0.05)
            #expect(meta.finalTracks == nil)
            let edited = folder.appendingPathComponent(try #require(meta.finalFile))
            let peaks = try await Waveform.peaks(for: edited)
            #expect(peaks[10] < 0.01 && peaks[500] > 0.1)
        }
    }

    @Test func cancelledInvalidAndStaleCutsPreserveFiles() async throws {
        let root = try temp()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = RecordingStore(root: root)
        let (folder, meta) = try await cutFixture(store)
        let original = folder.appendingPathComponent("recording.m4a")
        let data = try Data(contentsOf: original)
        let trash: @Sendable (URL) -> Void = { _ in Issue.record("Unexpected trash") }
        for range in [-1.0..<1, 1..<1, 1..<4, 0..<meta.playbackDuration] {
            await #expect(throws: SessionEdit.EditError.invalidRange) {
                try await SessionEdit.remove(range, from: folder, meta: meta, trash: trash)
            }
        }
        let task = Task {
            try await SessionEdit.remove(0.5..<1.5, from: folder, meta: meta, trash: trash) { value in
                if value > 0 { withUnsafeCurrentTask { $0?.cancel() } }
            }
        }
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(store.browse().first?.meta == meta)
        try store.update(in: folder) { $0.finalFile = "new.m4a" }
        await #expect(throws: SessionEdit.EditError.changed) {
            try await SessionEdit.remove(1..<2, from: folder, meta: meta, trash: trash)
        }
        #expect(store.browse().first?.meta.finalFile == "new.m4a")
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted() == ["meta.json", "recording.m4a"])
        #expect(try Data(contentsOf: original) == data)
    }
}
