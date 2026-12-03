import CoreAudio
import Foundation
import OSLog

let captureLog = Logger(subsystem: "de.hamou.VoiceRecords", category: "Capture")

struct ObservedProperty: Hashable {
    let object: AudioObjectID
    let selector: AudioObjectPropertySelector
    init(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) {
        self.object = object
        self.selector = selector
    }
}

final class AudioDeviceMonitor {
    private let queue: DispatchQueue
    private var listeners: [ObservedProperty: AudioObjectPropertyListenerBlock] = [:]
    init(queue: DispatchQueue) { self.queue = queue }

    func observe(_ keys: Set<ObservedProperty>, changed: @escaping @Sendable (ObservedProperty) -> Void) {
        for (key, listener) in listeners where !keys.contains(key) {
            var addr = address(key.selector)
            do { try check(AudioObjectRemovePropertyListenerBlock(key.object, &addr, queue, listener), "unobserve device") }
            catch { captureLog.error("\(error.localizedDescription)") }
            listeners.removeValue(forKey: key)
        }
        for key in keys where listeners[key] == nil {
            var addr = address(key.selector)
            let listener: AudioObjectPropertyListenerBlock = { _, _ in changed(key) }
            do {
                try check(AudioObjectAddPropertyListenerBlock(key.object, &addr, queue, listener), "observe device")
                listeners[key] = listener
            } catch { captureLog.error("\(error.localizedDescription)") }
        }
    }

    static func devices(scope: AudioObjectPropertyScope) throws -> [InputDevice] {
        try objectIDs(hal, kAudioHardwarePropertyDevices).compactMap { id in
            guard try property(id, kAudioDevicePropertyDeviceIsAlive, UInt32(0)) != 0,
                  try !objectIDs(id, kAudioDevicePropertyStreams, scope: scope).isEmpty else { return nil }
            let transport: InputDevice.Transport
            switch try property(id, kAudioDevicePropertyTransportType, UInt32(0)) {
            case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE: transport = .bluetooth
            case kAudioDeviceTransportTypeBuiltIn: transport = .builtIn
            case kAudioDeviceTransportTypeUSB: transport = .usb
            case kAudioDeviceTransportTypeAggregate, kAudioDeviceTransportTypeVirtual: transport = .virtual
            default: transport = .other
            }
            return try InputDevice(id: id, uid: deviceString(id, kAudioDevicePropertyDeviceUID),
                                   name: deviceString(id, kAudioObjectPropertyName), transport: transport)
        }
    }
}
