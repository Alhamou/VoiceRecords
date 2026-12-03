import Foundation

public enum RecorderService {
    public static let machName = "de.hamou.VoiceRecords.Recorder.xpc"
    public static let signingRequirement = #"anchor apple generic and certificate leaf[subject.OU] = "9YQSNGHYX6""#
}

@objc public protocol RecorderXPCProtocol {
    func start(reply: @escaping (Data) -> Void)
    func pause(reply: @escaping (Data) -> Void)
    func resume(reply: @escaping (Data) -> Void)
    func stop(reply: @escaping (Data) -> Void)
    func rename(_ sessionID: String, title: String, reply: @escaping (Bool) -> Void)
    func status(reply: @escaping (Data) -> Void)
    func reloadSettings(reply: @escaping (Bool) -> Void)
    func requestMicPermission(reply: @escaping (Bool) -> Void)
}
