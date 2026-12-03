import AudioToolbox
import CoreAudio
import Foundation
import Synchronization

struct CaptureError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

func check(_ status: OSStatus, _ operation: String) throws {
    guard status != noErr else { return }
    let bytes = withUnsafeBytes(of: status.bigEndian) { Array($0) }
    let code = bytes.allSatisfy { (32...126).contains($0) } ? String(decoding: bytes, as: UTF8.self) : "----"
    throw CaptureError("\(operation): \(status) '\(code)'")
}

let hal = AudioObjectID(kAudioObjectSystemObject)
func address(_ selector: AudioObjectPropertySelector,
             _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
    .init(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
}

func property<T: BitwiseCopyable>(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector, _ initial: T) throws -> T {
    var key = address(selector)
    var value = initial
    var size = UInt32(MemoryLayout<T>.size)
    try check(AudioObjectGetPropertyData(id, &key, 0, nil, &size, &value), "read property \(selector) on \(id)")
    return value
}

func deviceString(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) throws -> String {
    let value = try property(id, selector, Optional<Unmanaged<CFString>>.none)
    guard let value else { throw CaptureError("Missing device string on \(id)") }
    return value.takeRetainedValue() as String
}

enum Source: String, CaseIterable {
    case system, mic
    var selector: AudioObjectPropertySelector {
        self == .system ? kAudioHardwarePropertyDefaultOutputDevice : kAudioHardwarePropertyDefaultInputDevice
    }
}

func inputStreams(_ id: AudioObjectID) throws -> [AudioStreamID] {
    var key = address(kAudioDevicePropertyStreams, kAudioObjectPropertyScopeInput)
    var size: UInt32 = 0
    try check(AudioObjectGetPropertyDataSize(id, &key, 0, nil, &size), "input stream count")
    guard size > 0 else { throw CaptureError("No input streams on device \(id)") }
    var streams = [AudioStreamID](repeating: 0, count: Int(size) / 4)
    try check(AudioObjectGetPropertyData(id, &key, 0, nil, &size, &streams), "input stream IDs")
    return Array(streams.prefix(Int(size) / 4))
}

func objectIDs(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector,
               scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) throws -> [AudioObjectID] {
    var key = address(selector, scope)
    var size: UInt32 = 0
    try check(AudioObjectGetPropertyDataSize(id, &key, 0, nil, &size), "size of \(selector)")
    guard size > 0 else { return [] }
    var items = [AudioObjectID](repeating: 0, count: Int(size) / 4)
    try check(AudioObjectGetPropertyData(id, &key, 0, nil, &size, &items), "list \(selector)")
    return Array(items.prefix(Int(size) / 4))
}
