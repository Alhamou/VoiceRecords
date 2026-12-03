import AppKit
import CoreAudio

struct AudioProcessMonitor {
    var exclusions: [AudioObjectID] = []
    var calls: [AudioObjectID] = []
    var audible: Set<SessionMeta.App> = []
    var outputRunning = false
    init(settings: Settings) throws {
        let excluded = Set(settings.excludedBundleIDs + ["de.hamou.VoiceRecords", "de.hamou.VoiceRecords.Recorder"])
        for id in try objectIDs(hal, kAudioHardwarePropertyProcessObjectList) {
            let bundle = try? deviceString(id, kAudioProcessPropertyBundleID)
            let pid = try? property(id, kAudioProcessPropertyPID, pid_t(0))
            if pid == getpid() || bundle.map(excluded.contains) == true {
                exclusions.append(id)
            }
            if pid == getpid() || bundle == "de.hamou.VoiceRecords.Recorder" || bundle == "de.hamou.VoiceRecords" { continue }
            if (try? property(id, kAudioProcessPropertyIsRunningInput, UInt32(0))) == 1 {
                calls += try objectIDs(id, kAudioProcessPropertyDevices, scope: kAudioObjectPropertyScopeInput)
            }
            if !exclusions.contains(id), (try? property(id, kAudioProcessPropertyIsRunningOutput, UInt32(0))) == 1 {
                outputRunning = true
                if let bundle, !bundle.isEmpty {
                    let name = pid.flatMap { NSRunningApplication(processIdentifier: $0)?.localizedName } ?? bundle
                    audible.insert(.init(bundleID: bundle, name: name))
                }
            }
        }
        exclusions.sort()
    }
}
