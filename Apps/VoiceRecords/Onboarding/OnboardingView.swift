import AppKit
import ServiceManagement
import SwiftUI
import RecorderCore

/// First-run setup: turn the recorder on, grant the microphone, prove system audio is captured.
struct OnboardingView: View {
    var done: () -> Void
    @State private var service = Agent.status
    @State private var mic: RecorderStatus.Permission = .unknown
    @State private var error: String?

    private var ready: Bool { service == "enabled" && mic == .granted }

    var body: some View {
        VStack(spacing: 22) {
            VStack(spacing: 8) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 80, height: 80)
                Text("Welcome to VoiceRecords").font(.system(.title, design: .rounded, weight: .bold))
                Text("Record your Mac and microphone on separate tracks.\nYour recordings stay on this Mac.")
                    .multilineTextAlignment(.center).foregroundStyle(.secondary)
            }
            VStack(spacing: 16) {
                step("waveform", color: .blue, title: "Launch recorder at login", done: service == "enabled",
                     detail: service == "requiresApproval" ? "Allow VoiceRecords in Login Items in System Settings." :
                        "You choose when to start and stop recording.") {
                    Button("Turn On") { turnOn() }
                }
                Divider().padding(.leading, 46)
                step("mic.fill", color: .orange, title: "Allow microphone access", done: mic == .granted,
                     detail: mic == .denied ? "Enable VoiceRecords in Privacy & Security → Microphone." :
                        "Capture your voice with the selected microphone.") {
                    if mic == .denied {
                        Button("Settings…") {
                            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")!)
                        }
                    } else {
                        Button("Allow") { Task { await askMic() } }.disabled(service != "enabled")
                    }
                }
            }
            .padding(18).audioSurface()
            Label("macOS asks for system audio access when you first press Start.", systemImage: "speaker.wave.2")
                .font(.callout).foregroundStyle(.secondary)
            if let error { Text(error).font(.caption).foregroundStyle(.red) }
            HStack {
                Text("You can change access in Settings.").font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button(ready ? "Done" : "Skip for Now") { done() }
                    .keyboardShortcut(.defaultAction).controlSize(.large)
            }
        }
        .padding(28).frame(width: 556)
        .task {
            while !Task.isCancelled {
                await refresh()
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    private func step(_ icon: String, color: Color, title: String, done: Bool, detail: String,
                      @ViewBuilder action: () -> some View) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon).foregroundStyle(color)
                .frame(width: 34, height: 34)
                .background(color.opacity(0.14), in: RoundedRectangle(cornerRadius: 10))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.headline)
                Text(detail).font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            if done {
                Image(systemName: "checkmark.circle.fill").font(.title2).foregroundStyle(.green)
                    .accessibilityLabel("Enabled")
            } else {
                action()
            }
        }
    }

    private func refresh() async {
        service = Agent.status
        guard service == "enabled", let status = try? await RecorderClient.status() else { return }
        mic = status.microphonePermission
    }

    private func turnOn() {
        do {
            try Agent.service.register()
            if Agent.service.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
            error = nil
        } catch { self.error = error.localizedDescription }
        service = Agent.status
    }

    private func askMic() async {
        do { _ = try await RecorderClient.requestMicPermission() } catch { self.error = error.localizedDescription }
        await refresh()
    }

}
