import AppKit
import OSLog

@MainActor
final class RecorderAppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: StatusItemController?
    private let listener = XPCListener()

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = StatusItemController()
        listener.start()
        Logger(subsystem: "de.hamou.VoiceRecords", category: "Agent").info("Recorder started idle")
    }
}
