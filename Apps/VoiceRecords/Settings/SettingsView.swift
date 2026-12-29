import AppKit
import ServiceManagement
import SwiftUI
import RecorderCore

/// Edits settings.json and tells the recorder to reload it over XPC.
@MainActor @Observable
final class SettingsModel {
    var settings: RecorderCore.Settings = (try? RecorderCore.Settings.load()) ?? RecorderCore.Settings() {
        didSet { if settings != oldValue { schedule() } }
    }
    private(set) var serviceStatus = Agent.status
    private(set) var inputs: [AudioDeviceInfo] = []
    private(set) var storageUsed: Int64?
    private(set) var message: String?
    private var pending: Task<Void, Never>?

    var recordingOn: Bool {
        get { serviceStatus == "enabled" }
        set { setService(newValue) }
    }

    func refresh() {
        serviceStatus = Agent.status
        inputs = AudioDevices.inputs()
        let root = URL(fileURLWithPath: settings.storageRoot)
        Task.detached {
            let size = Self.folderSize(root)
            await MainActor.run { self.storageUsed = size }
        }
    }

    private func setService(_ on: Bool) {
        do {
            if on {
                try Agent.service.register()
                if Agent.service.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
            } else {
                try Agent.service.unregister()
            }
            message = nil
        } catch { message = error.localizedDescription }
        serviceStatus = Agent.status
    }

    /// Debounced so dragging a slider doesn't restart capture on every tick.
    private func schedule() {
        pending?.cancel()
        let snapshot = settings
        pending = Task {
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }
            do {
                try snapshot.save()
                if serviceStatus == "enabled" { try await RecorderClient.reloadSettings() }
                message = nil
            } catch { message = "Could not apply settings: \(error.localizedDescription)" }
        }
    }

    func chooseStorageFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = URL(fileURLWithPath: settings.storageRoot)
        panel.prompt = "Use Folder"
        if panel.runModal() == .OK, let url = panel.url { settings.storageRoot = url.path; refresh() }
    }

    nonisolated static func folderSize(_ root: URL) -> Int64 {
        guard let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.fileSizeKey]) else { return 0 }
        var total: Int64 = 0
        for case let url as URL in files {
            total += Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
        return total
    }
}

struct SettingsView: View {
    @Bindable var model: SettingsModel

    var body: some View {
        TabView {
            Tab { GeneralTab(model: model) } label: {
                Label { Text("General") } icon: { RecorderIcon.settings.glyph }
            }
            Tab { MenuBarTab(selection: $model.settings.menuBarIcon) } label: {
                Label { Text("Menu Bar") } icon: { RecorderIcon.status(model.settings.menuBarIcon, .idle).glyph }
            }
            Tab { SourcesTab(model: model) } label: {
                Label { Text("Microphone") } icon: { RecorderIcon.mic.glyph }
            }
            Tab { ExcludedApps(ids: $model.settings.excludedBundleIDs) } label: {
                Label { Text("Excluded Apps") } icon: { RecorderIcon.excludedApps.glyph }
            }
            Tab { StorageTab(model: model) } label: {
                Label { Text("Storage") } icon: { RecorderIcon.storage.glyph }
            }
        }
        .formStyle(.grouped)
        .frame(width: 560, height: 420)
        .onAppear { model.refresh() }
        .safeAreaInset(edge: .bottom) {
            if let message = model.message {
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red).font(.callout).padding(12)
            }
        }
    }
}

private struct GeneralTab: View {
    @Bindable var model: SettingsModel

