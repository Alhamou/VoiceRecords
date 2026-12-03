import Foundation

public enum RecorderService {
    public static let machName = "de.hamou.VoiceRecords.Recorder.xpc"
    public static let signingRequirement = #"anchor apple generic and certificate leaf[subject.OU] = "9YQSNGHYX6""#
}

@objc public protocol RecorderXPCProtocol {
    func status(reply: @escaping (Data) -> Void)
    func setPaused(_ paused: Bool, untilEpoch: Double, reply: @escaping (Bool) -> Void)
    func reloadSettings(reply: @escaping (Bool) -> Void)
    func closeCurrentSession(reply: @escaping (Bool) -> Void)
    func requestMicPermission(reply: @escaping (Bool) -> Void)
}
