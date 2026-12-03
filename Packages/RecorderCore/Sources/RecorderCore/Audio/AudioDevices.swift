import CoreAudio

/// Read-only device list for the settings UI.
public struct AudioDeviceInfo: Identifiable, Hashable, Sendable {
    public let uid: String
    public let name: String
    public let isBluetooth: Bool
    public let isVirtual: Bool
    public var id: String { uid }
}

public enum AudioDevices {
    public static func inputs() -> [AudioDeviceInfo] {
        let devices = (try? AudioDeviceMonitor.devices(scope: kAudioObjectPropertyScopeInput)) ?? []
        return devices.map {
            AudioDeviceInfo(uid: $0.uid, name: $0.name, isBluetooth: $0.transport == .bluetooth,
                            isVirtual: $0.transport == .virtual)
        }
    }
}
