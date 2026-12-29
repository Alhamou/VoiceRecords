import Foundation

public struct Settings: Codable, Equatable, Sendable {
    public enum Quality: String, Codable, Sendable, CaseIterable {
        case small, balanced, high
        func bitrate(for source: SessionMeta.Source) -> Int {
            switch self {
            case .small: 32_000
            case .balanced: 48_000
            case .high: source == .system ? 96_000 : 64_000
            }
        }
        public var channels: Int { self == .high ? 2 : 1 }
    }
    public enum MenuBarIcon: String, Codable, CaseIterable, Sendable { case signal, microphone, disc }
    public var menuBarIcon = MenuBarIcon.signal
    public var quality = Quality.balanced
    public enum BluetoothMic: String, Codable, Sendable, CaseIterable { case duringCallsOnly, always, never }
    public enum TapClock: String, Codable, Sendable, CaseIterable { case builtInOutput, defaultOutput }
    public var bluetoothMic = BluetoothMic.duringCallsOnly
    public var tapClock = TapClock.builtInOutput
    public var preferredMicUID: String?
    public var micDeviceUID: String?
    public var excludedBundleIDs: [String] = []
    public var maxSegmentMinutes = 10.0
    public var storageRoot = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Music/VoiceRecords").path
    public var retentionDays = 30
    public var maxStorageGB = 20.0
    public var systemBitrate = 96_000
    public var micBitrate = 64_000

    public init() {}

    public static let defaultURL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/VoiceRecords/settings.json")

    /// Written by the main app; the recorder picks it up on `reloadSettings` over XPC.
    public func save(to url: URL = Settings.defaultURL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(self).write(to: url, options: .atomic)
    }

    public static func load(from url: URL = Settings.defaultURL) throws -> Self {
        guard FileManager.default.fileExists(atPath: url.path) else { return Settings() }
        let overrides = try JSONSerialization.jsonObject(with: Data(contentsOf: url))
        guard let overrides = overrides as? [String: Any],
              var defaults = try JSONSerialization.jsonObject(with: JSONEncoder().encode(Settings())) as? [String: Any]
        else { throw CocoaError(.propertyListReadCorrupt) }
        defaults.merge(overrides) { _, new in new }
        let settings = try JSONDecoder().decode(Self.self, from: JSONSerialization.data(withJSONObject: defaults))
        guard (0.0001...1440).contains(settings.maxSegmentMinutes),
              settings.maxStorageGB >= 0, settings.retentionDays >= 0,
              settings.systemBitrate > 0, settings.micBitrate > 0, !settings.storageRoot.isEmpty
        else { throw CocoaError(.propertyListReadCorrupt) }
        return settings
    }
}
