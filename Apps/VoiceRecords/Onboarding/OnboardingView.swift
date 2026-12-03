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

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(spacing: 14) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 64, height: 64)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Welcome to VoiceRecords").font(.title.weight(.semibold))
                    Text("Press Start to record what your Mac plays and what you say. Recordings stay on this Mac.")
                        .foregroundStyle(.secondary)
                }
            }

            step(1, "Launch the recorder at login", done: service == "enabled") {
                Button("Turn On") { turnOn() }
            } detail: {
                service == "requiresApproval" ? "Allow VoiceRecords in System Settings → Login Items." : nil
            }

            step(2, "Allow the microphone", done: mic == .granted) {
                Button("Allow") { Task { await askMic() } }.disabled(service != "enabled")
            } detail: {
                mic == .denied ? "Microphone access is off. Turn it on in System Settings → Privacy & Security → Microphone." : nil
            }

            Label("macOS asks for system audio access the first time you press Start.", systemImage: "speaker.wave.2")
                .font(.callout).foregroundStyle(.secondary)

            if let error { Text(error).font(.caption).foregroundStyle(.red) }
            Spacer(minLength: 0)
            HStack {
                Text("You can change everything later in Settings.").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button(service == "enabled" && mic == .granted ? "Done" : "Skip for Now") { done() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(28)
        .frame(width: 560, height: 440)
        .task {
            while !Task.isCancelled {
                await refresh()
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    private func step(_ number: Int, _ title: String, done: Bool,
                      @ViewBuilder action: () -> some View, detail: () -> String?) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: done ? "checkmark.circle.fill" : "\(number).circle")
                .font(.title2).foregroundStyle(done ? .green : .secondary)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline)
                if let text = detail() { Text(text).font(.caption).foregroundStyle(.secondary) }
            }
            Spacer()
            if !done { action() }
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
