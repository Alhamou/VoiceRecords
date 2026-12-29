import AppKit
import RecorderCore

/// Menu-bar item owned by the recorder agent, so the recording state is visible even when the
/// main app is not running. Rebuilt from the latest `RecorderStatus` every second (live while open).
@MainActor
final class StatusItemController: NSObject, NSMenuDelegate {
    typealias Actions = (RecordingEngine.Command) -> RecorderStatus
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let menu = NSMenu()
    private let actions: Actions
    private var status = RecorderStatus()
    private var menuOpen = false
    private var displayed: RecorderIcon?

    private static let micPrivacy = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")!
    private static let audioPrivacy = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AudioCapture")!

    init(actions: @escaping Actions) {
        self.actions = actions
        super.init()
        menu.delegate = self
        menu.autoenablesItems = false
        item.menu = menu
        update(status)
    }

    func update(_ status: RecorderStatus) {
        self.status = status
        let icon = RecorderIcon.status(status.menuBarIcon ?? .signal, status.state)
        if displayed != icon {
            displayed = icon
            let title = "VoiceRecords — " + RecorderIcon.title(status.state)
            item.button?.image = icon.image
            item.button?.toolTip = title
            item.button?.setAccessibilityLabel(title)
        }
        if menuOpen { rebuild() }
    }

    // MARK: menu

    func menuWillOpen(_ menu: NSMenu) { menuOpen = true; rebuild() }
    func menuDidClose(_ menu: NSMenu) { menuOpen = false }

    private func rebuild() {
        menu.removeAllItems()
        var headline = RecorderIcon.title(status.state)
        if status.state == .recording || status.state == .paused { headline += " · " + Self.clock(status.recordedDuration) }
        header(headline)
        if let saving = status.compression {
            let line = NSMenuItem(title: "Saving recording… \(Int(saving.progress * 100)) %", action: nil, keyEquivalent: "")
            line.isEnabled = false
            menu.addItem(line)
        }

        if status.state == .recording {
            menu.addItem(.separator())
            meter("System", device: status.outputDeviceName, level: status.systemLevelDBFS, icon: .speaker)
            meter("Mic", device: status.micDeviceName, level: status.micLevelDBFS, icon: .mic)
        }
        if let fix = permissionFix() {
            menu.addItem(.separator())
            add(fix.title, .warning, #selector(openPrivacy(_:))).representedObject = fix.url
        }

        if status.state != .error { menu.addItem(.separator()) }
        switch status.state {
        case .idle: add("Start Recording", .record, #selector(start))
        case .recording:
            add("Pause", .pause, #selector(pause))
            add("Stop", .stop, #selector(stop))
        case .paused:
            add("Resume", .resume, #selector(resume))
            add("Stop", .stop, #selector(stop))
        case .error: break
        }
        menu.addItem(.separator())
        add("Open Library…", .library, #selector(openLibrary))
        add("Settings…", .settings, #selector(openSettings))
    }

    private func header(_ text: String) {
        let row = NSMenuItem(title: text, action: nil, keyEquivalent: "")
        row.image = displayed?.image
        row.isEnabled = false
        menu.addItem(row)
        if let warning = status.warning {
            let detail = NSMenuItem(title: warning, action: nil, keyEquivalent: "")
            detail.isEnabled = false
            menu.addItem(detail)
        }
    }

    private func meter(_ label: String, device: String?, level: Double?, icon: RecorderIcon) {
        let row = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        row.isEnabled = false
        row.image = icon.image
        let name = device ?? "off"
        let mono = NSFont.monospacedSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        let text = NSMutableAttributedString(string: "\(label): \(name)\n",
                                             attributes: [.font: NSFont.menuFont(ofSize: 0)])
        text.append(NSAttributedString(string: Self.bar(level), attributes: [.font: mono,
                                       .foregroundColor: icon == .mic ? NSColor.systemOrange : NSColor.systemBlue]))
        row.attributedTitle = text
        menu.addItem(row)
    }

    @discardableResult
    private func add(_ title: String, _ icon: RecorderIcon, _ action: Selector) -> NSMenuItem {
        let row = NSMenuItem(title: title, action: action, keyEquivalent: "")
        row.target = self
        row.image = icon.image
        menu.addItem(row)
        return row
    }

    private func permissionFix() -> (title: String, url: URL)? {
        switch status.microphonePermission {
        case .denied, .restricted: return ("Allow Microphone in System Settings…", Self.micPrivacy)
        default: break
        }
        if status.systemAudioPermission == .probablyDenied || status.systemAudioPermission == .denied {
            return ("Allow System Audio Recording in System Settings…", Self.audioPrivacy)
        }
        return nil
    }

    // MARK: actions

    @objc private func start() { update(actions(.start)) }
    @objc private func pause() { update(actions(.pause)) }
    @objc private func resume() { update(actions(.resume)) }
    @objc private func stop() { update(actions(.stop)) }
    @objc private func openPrivacy(_ sender: NSMenuItem) {
        if let url = sender.representedObject as? URL { NSWorkspace.shared.open(url) }
    }
    @objc private func openLibrary() { NSWorkspace.shared.open(URL(string: "voicerecords://library")!) }
    @objc private func openSettings() { NSWorkspace.shared.open(URL(string: "voicerecords://settings")!) }

    // MARK: formatting

    /// 20-cell text meter from -60 dBFS (empty) to 0 dBFS (full).
    static func bar(_ db: Double?) -> String {
        guard let db, db.isFinite else { return String(repeating: "·", count: 20) }
        let cells = Int(((min(0, max(-60, db)) + 60) / 60 * 20).rounded())
        return String(repeating: "▮", count: cells) + String(repeating: "·", count: 20 - cells)
    }

    static func clock(_ seconds: TimeInterval) -> String {
        let s = Int(seconds)
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60)
                         : String(format: "%d:%02d", s / 60, s % 60)
    }
}
