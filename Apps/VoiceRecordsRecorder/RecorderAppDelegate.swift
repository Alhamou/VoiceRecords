import AppKit
import AVFoundation
import RecorderCore

@MainActor
final class RecorderAppDelegate: NSObject, NSApplicationDelegate {
    private let engine = RecordingEngine()
    private var statusItem: StatusItemController?
    private lazy var listener = XPCListener(engine: engine)
    private var power: PowerMonitor?
    private var startup: Task<Void, Never>?

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = StatusItemController(actions: .init(
            pause: { [engine] until in engine.pause(true, until: until) },
            resume: { [engine] in engine.pause(false, until: nil) },
            saveNow: { [engine] in engine.closeCurrentSession() }))
        listener.start()
        power = PowerMonitor { [engine] suspended, afterWake in
            engine.power(suspended: suspended, afterWake: afterWake)
        }
        startup = Task {
            if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
                _ = await AVCaptureDevice.requestAccess(for: .audio)
            }
            guard !Task.isCancelled else { return }
            engine.start()
            while !Task.isCancelled {
                statusItem?.update(engine.snapshot())
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        startup?.cancel()
        power?.stop()
        engine.shutdown()
    }
}
