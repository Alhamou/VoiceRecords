import Foundation

struct InputDevice: Equatable {
    enum Transport { case bluetooth, usb, builtIn, virtual, other }
    let id: UInt32
    let uid: String
    let name: String
    let transport: Transport
}

enum MicCapture {
    static func select(devices: [InputDevice], defaultID: UInt32, calls: [UInt32], settings: Settings) -> InputDevice? {
        let physical = devices.filter { $0.transport != .virtual }
        // A mic the user picked by hand always wins, Bluetooth included.
        if let chosen = settings.micDeviceUID, let device = physical.first(where: { $0.uid == chosen }) { return device }
        let live = !calls.isEmpty
        let eligible = physical.filter {
            $0.transport != .bluetooth || settings.bluetoothMic == .always ||
                (live && settings.bluetoothMic == .duringCallsOnly)
        }
        let system = eligible.first { $0.id == defaultID }
        if live {
            for id in calls {
                if let device = eligible.first(where: { $0.id == id }) { return device }
            }
            if let system { return system }
        }
        return eligible.first { $0.uid == settings.micDeviceUID } ?? system ??
            eligible.first { $0.uid == settings.preferredMicUID } ??
            eligible.first { $0.transport == .usb } ?? eligible.first { $0.transport == .builtIn }
    }
}
