import Foundation
import OSLog
import RecorderCore

final class XPCListener: NSObject, NSXPCListenerDelegate {
    private let listener = NSXPCListener(machServiceName: RecorderService.machName)

    func start() {
        listener.setConnectionCodeSigningRequirement(RecorderService.signingRequirement)
        listener.delegate = self
        listener.resume()
    }

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        connection.exportedInterface = NSXPCInterface(with: RecorderXPCProtocol.self)
        connection.exportedObject = IdleRecorder()
        connection.resume()
        return true
    }
}

private final class IdleRecorder: NSObject, RecorderXPCProtocol {
    func status(reply: @escaping (Data) -> Void) {
        var snapshot = RecorderStatus()
        let home = FileManager.default.homeDirectoryForCurrentUser
        snapshot.freeDiskSpaceBytes = try? home.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            .volumeAvailableCapacityForImportantUsage
        do {
            reply(try JSONEncoder().encode(snapshot))
        } catch {
            Logger(subsystem: "de.hamou.VoiceRecords", category: "XPC").error("Status encoding failed: \(error)")
            reply(Data())
        }
    }

    func setPaused(_ paused: Bool, untilEpoch: Double, reply: @escaping (Bool) -> Void) { reply(false) }
    func reloadSettings(reply: @escaping (Bool) -> Void) { reply(false) }
    func closeCurrentSession(reply: @escaping (Bool) -> Void) { reply(false) }
    func requestMicPermission(reply: @escaping (Bool) -> Void) { reply(false) }
}
