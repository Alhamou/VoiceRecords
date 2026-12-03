import AppKit

@MainActor public final class PowerMonitor {
    private var tokens: [NSObjectProtocol] = []
    private let center = NSWorkspace.shared.notificationCenter
    private var sleeping = false
    private var inactive = false
    public init(changed: @escaping @Sendable (Bool, Bool) -> Void) {
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.didWakeNotification,
                     NSWorkspace.sessionDidResignActiveNotification, NSWorkspace.sessionDidBecomeActiveNotification] {
            tokens.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    switch name {
                    case NSWorkspace.willSleepNotification: self.sleeping = true
                    case NSWorkspace.didWakeNotification: self.sleeping = false
                    case NSWorkspace.sessionDidResignActiveNotification: self.inactive = true
                    default: self.inactive = false
                    }
                    changed(self.sleeping || self.inactive, name == NSWorkspace.didWakeNotification)
                }
            })
        }
    }
    public func stop() { tokens.forEach(center.removeObserver); tokens.removeAll() }
}
