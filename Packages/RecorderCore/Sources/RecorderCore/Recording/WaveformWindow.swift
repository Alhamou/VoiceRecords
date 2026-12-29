import Foundation

/// The visible interval in recording time. Selections and playback stay in
/// absolute seconds even while the user changes the magnification.
public struct WaveformWindow: Equatable, Sendable {
    public let duration: Double
    public private(set) var length: Double
    public private(set) var start = 0.0
    public var end: Double { min(duration, start + length) }
    public var zoom: Double { duration / length }
    public var canZoomIn: Bool { length > 0.25 }
    public var isZoomed: Bool { length < duration }

    public init(duration: Double) {
        self.duration = max(0.001, duration)
        length = self.duration
    }

    public func time(at fraction: Double) -> Double {
        min(end, start + min(1, max(0, fraction)) * length)
    }

    // Keep offscreen positions outside 0...1 so they never become false handles.
    public func fraction(at time: Double) -> Double { (time - start) / length }

    public mutating func move(to seconds: Double) {
        start = min(duration - length, max(0, seconds))
    }

    public mutating func show(length requested: Double, centeredAt center: Double) {
        length = min(duration, max(0.25, requested))
        move(to: center - length / 2)
    }

    public mutating func fit(_ selection: Range<Double>) {
        show(length: (selection.upperBound - selection.lowerBound) * 1.4,
             centeredAt: (selection.lowerBound + selection.upperBound) / 2)
    }
}