    var body: some View {
        Form {
            Section {
                Toggle(isOn: $model.recordingOn) {
                    HStack(spacing: 12) {
                        Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 42, height: 42)
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Launch recorder at login").font(.headline)
                            Text("Recording starts only when you press Start.").font(.callout).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            Section("Audio quality") {
                Picker("Audio quality", selection: $model.settings.quality) {
                    Text("Small").tag(RecorderCore.Settings.Quality.small)
                    Text("Balanced").tag(RecorderCore.Settings.Quality.balanced)
                    Text("High").tag(RecorderCore.Settings.Quality.high)
                }
                .labelsHidden().pickerStyle(.segmented)
                Text(qualityDescription).font(.callout).foregroundStyle(.secondary)
            }
            Section("Privacy") {
                privacy(.system, pane: "Privacy_AudioCapture")
                privacy(.mic, pane: "Privacy_Microphone")
            }
        }
    }

    private var qualityDescription: String {
        switch model.settings.quality {
        case .small: "AAC · 32 kbps per mono track"
        case .balanced: "AAC · 48 kbps per mono track"
        case .high: "AAC · 96 kbps stereo system audio, 64 kbps mono microphone"
        }
    }

    private func privacy(_ source: SessionMeta.Source, pane: String) -> some View {
        HStack(spacing: 10) {
            TrackBadge(source: source)
            Text(source.label)
            Spacer()
            Button("Open Settings…") {
                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?" + pane) {
                    NSWorkspace.shared.open(url)
                }
            }
            .accessibilityLabel("Open \(source.label) privacy settings")
        }
    }
}

private struct MenuBarTab: View {
    @Binding var selection: RecorderCore.Settings.MenuBarIcon
    private let states: [RecorderStatus.State] = [.idle, .recording, .paused]

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Menu bar icon").font(.title2.weight(.semibold))
            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    Spacer()
                    ForEach(states, id: \.self) { state in
                        Text(RecorderIcon.title(state)).font(.callout.weight(.medium))
                            .foregroundStyle(.secondary).frame(width: 96)
                    }
                }
                .padding(.horizontal, 12).padding(.vertical, 10)
                ForEach(RecorderCore.Settings.MenuBarIcon.allCases, id: \.self) { style in
                    Divider()
                    Button {
                        selection = style
                    } label: {
                        HStack(spacing: 0) {
                            Image(systemName: selection == style ? "largecircle.fill.circle" : "circle")
                                .foregroundStyle(selection == style ? Color.accentColor : Color.secondary)
                                .font(.title3)
                            Text(label(style)).padding(.leading, 10)
                            Spacer()
                            ForEach(states, id: \.self) { state in
                                RecorderIcon.status(style, state).glyph.frame(width: 96)
                            }
                        }
                        .padding(.horizontal, 12).frame(height: 54)
                        .background(selection == style ? Color.accentColor.opacity(0.08) : .clear)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(label(style))
                    .accessibilityAddTraits(selection == style ? .isSelected : [])
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 14)).audioSurface(radius: 14)
            Text("The icon turns red while recording, even when the library window is closed.")
                .font(.callout).foregroundStyle(.secondary)
        }
        .padding(24)
    }

    private func label(_ style: RecorderCore.Settings.MenuBarIcon) -> String {
        switch style {
        case .signal: "Signal"
        case .microphone: "Microphone"
        case .disc: "Disc"
        }
    }
}

private struct SourcesTab: View {
    @Bindable var model: SettingsModel

    var body: some View {
        Form {
            Section {
                Picker("Microphone", selection: $model.settings.micDeviceUID) {
                    Text("Automatic").tag(String?.none)
                    devices(model.inputs.filter { !$0.isVirtual }, selected: model.settings.micDeviceUID)
                }
            } header: {
                Text("Recording input")
            } footer: {
                if let uid = model.settings.micDeviceUID, !model.inputs.contains(where: { $0.uid == uid && !$0.isVirtual }) {
                    Text("Your selected microphone is unavailable. VoiceRecords will use automatic selection until it reconnects.")
                }
            }
            Section {
                Picker("Preferred wired mic", selection: $model.settings.preferredMicUID) {
                    Text("First USB mic, then built-in").tag(String?.none)
                    devices(model.inputs.filter { !$0.isVirtual && !$0.isBluetooth }, selected: model.settings.preferredMicUID)
                }
                Picker("Bluetooth headset mic", selection: $model.settings.bluetoothMic) {
                    Text("Only during calls").tag(RecorderCore.Settings.BluetoothMic.duringCallsOnly)
                    Text("Always").tag(RecorderCore.Settings.BluetoothMic.always)
                    Text("Never").tag(RecorderCore.Settings.BluetoothMic.never)
                }
            } header: {
                Text("Automatic selection")
            } footer: {
                Text("Using a Bluetooth microphone can lower headphone playback quality. Select “Only during calls” to use it when a call app is active.")
            }
        }
        .onAppear { model.refresh() }
    }

