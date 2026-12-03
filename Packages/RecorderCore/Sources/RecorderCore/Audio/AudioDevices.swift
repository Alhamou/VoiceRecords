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
    public static func selection(settings: Settings) -> (mic: String?, output: String?) {
        let inputs = (try? AudioDeviceMonitor.devices(scope: kAudioObjectPropertyScopeInput)) ?? []
        let outputs = (try? AudioDeviceMonitor.devices(scope: kAudioObjectPropertyScopeOutput)) ?? []
        let input = (try? property(hal, Source.mic.selector, UInt32(0))) ?? 0
        let output = try? property(hal, Source.system.selector, UInt32(0))
        let calls = (try? AudioProcessMonitor(settings: settings).calls) ?? []
        return (MicCapture.select(devices: inputs, defaultID: input, calls: calls, settings: settings)?.name,
                outputs.first { $0.id == output }?.name)
    }

    public static func inputs() -> [AudioDeviceInfo] {
        let devices = (try? AudioDeviceMonitor.devices(scope: kAudioObjectPropertyScopeInput)) ?? []
        return devices.map {
            AudioDeviceInfo(uid: $0.uid, name: $0.name, isBluetooth: $0.transport == .bluetooth,
                            isVirtual: $0.transport == .virtual)
        }
    }
}
