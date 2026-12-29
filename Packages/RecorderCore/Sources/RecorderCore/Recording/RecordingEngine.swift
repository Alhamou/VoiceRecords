import AVFoundation
import CoreAudio
import Foundation
import OSLog

// All mutable state is confined to queue, including HAL listener callbacks.
// IOProcs retain only their immutable layout and the SPSC ring.
public final class RecordingEngine: @unchecked Sendable {
    private let queue = DispatchQueue(label: "de.hamou.VoiceRecords.writer", qos: .userInitiated)
    private let log = Logger(subsystem: "de.hamou.VoiceRecords", category: "Recording")
    private lazy var monitor = AudioDeviceMonitor(queue: queue)
    private var settings = Settings()
    private lazy var recorder = SessionRecorder(settings: settings)
    private var store: RecordingStore { RecordingStore(root: URL(fileURLWithPath: settings.storageRoot)) }
    private var files: SessionFiles?
    private var timer: DispatchSourceTimer?
    private let system = CaptureTrack(.system), mic = CaptureTrack(.mic)
    private var status = RecorderStatus()
    private var probe = SystemPermissionProbe()
    private var processes: AudioProcessMonitor?
    private var output: InputDevice?
    private var suspended = false
    private var stopped = false
    private var wakeAt = 0
    private var lowDisk = false
    private var lastScan = 0, lastDisk = 0, lastRetention = 0
    private var cursor = 0, anchor = 0
    private var epoch = Date()
    private var captureIssues: [String: String] = [:]
    private var compression: Task<Void, Never>?
    private var manual = ManualSession()
    private var boot = ""
    private struct Context: Equatable {
        var mic: SessionMeta.Device?
        var output: SessionMeta.Device?
        var apps: Set<SessionMeta.App>
    }
    private var history: [(frame: Int, context: Context)] = []
    private var running: Bool { !suspended && !lowDisk && manual.state == .recording && !stopped }
    private var now: Int { hostFrame(mach_absolute_time()) }
    public init() {}

    public func launch() {
        queue.sync {
            do {
                settings = try Settings.load()
                status.tapClock = settings.tapClock.rawValue
                boot = try ManualSession.bootID()
                let saved = try ManualSession.load()
                manual = saved.boot == boot ? saved : ManualSession()
                if let folder = saved.folder, !folder.path.hasPrefix(store.root.path + "/"),
                   let data = try? Data(contentsOf: folder.appendingPathComponent("meta.json")),
                   var meta = try? JSONDecoder().decode(SessionMeta.self, from: data), meta.id == saved.sessionID {
                    meta = try store.reconcile(in: folder, meta: meta)
                    if manual.sessionID == nil && meta.state == .recording {
                        meta.state = .interrupted
                        meta.endedAt = meta.parts.last.map { $0.start.addingTimeInterval($0.duration) } ?? meta.startedAt
                        try store.save(meta, in: folder)
                        compress(folder, meta)
                    }
                }
                try store.recover(except: manual.sessionID)
                if let folder = manual.folder {
                    if let data = try? Data(contentsOf: folder.appendingPathComponent("meta.json")),
                       let meta = try? JSONDecoder().decode(SessionMeta.self, from: data),
                       meta.state == .recording, meta.id == manual.sessionID {
                        files = SessionFiles(store: store, settings: settings, folder: folder, meta: meta)
                    } else { manual.stop() }
                }
                try manual.save()
                maintenance()
                for entry in store.browse() where entry.meta.state != .recording && entry.meta.finalFile == nil && !entry.meta.parts.isEmpty {
                    compress(entry.folder, entry.meta)
                }
                resetClock()
                let source = DispatchSource.makeTimerSource(queue: queue)
                source.setEventHandler { [weak self] in self?.tick() }
                timer = source
                schedule()
                source.resume()
                publish()
            } catch { fail(error) }
        }
    }
    private func schedule() {
        let interval: DispatchTimeInterval = running ? .milliseconds(100) : .seconds(3600)
        timer?.schedule(deadline: .now(), repeating: interval)
    }
    public func snapshot() -> RecorderStatus {
        queue.sync {
            status.pausedDuration = manual.pausedDuration(at: Date())
            status.microphonePermission = .microphone
            return status
        }
    }
    private func resetClock() {
        recorder = SessionRecorder(settings: settings)
        anchor = now
        cursor = anchor
        epoch = Date()
        history.removeAll()
        system.timeline = SampleTimeline(channels: 2)
        mic.timeline = SampleTimeline(channels: 1)
        lastScan = 0
    }
    private func date(_ frame: Int) -> Date { epoch.addingTimeInterval(Double(frame - anchor) / 48_000) }

