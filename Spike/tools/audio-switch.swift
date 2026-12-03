#!/usr/bin/env swift
import CoreAudio
import Foundation

struct Failure: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}
func checked(_ status: OSStatus, _ action: String) throws {
    guard status == noErr else { throw Failure(message: "\(action): OSStatus \(status)") }
}
let system = AudioObjectID(kAudioObjectSystemObject)
func key(_ selector: AudioObjectPropertySelector,
         _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
    .init(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
}

enum Direction: String, CaseIterable {
    case output, input
    var scope: AudioObjectPropertyScope {
        self == .input ? kAudioObjectPropertyScopeInput : kAudioObjectPropertyScopeOutput
    }
    var selector: AudioObjectPropertySelector {
        self == .input ? kAudioHardwarePropertyDefaultInputDevice : kAudioHardwarePropertyDefaultOutputDevice
    }
}

func devices(_ direction: Direction) throws -> [(id: AudioDeviceID, name: String)] {
    var list = key(kAudioHardwarePropertyDevices)
    var bytes: UInt32 = 0
    try checked(AudioObjectGetPropertyDataSize(system, &list, 0, nil, &bytes), "list size")
    guard bytes > 0 else { return [] }
    var ids = [AudioDeviceID](repeating: 0, count: Int(bytes) / 4)
    try checked(AudioObjectGetPropertyData(system, &list, 0, nil, &bytes, &ids), "list devices")
    return try ids.prefix(Int(bytes) / 4).compactMap { id in
        var streams = key(kAudioDevicePropertyStreams, direction.scope)
        var length: UInt32 = 0
        try checked(AudioObjectGetPropertyDataSize(id, &streams, 0, nil, &length), "streams of device \(id)")
        guard length > 0 else { return nil }
        var property = key(kAudioObjectPropertyName)
        var name: Unmanaged<CFString>?
        length = UInt32(MemoryLayout.size(ofValue: name))
        try checked(AudioObjectGetPropertyData(id, &property, 0, nil, &length, &name), "name of device \(id)")
        guard let name else { throw Failure(message: "Unnamed device \(id)") }
        return (id, name.takeRetainedValue() as String)
    }
}

func run(_ args: [String]) throws {
    if args == ["list"] {
        for direction in Direction.allCases {
            var property = key(direction.selector)
            var selected: AudioDeviceID = 0
            var size = UInt32(MemoryLayout.size(ofValue: selected))
            try checked(AudioObjectGetPropertyData(system, &property, 0, nil, &size, &selected), "default \(direction)")
            print("\(direction.rawValue) devices (* = default)")
            for (id, name) in try devices(direction) { print("\(id == selected ? "*" : " ") \(name)") }
        }
        return
    }
    guard args.count == 2, !args[1].isEmpty,
          let direction = Direction.allCases.first(where: { args[0] == "set-" + $0.rawValue }) else {
        throw Failure(message: "Usage: audio-switch.swift list | set-output <name> | set-input <name>")
    }
    let matches = try devices(direction).filter { $0.name.localizedCaseInsensitiveContains(args[1]) }
    guard matches.count == 1, let match = matches.first else {
        throw Failure(message: "Expected one \(direction) matching '\(args[1])', found \(matches.map(\.name))")
    }
    var property = key(direction.selector)
    var id = match.id
    try checked(AudioObjectSetPropertyData(system, &property, 0, nil, UInt32(MemoryLayout.size(ofValue: id)), &id),
                "set default \(direction)")
    print("\(direction.rawValue): \(match.name)")
}
do { try run(Array(CommandLine.arguments.dropFirst())) }
catch { FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8)); exit(1) }
