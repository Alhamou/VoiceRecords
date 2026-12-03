import AVFoundation

extension RecorderStatus.Permission {
    static var microphone: Self {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: .granted
        case .denied: .denied
        case .restricted: .restricted
        case .notDetermined: .notDetermined
        @unknown default: .unknown
        }
    }
}

/// There is no public API to ask whether system-audio capture is allowed, so the recorder infers it.
/// Once real (non-zero) audio has been captured, the grant is remembered: apps such as chat or
/// meeting clients keep silent output streams open, which otherwise looks exactly like a denial.
struct SystemPermissionProbe {
    private static let verifiedKey = "systemAudioVerified"
    private var zeroSince: Int?
    private(set) var permission: RecorderStatus.Permission =
        UserDefaults.standard.bool(forKey: verifiedKey) ? .granted : .unknown
    mutating func sample(at frame: Int, received: Int, nonzero: Bool, outputRunning: Bool) {
        if nonzero {
            if permission != .granted { UserDefaults.standard.set(true, forKey: Self.verifiedKey) }
            permission = .granted
        }
        if permission == .granted { return }
        guard received > 0, !nonzero, outputRunning else { zeroSince = nil; return }
        if zeroSince == nil { zeroSince = frame }
        if frame - zeroSince! > 480_000 { permission = .probablyDenied }
    }
}
