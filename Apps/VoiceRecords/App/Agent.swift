import Foundation
import ServiceManagement

@MainActor
enum Agent {
    static let service = SMAppService.agent(plistName: "de.hamou.VoiceRecords.Recorder.plist")

    static var status: String {
        switch service.status {
        case .enabled: "enabled"
        case .requiresApproval: "requiresApproval"
        case .notRegistered: "notRegistered"
        case .notFound: "notFound"
        @unknown default: "unknown"
        }
    }

    enum Command: String {
        case register = "--register", unregister = "--unregister", status = "--status", xpcStatus = "--xpc-status"

        @MainActor
        func run() throws -> String {
            switch self {
            case .register: try Agent.service.register()
            case .unregister: try Agent.service.unregister()
            case .status: break
            case .xpcStatus: return try RecorderClient.statusJSON()
            }
            return Agent.status
        }
    }
}
