import AppKit
import AVFoundation
import CoreAudio
import OSLog

private let logger = Logger(subsystem: "de.hamou.VoiceRecords", category: "spike")

// All mutable state is confined to queue, including HAL notifications and SIGTERM.
final class Recorder: @unchecked Sendable {
    let queue = DispatchQueue(label: "de.hamou.VoiceRecords.spike.writer", qos: .userInitiated)
    private let directory = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/VoiceRecordsSpike")
    private var logFile: FileHandle?
    private var tracks: [Source: Track] = [:]
    private var micAllowed = false
    private var timer: DispatchSourceTimer?
    private var termination: DispatchSourceSignal?
    private var lastReport = DispatchTime.now()
    private var retries: [Source: DispatchTime] = [:]

    private func line(_ text: String) {
        let line = "\(Date.now.ISO8601Format()) \(text)"
        logger.notice("\(line, privacy: .public)")
        do { try logFile?.write(contentsOf: Data((line + "\n").utf8)) }
        catch { logger.error("levels.log: \(error.localizedDescription, privacy: .public)") }
    }

    private func event(_ text: String) { line("EVENT " + text) }

    func start() {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let url = directory.appendingPathComponent("levels.log")
            if !FileManager.default.fileExists(atPath: url.path) {
                try Data().write(to: url, options: .withoutOverwriting)
            }
            logFile = try FileHandle(forWritingTo: url)
            try logFile?.seekToEnd()
        } catch { logger.error("Startup: \(error.localizedDescription, privacy: .public)"); exit(EXIT_FAILURE) }
        event("started pid=\(getpid()) parent=\(getppid())")
        event("mic authorization=\(micStatus())")
        for source in Source.allCases {
            let track = Track(source, directory: directory)
            tracks[source] = track
            do {
                try track.prune()
            } catch { event(error.localizedDescription) }
            var key = address(source.selector)
            do {
                try check(AudioObjectAddPropertyListenerBlock(hal, &key, queue) { [self] _, _ in
                    rebuild(source)
                }, "observe \(source.rawValue) default")
            } catch { event(error.localizedDescription) }
        }
        AVCaptureDevice.requestAccess(for: .audio) { [self] in permission($0) }
        rebuild(.system)
        rebuild(.mic)
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: .milliseconds(100))
        timer.setEventHandler { [self] in tick() }
        self.timer = timer
        timer.resume()

        let termination = DispatchSource.makeSignalSource(signal: SIGTERM, queue: queue)
        termination.setEventHandler { [self] in
            for track in tracks.values { track.stop(event: event); track.finish() }
            event("stopped")
            exit(EXIT_SUCCESS)
        }
        self.termination = termination
        termination.resume()
        DispatchQueue.global().async { [self] in
            let result: String
            do {
                let music = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Music/VoiceRecords")
                try FileManager.default.createDirectory(at: music, withIntermediateDirectories: true)
                try Data("spike\n".utf8).write(to: music.appendingPathComponent(".spike-write-test"))
                result = "ok"
            } catch { result = "failed \(error.localizedDescription)" }
            queue.async { self.event("music-folder-write " + result) }
        }
    }

    func permission(_ granted: Bool) {
        queue.async { [self] in
            event("mic authorization=\(micStatus())")
            micAllowed = granted
            rebuild(.mic)
        }
    }

    private func rebuild(_ source: Source, force: Bool = false) {
        guard let track = tracks[source] else { return }
        do {
            let next = try property(hal, source.selector, AudioDeviceID(0))
            if !force, next != 0, next == track.device { return }
            let previous = track.name
            track.stop(event: event)
            track.name = next == 0 ? "unavailable" : try deviceString(next, kAudioObjectPropertyName)
            event("rebuild \(source.rawValue) from=\(previous) to=\(track.name)")
            guard next != 0, source != .mic || micAllowed else { return }
            try track.configure(next, queue: queue, rateChanged: { [self] aggregate in
                do {
                    if try tracks[.system]?.capture.changedRate(on: aggregate) == true {
                        event("aggregate nominal sample rate changed")
                        rebuild(.system, force: true)
                    }
                } catch { event(error.localizedDescription); rebuild(.system, force: true) }
            }, event: event)
            retries[source] = nil
            event("running \(source.rawValue) device=\(track.name) rate=\(track.capture.rate)")
        } catch {
            track.stop(event: event)
            event("\(source.rawValue) rebuild failed: \(error.localizedDescription)")
            retries[source] = .now() + .seconds(3)
        }
    }

    private func tick() {
        for (source, deadline) in retries where deadline <= .now() {
            retries[source] = nil
            rebuild(source)
        }
        for track in tracks.values {
            do { try track.drain(event: event) } catch { event("\(track.source.rawValue) write failed: \(error.localizedDescription)") }
        }
        let now = DispatchTime.now()
        guard now.uptimeNanoseconds - lastReport.uptimeNanoseconds >= 1_000_000_000,
              let system = tracks[.system], let mic = tracks[.mic] else { return }
        lastReport = now
        let sys = system.meter(), input = mic.meter()
        line("output=\(system.name) input=\(mic.name) systemRMS=\(sys.db) micRMS=\(input.db) sysFps=\(system.fps(at: now, event: event)) micFps=\(mic.fps(at: now, event: event)) sysAllZero=\(sys.zero) overflows=\(system.overflows + mic.overflows)")
    }
}

private func micStatus() -> String {
    switch AVCaptureDevice.authorizationStatus(for: .audio) {
    case .authorized: "authorized"
    case .denied: "denied"
    case .restricted: "restricted"
    case .notDetermined: "notDetermined"
    @unknown default: "unknown"
    }
}

signal(SIGTERM, SIG_IGN)
let app = NSApplication.shared
let recorder = Recorder()
recorder.queue.async { recorder.start() }
app.run()
