import AppKit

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

    @objc private func openLibrary() {
        NSWorkspace.shared.open(URL(string: "voicerecords://library")!)
    }
}
