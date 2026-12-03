struct VoiceActivityDetector {
    let settings: Settings
    func active(system: LevelMeter, mic: LevelMeter) -> Bool {
        settings.continuousMode || system.rms > settings.systemThresholdDb || mic.rms > settings.micThresholdDb
    }
}
