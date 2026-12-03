import AVFoundation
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
    func rename(_ sessionID: String, title: String, reply: @escaping (Bool) -> Void) {
        reply((try? engine.rename(sessionID, title: title)) == true)
    }

    func status(reply: @escaping (Data) -> Void) {
        let snapshot = engine.snapshot()
        do {
            reply(try JSONEncoder().encode(snapshot))
        } catch {
            Logger(subsystem: "de.hamou.VoiceRecords", category: "XPC").error("Status encoding failed: \(error)")
            reply(Data())
        }
    }

    func start(reply: @escaping (Data) -> Void) {
        reply((try? JSONEncoder().encode(engine.perform(.start))) ?? Data())
    }
    func pause(reply: @escaping (Data) -> Void) {
        reply((try? JSONEncoder().encode(engine.perform(.pause))) ?? Data())
    }
    func resume(reply: @escaping (Data) -> Void) {
        reply((try? JSONEncoder().encode(engine.perform(.resume))) ?? Data())
    }
    func stop(reply: @escaping (Data) -> Void) {
        reply((try? JSONEncoder().encode(engine.perform(.stop))) ?? Data())
    }
    func reloadSettings(reply: @escaping (Bool) -> Void) {
        do { try engine.reloadSettings(); reply(true) } catch {
            Logger(subsystem: "de.hamou.VoiceRecords", category: "XPC").error("Reload settings failed: \(error.localizedDescription, privacy: .public)")
            reply(false)
        }
    }
    /// The prompt is shown for the recorder (attributed to VoiceRecords.app by TCC); the engine
    /// starts the mic on its next device scan once access is granted.
    func requestMicPermission(reply: @escaping (Bool) -> Void) {
        nonisolated(unsafe) let reply = reply   // NSXPC reply blocks are safe to call from any thread
        AVCaptureDevice.requestAccess(for: .audio) { reply($0) }
    }
}
