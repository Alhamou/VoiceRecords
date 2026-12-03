import AppKit
import RecorderCore

/// Menu-bar item owned by the recorder agent, so the recording state is visible even when the
/// main app is not running. Rebuilt from the latest `RecorderStatus` every second (live while open).
@MainActor
final class StatusItemController: NSObject, NSMenuDelegate {
    struct Actions {
        var pause: (Date?) -> Void          // nil = until I resume
        var resume: () -> Void
        var saveNow: () -> Void
    }

    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let menu = NSMenu()
    private let actions: Actions
    private var status = RecorderStatus()
    private var menuOpen = false

    private static let micPrivacy = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")!
    private static let audioPrivacy = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AudioCapture")!

    init(actions: Actions) {
        self.actions = actions
        super.init()
        menu.delegate = self
        menu.autoenablesItems = false
        item.menu = menu
        update(status)
    }

    func update(_ status: RecorderStatus) {
        self.status = status
        let (icon, color, title) = Self.appearance(status)
        item.button?.image = NSImage(systemSymbolName: icon, accessibilityDescription: title)
        item.button?.contentTintColor = color
        item.button?.toolTip = "VoiceRecords — \(title)"
        if menuOpen { rebuild() }
    }

    // MARK: menu

    func menuWillOpen(_ menu: NSMenu) { menuOpen = true; rebuild() }
    func menuDidClose(_ menu: NSMenu) { menuOpen = false }

    private func rebuild() {
        menu.removeAllItems()
        let (_, _, title) = Self.appearance(status)
        var headline = title
        if status.state == .recording { headline += " · " + Self.clock(status.sessionDuration) }
        header(headline)

        menu.addItem(.separator())
        meter("Mic", device: status.micDeviceName, level: status.micLevelDBFS)
        meter("System", device: status.outputDeviceName, level: status.systemLevelDBFS)

        if let fix = permissionFix() {
            menu.addItem(.separator())
            add(fix.title, #selector(openPrivacy(_:))).representedObject = fix.url
        }

        menu.addItem(.separator())
        if status.userPaused {
            add("Resume Recording", #selector(resume))
        } else {
            add("Pause for 15 Minutes", #selector(pause(_:))).tag = 15
            add("Pause for 1 Hour", #selector(pause(_:))).tag = 60
            add("Pause Until I Resume", #selector(pause(_:))).tag = 0
        }
        let save = add("Save Current Recording Now", #selector(saveNow))
        save.isEnabled = status.state == .recording

        menu.addItem(.separator())
        add("Open Library…", #selector(openLibrary))
        add("Settings…", #selector(openSettings))
    }

    private func header(_ text: String) {
        let row = NSMenuItem(title: text, action: nil, keyEquivalent: "")
        row.isEnabled = false
        menu.addItem(row)
        if let warning = status.warning {
            let detail = NSMenuItem(title: warning, action: nil, keyEquivalent: "")
            detail.isEnabled = false
            menu.addItem(detail)
        }
    }

    private func meter(_ label: String, device: String?, level: Double?) {
        let row = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        row.isEnabled = false
        let name = device ?? "off"
        let mono = NSFont.monospacedSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        let text = NSMutableAttributedString(string: "\(label): \(name)\n",
                                             attributes: [.font: NSFont.menuFont(ofSize: 0)])
        text.append(NSAttributedString(string: Self.bar(level), attributes: [.font: mono,
                                       .foregroundColor: NSColor.secondaryLabelColor]))
        row.attributedTitle = text
        menu.addItem(row)
    }

    @discardableResult
    private func add(_ title: String, _ action: Selector) -> NSMenuItem {
        let row = NSMenuItem(title: title, action: action, keyEquivalent: "")
        row.target = self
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

    @objc private func pause(_ sender: NSMenuItem) {
        actions.pause(sender.tag == 0 ? nil : Date().addingTimeInterval(TimeInterval(sender.tag * 60)))
    }
    @objc private func resume() { actions.resume() }
    @objc private func saveNow() { actions.saveNow() }
    @objc private func openPrivacy(_ sender: NSMenuItem) {
        if let url = sender.representedObject as? URL { NSWorkspace.shared.open(url) }
    }
    @objc private func openLibrary() { NSWorkspace.shared.open(URL(string: "voicerecords://library")!) }
    @objc private func openSettings() { NSWorkspace.shared.open(URL(string: "voicerecords://settings")!) }

    // MARK: formatting

    static func appearance(_ status: RecorderStatus) -> (icon: String, color: NSColor, title: String) {
        if status.userPaused {
            let until = status.pausedUntil.map { "Paused until " + $0.formatted(date: .omitted, time: .shortened) }
            return ("mic.slash", .secondaryLabelColor, until ?? "Paused")
        }
        if status.warning != nil || status.state == .error {
            return ("exclamationmark.triangle.fill", .systemYellow, status.state == .recording ? "Recording (with a problem)" : "Needs attention")
        }
        switch status.state {
        case .recording: return ("record.circle.fill", .systemRed, "Recording")
        case .paused: return ("mic.slash", .secondaryLabelColor, "Paused")
        case .idle: return ("waveform", .systemGray, "Waiting for sound")
        case .error: return ("exclamationmark.triangle.fill", .systemYellow, "Recording error")
        }
    }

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
