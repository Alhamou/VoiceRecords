import Foundation

struct SessionMeta: Codable, Equatable {
    enum State: String, Codable { case recording, complete, interrupted }
    struct Device: Codable, Equatable {
        var deviceName: String
        var deviceUID: String
        var sampleRate: Double
    }
    struct Change: Codable, Equatable {
        var time: Date
        var device: Device?
    }
    struct Track: Codable, Equatable {
        var file: String
        var deviceName: String?
        var deviceUID: String?
        var sampleRate = 48_000
        var channels: Int
        var peakDb: Double?
    }
    struct Part: Codable, Equatable {
        var index: Int
        var start: Date
        var duration: Double
        var system: Track
        var mic: Track
    }
    struct App: Codable, Hashable {
        var bundleID: String
        var name: String
    }
    var id: String
    var startedAt: Date
    var endedAt: Date?
    var state = State.recording
    var parts: [Part] = []
    var micDeviceChanges: [Change] = []
    var audibleApps: [App] = []
    var starred = false
    var appVersion: String
}
