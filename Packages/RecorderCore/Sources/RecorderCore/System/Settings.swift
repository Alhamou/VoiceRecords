import Foundation

struct Settings: Codable {
    enum BluetoothMic: String, Codable { case duringCallsOnly, always, never }
    enum TapClock: String, Codable { case builtInOutput, defaultOutput }
    var bluetoothMic = BluetoothMic.duringCallsOnly
    var tapClock = TapClock.builtInOutput
    var preferredMicUID: String?
    var micDeviceUID: String?
    var recordSystem = true
    var recordMic = true
    var excludedBundleIDs: [String] = []
    var systemThresholdDb = -55.0
    var micThresholdDb = -45.0
    var silenceTimeoutSec = 30.0
    var maxSegmentMinutes = 10.0
    var continuousMode = false
    var storageRoot = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Music/VoiceRecords").path
    var retentionDays = 30
    var maxStorageGB = 20.0
    var systemBitrate = 96_000
    var micBitrate = 64_000

    static func load(from url: URL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/VoiceRecords/settings.json")) throws -> Self {
        guard FileManager.default.fileExists(atPath: url.path) else { return Settings() }
        let overrides = try JSONSerialization.jsonObject(with: Data(contentsOf: url))
        guard let overrides = overrides as? [String: Any],
              var defaults = try JSONSerialization.jsonObject(with: JSONEncoder().encode(Settings())) as? [String: Any]
        else { throw CocoaError(.propertyListReadCorrupt) }
        defaults.merge(overrides) { _, new in new }
        let settings = try JSONDecoder().decode(Self.self, from: JSONSerialization.data(withJSONObject: defaults))
        guard (0.1...3600).contains(settings.silenceTimeoutSec),
              (0.0001...1440).contains(settings.maxSegmentMinutes),
              settings.maxStorageGB >= 0, settings.retentionDays >= 0,
              settings.systemBitrate > 0, settings.micBitrate > 0, !settings.storageRoot.isEmpty
        else { throw CocoaError(.propertyListReadCorrupt) }
        return settings
    }
}
