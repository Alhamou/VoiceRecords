import ServiceManagement
import SwiftUI

@MainActor
enum Agent {
    static let service = SMAppService.agent(plistName: "de.hamou.VoiceRecords.Spike.Recorder.plist")
    static var status: String {
        switch service.status {
        case .enabled: "enabled"
        case .requiresApproval: "requiresApproval"
        case .notRegistered: "notRegistered"
        case .notFound: "notFound"
        @unknown default: "unknown"
        }
    }
    static func perform(_ argument: String) throws {
        switch argument {
        case "--register":
            defer {
                if service.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
            }
            try service.register()
        case "--unregister": try service.unregister()
        case "--status": break
        default: throw CocoaError(.validationMissingMandatoryProperty)
        }
    }
}

@main
struct SpikeHost: App {
    init() {
        if let command = CommandLine.arguments.dropFirst().first(where: { $0.hasPrefix("--") }) {
            do {
                try Agent.perform(command)
                print(Agent.status)
                exit(EXIT_SUCCESS)
            } catch {
                print("\(Agent.status) — \(error.localizedDescription)")
                exit(EXIT_FAILURE)
            }
        }
    }

    var body: some Scene {
        Window("VoiceRecords Spike", id: "agent") { Controls().padding() }
    }
}

struct Controls: View {
    @State private var errorMessage = ""
    var body: some View {
        VStack {
            TimelineView(.periodic(from: .now, by: 1)) { _ in Text("Agent status: \(Agent.status)") }
            HStack {
                Button("Register agent") { run("--register") }
                Button("Unregister agent") { run("--unregister") }
            }
            if !errorMessage.isEmpty { Text(errorMessage) }
        }
    }
    private func run(_ command: String) {
        do { try Agent.perform(command); errorMessage = "" }
        catch { errorMessage = error.localizedDescription }
    }
}
