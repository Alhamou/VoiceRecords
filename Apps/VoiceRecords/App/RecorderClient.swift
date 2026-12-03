import Foundation
import RecorderCore
import Synchronization

/// Short-lived XPC calls to the recorder agent. Each call opens its own connection and waits at
/// most 5 s, so callers on the main actor should go through the `async` wrappers.
enum RecorderClient {
    private static func call<T: Sendable>(_ body: (RecorderXPCProtocol, @escaping @Sendable (T) -> Void) -> Void) throws -> T {
        let connection = NSXPCConnection(machServiceName: RecorderService.machName)
        connection.remoteObjectInterface = NSXPCInterface(with: RecorderXPCProtocol.self)
        connection.setCodeSigningRequirement(RecorderService.signingRequirement)
        connection.resume()
        defer { connection.invalidate() }

        let result = Mutex<Result<T, Error>?>(nil)
        let ready = DispatchSemaphore(value: 0)
        let proxy = connection.remoteObjectProxyWithErrorHandler { error in
            result.withLock { if $0 == nil { $0 = .failure(error) } }
            ready.signal()
        }
        guard let recorder = proxy as? RecorderXPCProtocol else { throw CocoaError(.xpcConnectionInvalid) }
        body(recorder) { value in
            result.withLock { if $0 == nil { $0 = .success(value) } }
            ready.signal()
        }
        guard ready.wait(timeout: .now() + 5) == .success,
              let response = result.withLock({ $0 }) else { throw URLError(.timedOut) }
        return try response.get()
    }

    // The CLI (`--xpc-status`) waits here directly.
    static func statusJSON() throws -> String {
        let data: Data = try call { recorder, done in recorder.status { done($0) } }
        _ = try JSONDecoder().decode(RecorderStatus.self, from: data)
        return String(decoding: data, as: UTF8.self)
    }

    static func status() async throws -> RecorderStatus {
        try await Task.detached {
            let data: Data = try call { recorder, done in recorder.status { done($0) } }
            return try JSONDecoder().decode(RecorderStatus.self, from: data)
        }.value
    }

    /// For the `--start/--pause/--resume/--stop` command-line flags (testing without the UI).
    static func performJSON(_ command: RecordingEngine.Command) throws -> String {
        let data: Data = try call { recorder, done in
            switch command {
            case .start: recorder.start(reply: done)
            case .pause: recorder.pause(reply: done)
            case .resume: recorder.resume(reply: done)
            case .stop: recorder.stop(reply: done)
            }
        }
        return String(decoding: data, as: UTF8.self)
    }

    static func perform(_ command: RecordingEngine.Command) async throws -> RecorderStatus {
        try await Task.detached {
            let data: Data = try call { recorder, done in
                switch command {
                case .start: recorder.start(reply: done)
                case .pause: recorder.pause(reply: done)
                case .resume: recorder.resume(reply: done)
                case .stop: recorder.stop(reply: done)
                }
            }
            return try JSONDecoder().decode(RecorderStatus.self, from: data)
        }.value
    }
    @discardableResult
    static func reloadSettings() async throws -> Bool {
        try await Task.detached { try call { recorder, done in recorder.reloadSettings { done($0) } } }.value
    }

    static func rename(_ id: String, title: String) async throws -> Bool {
        try await Task.detached { try call { recorder, done in recorder.rename(id, title: title, reply: done) } }.value
    }

    static func requestMicPermission() async throws -> Bool {
        try await Task.detached { try call { recorder, done in recorder.requestMicPermission { done($0) } } }.value
    }
}
