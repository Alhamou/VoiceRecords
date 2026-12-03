import SwiftUI

struct LibraryView: View {
    @Environment(\.scenePhase) private var scenePhase
    @State private var registration = Agent.status
    @State private var response = ""
    @State private var registrationError = ""
    @State private var refreshID = UUID()

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Library").font(.largeTitle)
            Text("Recordings will appear here.")
            GroupBox("Recorder") {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Service: \(registration)")
                    HStack {
                        Button("Register") { run(.register) }
                        Button("Unregister") { run(.unregister) }
                        Button("Refresh") { refreshID = UUID() }
                    }
                    if !registrationError.isEmpty { Text(registrationError) }
                    Text("XPC: \(response)").textSelection(.enabled)
                }.frame(maxWidth: .infinity, alignment: .leading).padding(8)
            }
        }
        .padding(24)
        .frame(minWidth: 460, minHeight: 260)
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { refreshID = UUID() }
        }
        .task(id: refreshID) {
            registration = Agent.status
            response = "Checking…"
            let message = await Task.detached {
                do { return try RecorderClient.statusJSON() }
                catch { return error.localizedDescription }
            }.value
            if !Task.isCancelled { response = message }
        }
    }

    private func run(_ command: Agent.Command) {
        do {
            _ = try command.run()
            registrationError = ""
        } catch {
            registrationError = error.localizedDescription
        }
        refreshID = UUID()
    }
}
