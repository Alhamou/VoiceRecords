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
        case start = "--start", pause = "--pause", resume = "--resume", stop = "--stop"

        @MainActor
        func run() throws -> String {
            switch self {
            case .register: try Agent.service.register()
            case .unregister: try Agent.service.unregister()
            case .status: break
            case .xpcStatus: return try RecorderClient.statusJSON()
            case .start: return try RecorderClient.performJSON(.start)
            case .pause: return try RecorderClient.performJSON(.pause)
            case .resume: return try RecorderClient.performJSON(.resume)
            case .stop: return try RecorderClient.performJSON(.stop)
            }
            return Agent.status
        }
    }
}
