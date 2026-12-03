import Foundation
import RecorderCore
import Synchronization

enum RecorderClient {
    // The CLI waits here directly. UI callers run this bounded request off the main actor.
    static func statusJSON() throws -> String {
        let connection = NSXPCConnection(machServiceName: RecorderService.machName)
        connection.remoteObjectInterface = NSXPCInterface(with: RecorderXPCProtocol.self)
        connection.setCodeSigningRequirement(RecorderService.signingRequirement)
        connection.resume()
        defer { connection.invalidate() }

        let result = Mutex<Result<Data, Error>?>(nil)
        let ready = DispatchSemaphore(value: 0)
        let proxy = connection.remoteObjectProxyWithErrorHandler { error in
            result.withLock { $0 = .failure(error) }
            ready.signal()
        }
        guard let recorder = proxy as? RecorderXPCProtocol else { throw CocoaError(.xpcConnectionInvalid) }
        recorder.status { data in
            result.withLock { $0 = .success(data) }
            ready.signal()
        }
        guard ready.wait(timeout: .now() + 5) == .success,
              let response = result.withLock({ $0 }) else { throw URLError(.timedOut) }
        let data = try response.get()
        _ = try JSONDecoder().decode(RecorderStatus.self, from: data)
        return String(decoding: data, as: UTF8.self)
    }
}
