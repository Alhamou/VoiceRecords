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
    private var userPaused = false
    private var resumeAt: Date?
    private struct Context: Equatable {
        var mic: SessionMeta.Device?
        var output: SessionMeta.Device?
        var apps: Set<SessionMeta.App>
    }
    private var history: [(frame: Int, context: Context)] = []
    private var running: Bool { !suspended && !lowDisk && !userPaused && !stopped }
    private var now: Int { hostFrame(mach_absolute_time()) }
    public init() {}

    public func start() {
        queue.async { [self] in
            do {
                self.settings = try Settings.load()
                self.recorder = SessionRecorder(settings: self.settings)
                let saved = PauseState.load()
                if saved.paused {
                    self.userPaused = true
                    self.resumeAt = saved.until
                    _ = self.recorder.pause(until: saved.until)
                }
                try self.store.recover()
                self.status.tapClock = self.settings.tapClock.rawValue
                self.maintenance()
                self.resetClock()
                let timer = DispatchSource.makeTimerSource(queue: self.queue)
                timer.schedule(deadline: .now(), repeating: .milliseconds(100), leeway: .milliseconds(5))
                timer.setEventHandler { [weak self] in self?.tick() }
                self.timer = timer
                timer.resume()
            } catch { self.fail(error) }
        }
    }
    public func snapshot() -> RecorderStatus { queue.sync { status } }

    private func resetClock() {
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
            self.suspended = suspended
            if suspended { halt() }
            else {
                if afterWake { wakeAt = now + 96_000 }
                resetClock()
            }
        }
    }
    public func shutdown() {
        queue.sync {
            stopped = true
            timer?.cancel()
            timer = nil
            halt()
        }
    }
    public func pause(_ paused: Bool, until: Date?) {
        queue.sync {
            userPaused = paused
            resumeAt = paused ? until : nil
            if paused { halt(); _ = recorder.pause(until: until) }
            else { recorder.resume(); resetClock() }
            persistPause()
            publish()
        }
    }

    private func persistPause() {
        do { try PauseState(paused: userPaused, until: resumeAt).save() } catch { report(error) }
    }

    /// Re-reads settings.json (written by the main app). Any open session is closed first so a
    /// session never mixes two configurations; capture restarts on the next tick.
    public func reloadSettings() throws {
        try queue.sync {
            let next = try Settings.load()
            guard next != settings else { return }
            halt()
            settings = next
            recorder = SessionRecorder(settings: next)
            if userPaused { _ = recorder.pause(until: resumeAt) }
            status.tapClock = next.tapClock.rawValue
            captureIssues.removeAll()
            if !stopped { resetClock() }
            maintenance()
            publish()
        }
    }

    /// Finalizes the current session now (menu "Save current recording now"). Recording continues
    /// and a new session opens as soon as sound is detected again.
    public func closeCurrentSession() {
        queue.sync {
            guard files != nil, !stopped else { return }
            do {
                try system.drain()
                try mic.drain()
                try processBlocks(through: now - 4800, partial: true)
                try handle(recorder.finish())
            } catch { fail(error) }
            publish()
        }
    }

    private func maintenance() {
        do {
            try RetentionManager(store: store).run(now: Date(), settings: settings)
        } catch { report(error) }
        lastRetention = now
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
        _ = recorder.finish()
        disconnect()
        status.state = .error
        status.currentSessionID = nil
        status.sessionDuration = 0
    }
    private func disconnect() {
        monitor.observe([]) { _ in }
        for track in [mic, system] {
            do { try track.stop() } catch { report(error) }
        }
        probe = SystemPermissionProbe()
    }
    private func halt() {
        disconnect()
        do {
            if cursor > 0 && files != nil { try processBlocks(through: now, partial: true) }
            try handle(recorder.finish())
            status.state = stopped ? .idle : .paused
            status.micLevelDBFS = nil
            status.systemLevelDBFS = nil
            status.micPeakDBFS = nil
            status.systemPeakDBFS = nil
        } catch { fail(error) }
        publish()
    }
    private func tick() {
        guard !stopped else { return }
        let frame = now
        if frame - lastRetention >= 3600 * 48_000 { maintenance() }
        if lastDisk == 0 || frame - lastDisk >= 10 * 48_000 {
            lastDisk = frame
            status.freeDiskSpaceBytes = try? store.root.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
                .volumeAvailableCapacityForImportantUsage
            let low = RetentionManager.lowDisk(status.freeDiskSpaceBytes)
            if low != lowDisk {
                lowDisk = low
                if low { halt() } else { resetClock() }
            }
        }
        if userPaused, let resumeAt, Date() >= resumeAt {
            userPaused = false
            self.resumeAt = nil
            recorder.resume()
            persistPause()
            resetClock()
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
        configure(system, desired: settings.recordSystem ? clock : nil, exclusions: activity.exclusions)
        configure(mic, desired: settings.recordMic && status.microphonePermission == .granted ? input : nil, exclusions: [])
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
                              output: info(output, rate: system.capture.rate), apps: activity.audible)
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
            try handle(recorder.process(block, at: date(cursor), active: VoiceActivityDetector(settings: settings).active(system: s, mic: m)))
            cursor += n
        }
        let cutoff = cursor - Int(max(2, settings.silenceTimeoutSec) * 48_000) - 4800
        while history.count > 1 && history[1].frame <= cutoff { history.removeFirst() }
    }
    private func handle(_ events: [SessionRecorder.Event]) throws {
        for event in events {
            switch event {
            case .open(let frame): files = try SessionFiles(store: store, settings: settings, date: date(frame))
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
            case .close: try files?.close(); files = nil
            }
        }
    }

    private func publish() {
        status.systemAudioPermission = probe.permission
        status.currentSessionID = files?.meta.id
        status.sessionDuration = files.map { max(0, date(cursor).timeIntervalSince($0.meta.startedAt)) } ?? 0
        status.clockDeviceName = system.device?.name
        status.systemInputRate = system.device == nil ? nil : system.capture.rate
        status.micDeviceName = mic.device?.name
        status.micDeviceUID = mic.device?.uid
        status.micInputRate = mic.device == nil ? nil : mic.capture.rate
        status.outputDeviceName = output?.name
        status.audibleBundleIDs = (processes?.audible.map(\.bundleID) ?? []).sorted()
        status.ringBufferOverflowCount = system.drops + mic.drops
        status.userPaused = userPaused
        status.pausedUntil = userPaused ? resumeAt : nil
        status.warning = nil
        if lowDisk { status.warning = "Less than 2 GB free" }
        else if running {
            if let issue = captureIssues.sorted(by: { $0.key < $1.key }).first { status.warning = issue.value }
            else if settings.recordMic && mic.device == nil { status.warning = "Microphone unavailable" }
            else if settings.recordSystem && system.device == nil { status.warning = "System audio unavailable" }
            else if probe.permission == .probablyDenied { status.warning = "System audio permission probably denied" }
            else if let fixed = settings.micDeviceUID, mic.device?.uid != fixed { status.warning = "Selected microphone unavailable or overridden" }
        }
        if stopped { return }
        if !running || now < wakeAt { status.state = .paused }
        else if files != nil { status.state = .recording }
        else { status.state = status.warning == nil ? .idle : .error }
    }
}
