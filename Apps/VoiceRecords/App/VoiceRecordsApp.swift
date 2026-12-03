import SwiftUI

@main
struct VoiceRecordsApp: App {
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
            LibraryView()
                .onOpenURL { url in
                    if url.scheme == "voicerecords", url.host == "library" {
                        NSApp.activate(ignoringOtherApps: true)
                    }
                }
        }
        .handlesExternalEvents(matching: ["library"])
    }
}
