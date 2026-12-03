import AppKit
import RecorderCore

@MainActor
final class StatusItemController: NSObject {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)

    override init() {
        super.init()
        item.button?.image = NSImage(systemSymbolName: "waveform", accessibilityDescription: "VoiceRecords — idle")
        item.button?.contentTintColor = .systemGray
        let menu = NSMenu()
        menu.addItem(withTitle: "VoiceRecords — idle", action: nil, keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(withTitle: "Open Library…", action: #selector(openLibrary), keyEquivalent: "").target = self
        item.menu = menu
    }

    func update(_ status: RecorderStatus) {
        let icon: String, color: NSColor, title: String
        if let warning = status.warning ?? (status.state == .error ? status.lastError : nil) {
            (icon, color, title) = ("exclamationmark.triangle.fill", .systemYellow, warning)
        } else {
            switch status.state {
            case .recording: (icon, color, title) = ("record.circle.fill", .systemRed, "Recording")
            case .paused: (icon, color, title) = ("mic.slash", .secondaryLabelColor, "Paused")
            case .idle: (icon, color, title) = ("waveform", .systemGray, "Waiting for sound")
            case .error: (icon, color, title) = ("exclamationmark.triangle.fill", .systemYellow, "Recording error")
            }
        }
        item.button?.image = NSImage(systemSymbolName: icon, accessibilityDescription: title)
        item.button?.contentTintColor = color
        item.button?.toolTip = title
        item.menu?.items.first?.title = title
    }

    @objc private func openLibrary() {
        NSWorkspace.shared.open(URL(string: "voicerecords://library")!)
    }
}
