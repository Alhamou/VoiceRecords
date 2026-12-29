import Foundation

public struct RecorderStatus: Codable, Sendable {
    public enum State: String, Codable, Sendable { case idle, recording, paused, error }
    public enum Permission: String, Codable, Sendable {
        case unknown, notDetermined, granted, denied, restricted, probablyDenied
    }

    public struct Compression: Codable, Sendable {
        public let sessionID: String
        public let progress: Double
    }

    public var compression: Compression?
    public var state: State = .idle
    public var menuBarIcon: Settings.MenuBarIcon?
    public var tapClock: String?
    public var clockDeviceName: String?
    public var micDeviceUID: String?
    public var systemInputRate: Double?
    public var micInputRate: Double?
    public var systemPeakDBFS: Double?
    public var micPeakDBFS: Double?
    public var warning: String?
    public var audibleBundleIDs: [String] = []
    public var currentSessionID: String?
    public var recordedDuration: TimeInterval = 0
    public var micLevelDBFS: Double?
    public var systemLevelDBFS: Double?
    public var micDeviceName: String?
    public var outputDeviceName: String?
    public var microphonePermission: Permission = .unknown
    public var systemAudioPermission: Permission = .unknown
    public var ringBufferOverflowCount = 0
    public var lastError: String?
    public var freeDiskSpaceBytes: Int64?
    public var pausedDuration: TimeInterval = 0
    public var sessionTitle: String?

    public init() {}
}
