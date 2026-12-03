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

    @discardableResult
    static func setPaused(_ paused: Bool, until: Date?) async throws -> Bool {
        try await Task.detached {
            try call { recorder, done in
                recorder.setPaused(paused, untilEpoch: until?.timeIntervalSince1970 ?? 0) { done($0) }
            }
        }.value
    }

    @discardableResult
    static func reloadSettings() async throws -> Bool {
        try await Task.detached { try call { recorder, done in recorder.reloadSettings { done($0) } } }.value
    }

    @discardableResult
    static func closeCurrentSession() async throws -> Bool {
        try await Task.detached { try call { recorder, done in recorder.closeCurrentSession { done($0) } } }.value
    }

    static func requestMicPermission() async throws -> Bool {
        try await Task.detached { try call { recorder, done in recorder.requestMicPermission { done($0) } } }.value
    }
}
