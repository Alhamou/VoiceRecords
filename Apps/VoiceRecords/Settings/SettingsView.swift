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
    private(set) var inputs: [AudioDeviceInfo] = AudioDevices.inputs()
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
    @State private var model = SettingsModel()

    var body: some View {
        TabView {
            GeneralTab(model: model).tabItem { Label("General", systemImage: "gearshape") }
            SourcesTab(model: model).tabItem { Label("Sources", systemImage: "mic") }
            DetectionTab(model: model).tabItem { Label("Detection", systemImage: "waveform.badge.magnifyingglass") }
            StorageTab(model: model).tabItem { Label("Storage", systemImage: "internaldrive") }
        }
        .frame(width: 560)
        .padding(20)
        .onAppear { model.refresh() }
        .overlay(alignment: .bottom) {
            if let message = model.message {
                Text(message).font(.caption).foregroundStyle(.red).padding(.bottom, 4)
            }
        }
    }
}

private struct GeneralTab: View {
    @Bindable var model: SettingsModel
    var body: some View {
        Form {
            Toggle("Record in the background", isOn: $model.recordingOn)
            Text(model.recordingOn
                 ? "The recorder starts at login and keeps running when this window is closed."
                 : "Nothing is recorded while this is off.")
                .font(.caption).foregroundStyle(.secondary)
            LabeledContent("Service", value: model.serviceStatus)
            Section("Privacy") {
                Button("Microphone Settings…") {
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")!)
                }
                Button("System Audio Recording Settings…") {
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AudioCapture")!)
                }
                Text("Recordings never leave this Mac.").font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

private struct SourcesTab: View {
    @Bindable var model: SettingsModel
    var body: some View {
        Form {
            Toggle("Record system audio (everything the Mac plays)", isOn: $model.settings.recordSystem)
            Toggle("Record microphone", isOn: $model.settings.recordMic)
            Picker("Microphone", selection: $model.settings.micDeviceUID) {
                Text("Automatic (recommended)").tag(String?.none)
                ForEach(model.inputs.filter { !$0.isVirtual }) { device in
                    Text(device.name + (device.isBluetooth ? " (Bluetooth)" : "")).tag(String?.some(device.uid))
                }
            }
            .disabled(!model.settings.recordMic)
            Picker("Preferred wired mic", selection: $model.settings.preferredMicUID) {
                Text("First USB mic, then built-in").tag(String?.none)
                ForEach(model.inputs.filter { !$0.isVirtual && !$0.isBluetooth }) { device in
                    Text(device.name).tag(String?.some(device.uid))
                }
            }
            .disabled(!model.settings.recordMic)
            Picker("Bluetooth headset mic", selection: $model.settings.bluetoothMic) {
                Text("Only during calls").tag(RecorderCore.Settings.BluetoothMic.duringCallsOnly)
                Text("Always").tag(RecorderCore.Settings.BluetoothMic.always)
                Text("Never").tag(RecorderCore.Settings.BluetoothMic.never)
            }
            Text("Opening a Bluetooth mic switches AirPods and headsets to call quality. During a Teams, Zoom or WhatsApp call they are in call mode anyway, so the call is recorded from the mic you talk into.")
                .font(.caption).foregroundStyle(.secondary)
            Section("Don't record these apps") {
                ExcludedApps(ids: $model.settings.excludedBundleIDs)
            }
        }
        .formStyle(.grouped)
        .onAppear { model.refresh() }
    }
}

private struct ExcludedApps: View {
    @Binding var ids: [String]
    @State private var choice = ""

    private var running: [NSRunningApplication] {
        NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && $0.bundleIdentifier != nil && !ids.contains($0.bundleIdentifier!) }
            .sorted { ($0.localizedName ?? "") < ($1.localizedName ?? "") }
    }

    var body: some View {
        ForEach(ids, id: \.self) { id in
            HStack {
                Text(NSWorkspace.shared.urlForApplication(withBundleIdentifier: id)
                    .map { FileManager.default.displayName(atPath: $0.path) } ?? id)
                Spacer()
                Button(role: .destructive) { ids.removeAll { $0 == id } } label: { Image(systemName: "minus.circle") }
                    .buttonStyle(.borderless)
            }
        }
        Picker("Add running app", selection: $choice) {
            Text("Choose…").tag("")
            ForEach(running, id: \.processIdentifier) { app in
                Text(app.localizedName ?? app.bundleIdentifier!).tag(app.bundleIdentifier!)
            }
        }
        .onChange(of: choice) { _, id in
            if !id.isEmpty, !ids.contains(id) { ids.append(id) }
            choice = ""
        }
    }
}

private struct DetectionTab: View {
    @Bindable var model: SettingsModel
    var body: some View {
        Form {
            Toggle("Record continuously (don't skip silence)", isOn: $model.settings.continuousMode)
            Group {
                LabeledContent("System sound threshold") {
                    Slider(value: $model.settings.systemThresholdDb, in: -80 ... -20, step: 1)
                    Text("\(Int(model.settings.systemThresholdDb)) dB").monospacedDigit().frame(width: 56)
                }
                LabeledContent("Microphone threshold") {
                    Slider(value: $model.settings.micThresholdDb, in: -80 ... -20, step: 1)
                    Text("\(Int(model.settings.micThresholdDb)) dB").monospacedDigit().frame(width: 56)
                }
                LabeledContent("End a recording after silence of") {
                    Stepper("\(Int(model.settings.silenceTimeoutSec)) s",
                            value: $model.settings.silenceTimeoutSec, in: 5...600, step: 5)
                }
            }
            .disabled(model.settings.continuousMode)
            LabeledContent("Split files every") {
                Stepper("\(Int(model.settings.maxSegmentMinutes)) min",
                        value: $model.settings.maxSegmentMinutes, in: 1...60, step: 1)
            }
            Text("Lower thresholds catch quieter sound. Shorter files lose less if the Mac crashes.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .formStyle(.grouped)
    }
}

private struct StorageTab: View {
    @Bindable var model: SettingsModel
    var body: some View {
        Form {
            LabeledContent("Folder") {
                Text(model.settings.storageRoot).lineLimit(1).truncationMode(.middle)
                Button("Change…") { model.chooseStorageFolder() }
            }
            LabeledContent("Used", value: model.storageUsed.map {
                ByteCountFormatter.string(fromByteCount: $0, countStyle: .file)
            } ?? "…")
            LabeledContent("Keep recordings for") {
                Stepper(model.settings.retentionDays == 0 ? "forever" : "\(model.settings.retentionDays) days",
                        value: $model.settings.retentionDays, in: 0...3650, step: 1)
            }
            LabeledContent("Maximum size") {
                Stepper(model.settings.maxStorageGB == 0 ? "no limit" : "\(Int(model.settings.maxStorageGB)) GB",
                        value: $model.settings.maxStorageGB, in: 0...2000, step: 5)
            }
            Text("Oldest recordings move to the Trash first. Starred recordings are always kept.")
                .font(.caption).foregroundStyle(.secondary)
            Picker("System audio quality", selection: $model.settings.systemBitrate) {
                Text("Small (64 kbps)").tag(64_000); Text("Good (96 kbps)").tag(96_000); Text("High (160 kbps)").tag(160_000)
            }
            Picker("Microphone quality", selection: $model.settings.micBitrate) {
                Text("Small (48 kbps)").tag(48_000); Text("Good (64 kbps)").tag(64_000); Text("High (96 kbps)").tag(96_000)
            }
        }
        .formStyle(.grouped)
    }
}
