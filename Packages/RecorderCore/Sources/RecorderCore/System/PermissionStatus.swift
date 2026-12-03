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

struct SystemPermissionProbe {
    private var zeroSince: Int?
    private(set) var permission = RecorderStatus.Permission.unknown
    mutating func sample(at frame: Int, received: Int, nonzero: Bool, outputRunning: Bool) {
        if nonzero { permission = .granted }
        guard received > 0, !nonzero, outputRunning else { zeroSince = nil; return }
        if zeroSince == nil { zeroSince = frame }
        if frame - zeroSince! > 480_000 { permission = .probablyDenied }
    }
}