    public func power(suspended: Bool, afterWake: Bool) {
        queue.sync {
            guard self.suspended != suspended else { return }
            if suspended && running {
                do { try halt() } catch { fail(error); return }
            }
            self.suspended = suspended
            if !suspended { resetClock(); wakeAt = afterWake ? now + 96_000 : 0 }
            schedule()
            publish()
        }
    }
    public func shutdown() {
        queue.sync {
            if running {
                do { try halt() } catch { fail(error) }
            }
            timer?.cancel()
            timer = nil
            stopped = true
        }
    }

    public enum Command: Sendable { case start, pause, resume, stop }
    @discardableResult
    public func perform(_ command: Command) -> RecorderStatus {
        queue.sync {
            guard !stopped else { return status }
            do {
                switch (manual.state, command) {
                case (.idle, .start):
                    checkDiskSpace()
                    guard !lowDisk else { publish(); return status }
                    if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
                        AVCaptureDevice.requestAccess(for: .audio) { _ in }
                    }
                    let opened = try SessionFiles(store: store, settings: settings, date: Date())
                    files = opened
                    manual.start(folder: opened.folder, boot: boot)
                    resetClock()
                case (.recording, .pause):
                    if running { try halt() }
                    manual.pause(at: Date())
                case (.paused, .resume):
                    checkDiskSpace()
                    guard !lowDisk else { publish(); return status }
                    manual.resume(at: Date())
                    resetClock()
                case (.recording, .stop), (.paused, .stop):
                    if running { try halt() }
                    try files?.close()
                    if let files { compress(files.folder, files.meta) }
                    files = nil
                    manual.stop()
                default: return status
                }
                try manual.save()
                schedule()
                publish()
            } catch { fail(error) }
            return status
        }
    }

    public func rename(_ id: String, title: String) throws -> Bool {
        try queue.sync {
            guard let files, files.meta.id == id else { return false }
            try files.rename(title)
            publish()
            return true
        }
    }

    public func reloadSettings() throws {
        try queue.sync {
            settings = try Settings.load()
            lastScan = 0
            status.tapClock = settings.tapClock.rawValue
            publish()
        }
    }

    private func compress(_ folder: URL, _ meta: SessionMeta) {
        guard !meta.parts.isEmpty else { return }
        let initial = RecorderStatus.Compression(sessionID: meta.id, progress: 0)
        if status.compression == nil { status.compression = initial }
        let previous = compression
        let quality = settings.quality
        compression = Task.detached(priority: .utility) { [self] in
            await previous?.value
            defer { queue.sync { status.compression = nil } }
            do {
                try await SessionCompression.finish(folder: folder, meta: meta, quality: quality) { fraction in
                    self.queue.sync { self.status.compression = .init(sessionID: meta.id, progress: fraction) }
                }
            }
            catch { log.error("Compression failed for \(meta.id): \(error.localizedDescription)") }
        }
    }

    private func maintenance() {
        do {
            try RetentionManager(store: store).run(now: Date(), settings: settings)
        } catch { report(error) }
        lastRetention = now
    }
    private func checkDiskSpace() {
        let volume = files?.folder ?? store.root
        status.freeDiskSpaceBytes = try? volume.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            .volumeAvailableCapacityForImportantUsage
        lowDisk = RetentionManager.lowDisk(status.freeDiskSpaceBytes)
    }
    private func report(_ error: Error) {
        status.lastError = error.localizedDescription
        log.error("\(error.localizedDescription, privacy: .public)")
    }
    private func fail(_ error: Error) {
        report(error)
        stopped = true
        // Keep the manifest at its last finalized pair after a storage failure.
        files = nil
        disconnect()
        status.micLevelDBFS = nil
        status.systemLevelDBFS = nil
        status.micPeakDBFS = nil
        status.systemPeakDBFS = nil
        status.state = .error
        status.currentSessionID = nil
        status.recordedDuration = 0
    }
    private func disconnect() {
        monitor.observe([]) { _ in }
        for track in [mic, system] {
            do { try track.stop() } catch { report(error) }
        }
        probe = SystemPermissionProbe()
    }
    private func halt() throws {
        let end = now
        disconnect()
        if cursor > 0 && files != nil && wakeAt == 0 { try processBlocks(through: end, partial: true) }
        try files?.roll()
        recorder = SessionRecorder(settings: settings)
        status.micLevelDBFS = nil
        status.systemLevelDBFS = nil
        status.micPeakDBFS = nil
        status.systemPeakDBFS = nil
    }
    private func tick() {
        guard !stopped else { return }
        let frame = now
        if frame - lastRetention >= 3600 * 48_000 { maintenance() }
        if lastDisk == 0 || frame - lastDisk >= 10 * 48_000 {
            lastDisk = frame
            let previouslyLow = lowDisk
            checkDiskSpace()
            if lowDisk && manual.state == .recording {
                do { try halt() } catch { fail(error); return }
                manual.pause(at: Date())
                do { try manual.save() } catch { fail(error) }
                schedule()
            } else if previouslyLow && !lowDisk { resetClock() }
        }
        guard running, frame >= wakeAt else { publish(); return }
        if wakeAt > 0 { resetClock(); wakeAt = 0 }
        if lastScan == 0 || frame - lastScan >= 48_000 {
            lastScan = frame
            do { try refresh(); captureIssues["devices"] = nil }
            catch { issue("devices", error.localizedDescription) }
        }
        do {
            try system.drain()
            try mic.drain()
            probe.sample(at: frame, received: system.received, nonzero: system.nonzero,
                         outputRunning: processes?.outputRunning == true)
            // One extra block of staging accommodates independently scheduled IOProcs.
            try processBlocks(through: frame - 4800, partial: false)
            for track in [system, mic] where track.rateMismatch(at: frame) {
                issue(track.source.rawValue, "Measured \(track.source.rawValue) capture rate mismatch")
                try track.stop()
                lastScan = 0
            }
            publish()
        } catch { fail(error) }
    }

    private func issue(_ key: String, _ message: String) {
        if captureIssues[key] != message { log.error("\(message, privacy: .public)") }
        captureIssues[key] = message
        status.lastError = message
    }

    private func refresh() throws {
        status.microphonePermission = .microphone
        let activity = try AudioProcessMonitor(settings: settings)
        processes = activity
        let outputs = try AudioDeviceMonitor.devices(scope: kAudioObjectPropertyScopeOutput)
        let inputs = try AudioDeviceMonitor.devices(scope: kAudioObjectPropertyScopeInput)
        let defaultOut = try property(hal, Source.system.selector, UInt32(0))
        let defaultIn = try property(hal, Source.mic.selector, UInt32(0))
        output = outputs.first { $0.id == defaultOut }
        let clock = settings.tapClock == .builtInOutput ? outputs.first { $0.transport == .builtIn } ?? output : output
        let input = MicCapture.select(devices: inputs, defaultID: defaultIn, calls: activity.calls, settings: settings)
        configure(system, desired: clock, exclusions: activity.exclusions)
        configure(mic, desired: status.microphonePermission == .granted ? input : nil, exclusions: [])
        var keys: Set<ObservedProperty> = [.init(hal, Source.system.selector), .init(hal, Source.mic.selector),
            .init(hal, kAudioHardwarePropertyDevices), .init(hal, kAudioHardwarePropertyProcessObjectList)]
        for device in [clock, input].compactMap({ $0 }) {
            keys.insert(.init(device.id, kAudioDevicePropertyDeviceIsAlive))
            keys.insert(.init(device.id, kAudioDevicePropertyNominalSampleRate))
        }
        monitor.observe(keys) { [weak self] key in
            guard let self, running else { return }
            if key.selector == kAudioDevicePropertyNominalSampleRate {
                for track in [system, mic] where track.device?.id == key.object {
                    do { try track.stop() } catch { report(error) }
                }
            }
            lastScan = 0
        }
        func info(_ device: InputDevice?, rate: Double) -> SessionMeta.Device? {
            device.map { .init(deviceName: $0.name, deviceUID: $0.uid, sampleRate: rate) }
        }
        let context = Context(mic: info(mic.device, rate: mic.capture.rate),
                              output: info(system.device == nil ? nil : output ?? system.device, rate: system.capture.rate), apps: activity.audible)
        if history.last?.context != context { history.append((now, context)) }
    }

    private func configure(_ track: CaptureTrack, desired: InputDevice?, exclusions: [UInt32]) {
        let key = track.source.rawValue
        guard track.device != desired || (desired != nil && track.exclusions != exclusions) else { return }
        do {
            try track.stop()
            if let desired {
                try track.start(device: desired, exclusions: exclusions, queue: queue) { [weak self] id in
                    guard let self else { return }
                    do {
                        if try system.capture.changedRate(on: id) { try system.stop(); lastScan = 0 }
                    } catch { issue("system", error.localizedDescription) }
                }
                if track.source == .system { probe = SystemPermissionProbe() }
            }
            captureIssues[key] = nil
        } catch { issue(key, error.localizedDescription) }
    }

    private func processBlocks(through end: Int, partial: Bool) throws {
        while cursor < end {
            let n = min(4800, end - cursor)
            if n < 4800 && !partial { break }
            let block = AudioBlock(start: cursor, system: system.timeline.take(start: cursor, frames: n),
                                   mic: mic.timeline.take(start: cursor, frames: n))
            let s = LevelMeter(block.system), m = LevelMeter(block.mic)
            status.systemLevelDBFS = s.rms.isFinite ? s.rms : nil
            status.micLevelDBFS = m.rms.isFinite ? m.rms : nil
            status.systemPeakDBFS = s.peak.isFinite ? s.peak : nil
            status.micPeakDBFS = m.peak.isFinite ? m.peak : nil
            try handle(recorder.process(block))
            cursor += n
        }
        let cutoff = cursor
        while history.count > 1 && history[1].frame <= cutoff { history.removeFirst() }
    }
    private func handle(_ events: [SessionRecorder.Event]) throws {
        for event in events {
            switch event {
            case .audio(let block):
                let context = history.last { $0.frame <= block.start }?.context
                let during = history.filter { $0.frame > block.start && $0.frame < block.start + block.frames }
                var last = context?.mic
                var apps = context?.apps ?? []
                var changes: [SessionMeta.Change] = []
                for entry in during {
                    apps.formUnion(entry.context.apps)
                    if last != entry.context.mic {
                        changes.append(.init(time: date(entry.frame), device: entry.context.mic))
                        last = entry.context.mic
                    }
                }
                try files?.write(block, at: date(block.start), output: context?.output, input: context?.mic,
                                 changes: changes, apps: apps)
            case .roll: try files?.roll()
            }
        }
    }

    private func publish() {
        status.menuBarIcon = settings.menuBarIcon
        status.systemAudioPermission = probe.permission
        status.currentSessionID = files?.meta.id
        status.recordedDuration = files?.duration ?? 0
        status.clockDeviceName = system.device?.name
        status.systemInputRate = system.device == nil ? nil : system.capture.rate
        status.micDeviceName = mic.device?.name
        status.micDeviceUID = mic.device?.uid
        status.micInputRate = mic.device == nil ? nil : mic.capture.rate
        status.outputDeviceName = output?.name
        status.audibleBundleIDs = (processes?.audible.map(\.bundleID) ?? []).sorted()
        status.ringBufferOverflowCount = system.drops + mic.drops
        status.pausedDuration = manual.pausedDuration(at: Date())
        status.sessionTitle = files?.meta.displayTitle
        status.warning = nil
        if lowDisk { status.warning = "Less than 2 GB free" }
        else if running {
            if let issue = captureIssues.sorted(by: { $0.key < $1.key }).first { status.warning = issue.value }
            else if mic.device == nil { status.warning = "Microphone unavailable" }
            else if system.device == nil { status.warning = "System audio unavailable" }
            else if probe.permission == .probablyDenied { status.warning = "System audio permission probably denied" }
            else if let fixed = settings.micDeviceUID, mic.device?.uid != fixed { status.warning = "Selected microphone unavailable or overridden" }
        }
        if !running {
            status.micPeakDBFS = nil
            status.systemPeakDBFS = nil
            status.micLevelDBFS = nil
            status.systemLevelDBFS = nil
            status.outputDeviceName = nil
        }
        if stopped { return }
        status.state = manual.state == .recording && !running ? .paused : manual.state
    }
}
