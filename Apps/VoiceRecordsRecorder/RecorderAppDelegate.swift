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
        engine.launch()
        statusItem = StatusItemController { [engine] command in engine.perform(command) }
        listener.start()
        power = PowerMonitor { [engine] suspended, afterWake in
            engine.power(suspended: suspended, afterWake: afterWake)
        }
        startup = Task {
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
