import Foundation
import OSLog
import RecorderCore

final class XPCListener: NSObject, NSXPCListenerDelegate {
    private let listener = NSXPCListener(machServiceName: RecorderService.machName)

    private let recorder: RecorderEndpoint
    init(engine: RecordingEngine) { recorder = RecorderEndpoint(engine: engine) }

    func start() {
        listener.setConnectionCodeSigningRequirement(RecorderService.signingRequirement)
        listener.delegate = self
        listener.resume()
    }

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        connection.exportedInterface = NSXPCInterface(with: RecorderXPCProtocol.self)
        connection.exportedObject = recorder
        connection.resume()
        return true
    }
}

private final class RecorderEndpoint: NSObject, RecorderXPCProtocol {
    private let engine: RecordingEngine
    init(engine: RecordingEngine) { self.engine = engine }
    func status(reply: @escaping (Data) -> Void) {
        let snapshot = engine.snapshot()
        do {
            reply(try JSONEncoder().encode(snapshot))
        } catch {
            Logger(subsystem: "de.hamou.VoiceRecords", category: "XPC").error("Status encoding failed: \(error)")
            reply(Data())
        }
    }

    func setPaused(_ paused: Bool, untilEpoch: Double, reply: @escaping (Bool) -> Void) {
        engine.pause(paused, until: untilEpoch > 0 ? Date(timeIntervalSince1970: untilEpoch) : nil)
        reply(true)
    }
    func reloadSettings(reply: @escaping (Bool) -> Void) { reply(false) }
    func closeCurrentSession(reply: @escaping (Bool) -> Void) { reply(false) }
    func requestMicPermission(reply: @escaping (Bool) -> Void) { reply(false) }
}
