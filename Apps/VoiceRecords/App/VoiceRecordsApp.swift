import SwiftUI

@main
struct VoiceRecordsApp: App {
    @AppStorage("onboardingDone") private var onboardingDone = false

    @State private var preferences = SettingsModel()
    @State private var searchRequest = 0

    init() {
        if let flag = CommandLine.arguments.dropFirst().first(where: { $0.hasPrefix("--") }) {
            guard let command = Agent.Command(rawValue: flag) else {
                print("Unknown command: \(flag)")
                exit(EXIT_FAILURE)
            }
            do {
                print(try command.run())
                exit(EXIT_SUCCESS)
            } catch {
                print("\(flag) failed: \(error.localizedDescription)")
                exit(EXIT_FAILURE)
            }
        }
    }

    var body: some Scene {
        Window("VoiceRecords", id: "library") {
            RootView(onboardingDone: $onboardingDone, searchRequest: searchRequest)
                .environment(preferences)
        }
        .defaultSize(width: 1000, height: 720)
        .handlesExternalEvents(matching: ["library", "settings"])
        .commands {
            CommandGroup(after: .textEditing) {
                Button("Find Recordings…") { searchRequest += 1 }
                    .keyboardShortcut("f")
                    .disabled(!onboardingDone)
            }
            CommandGroup(after: .appInfo) {
                Button("Run Setup Again…") { onboardingDone = false }
            }
        }

        Settings {
            SettingsView(model: preferences)
        }
    }
}

private struct RootView: View {
    @Binding var onboardingDone: Bool
    let searchRequest: Int
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        LibraryView(searchRequest: searchRequest)
            .sheet(isPresented: Binding(get: { !onboardingDone }, set: { onboardingDone = !$0 })) {
                OnboardingView { onboardingDone = true }
            }
            .onOpenURL { url in
                guard url.scheme == "voicerecords" else { return }
                NSApp.activate()
                if url.host == "settings" { openSettings() }
            }
    }
}
