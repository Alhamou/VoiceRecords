import Foundation

public struct SessionMeta: Codable, Equatable, Sendable {
    public enum Source: String, Codable, Sendable { case system, mic }
    public enum State: String, Codable, Sendable { case recording, complete, interrupted, needsCompression }
    public struct Device: Codable, Equatable, Sendable {
        public var deviceName: String
        public var deviceUID: String
        public var sampleRate: Double
    }
    public struct Change: Codable, Equatable, Sendable {
        public var time: Date
        public var device: Device?
    }
    public struct Track: Codable, Equatable, Sendable {
        public var file: String
        public var deviceName: String?
        public var deviceUID: String?
        public var sampleRate = 48_000
        public var channels: Int
        var captured: Bool?
        public var peakDb: Double?
    }
    public struct Part: Codable, Equatable, Sendable {
        public var index: Int
        public var start: Date
        public var duration: Double
        public var system: Track
        public var mic: Track
    }
    public struct App: Codable, Hashable, Sendable {
        public var bundleID: String
        public var name: String
    }
    public var finalFile: String?
    public var finalTracks: [Source]?
    public var finalQuality: Settings.Quality?
    public var finalBytes: Int64?
    // Parts describe the original capture, including devices and pauses.
    var editedDuration: TimeInterval?
    public var playbackDuration: TimeInterval {
        editedDuration ?? parts.reduce(0) { $0 + $1.duration }
    }
    var interrupted: Bool?
    public var title: String?
    public var displayTitle: String {
        title ?? Self.defaultTitle(startedAt)
    }
    static func defaultTitle(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_GB")
        formatter.dateFormat = "'Recording' d MMM yyyy, HH:mm"
        return formatter.string(from: date)
    }
    public var id: String
    public var startedAt: Date
    public var endedAt: Date?
    public var state = State.recording
    public var parts: [Part] = []
    public var micDeviceChanges: [Change] = []
    public var audibleApps: [App] = []
    public var starred = false
    public var appVersion: String
}