    @ViewBuilder private func devices(_ devices: [AudioDeviceInfo], selected: String?) -> some View {
        if let selected, !devices.contains(where: { $0.uid == selected }) {
            Text("Unavailable microphone").tag(Optional(selected)).disabled(true)
        }
        ForEach(devices) { device in
            Text(device.name + (device.isBluetooth ? " (Bluetooth)" : "")).tag(Optional(device.uid))
        }
    }
}

private struct ExcludedApps: View {
    @Binding var ids: [String]
    @State private var choice = ""

    private var running: [NSRunningApplication] {
        NSWorkspace.shared.runningApplications
            .filter { app in
                guard let id = app.bundleIdentifier else { return false }
                return app.activationPolicy == .regular && id != Bundle.main.bundleIdentifier && !ids.contains(id)
            }
            .sorted { ($0.localizedName ?? "") < ($1.localizedName ?? "") }
    }

    var body: some View {
        Form {
            Section {
                Picker("Add running app", selection: $choice) {
                    Text("Choose…").tag("")
                    ForEach(running, id: \.processIdentifier) { app in
                        if let id = app.bundleIdentifier { Text(app.localizedName ?? id).tag(id) }
                    }
                }
                .onChange(of: choice) { _, id in
                    if !id.isEmpty, !ids.contains(id) { ids.append(id) }
                    choice = ""
                }
            } footer: {
                Text("Audio from these apps is excluded from the system audio track. The microphone can still pick up sound from your speakers.")
            }
            if ids.isEmpty {
                ContentUnavailableView("No excluded apps", systemImage: "app.badge")
            } else {
                Section("Excluded apps") {
                    ForEach(ids, id: \.self) { id in
                        let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id)
                        let name = url.map { FileManager.default.displayName(atPath: $0.path) } ?? id
                        HStack(spacing: 10) {
                            if let url {
                                Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable().frame(width: 28, height: 28)
                            }
                            Text(name)
                            Spacer()
                            Button { ids.removeAll { $0 == id } } label: { Image(systemName: "minus.circle") }
                                .buttonStyle(.borderless).accessibilityLabel("Stop excluding \(name)")
                        }
                    }
                }
            }
        }
    }
}

private struct StorageTab: View {
    @Bindable var model: SettingsModel

    var body: some View {
        Form {
            Section("Local recordings") {
                HStack(spacing: 12) {
                    Image(systemName: "folder.fill").font(.title).foregroundStyle(.blue)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(model.settings.storageRoot).lineLimit(1).truncationMode(.middle)
                            .help(model.settings.storageRoot)
                        Text(model.storageUsed.map {
                            ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) + " used"
                        } ?? "Calculating size…").foregroundStyle(.secondary).font(.callout)
                    }
                    Spacer()
                    Button("Change…") { model.chooseStorageFolder() }
                }
            }
            Section {
                LabeledContent("Keep recordings for") {
                    Stepper(model.settings.retentionDays == 0 ? "Forever" : "\(model.settings.retentionDays) days",
                            value: $model.settings.retentionDays, in: 0...3650, step: 1)
                }
                LabeledContent("Maximum size") {
                    Stepper(model.settings.maxStorageGB == 0 ? "No limit" : "\(Int(model.settings.maxStorageGB)) GB",
                            value: $model.settings.maxStorageGB, in: 0...2000, step: 5)
                }
            } header: {
                Text("Automatic cleanup")
            } footer: {
                Label("Oldest recordings move to the Trash first. Favorites are always kept.", systemImage: "star.fill")
            }
        }
    }
}
