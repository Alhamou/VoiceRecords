import AppKit
import RecorderCore
import SwiftUI

/// Only the waveform accepts zoom events. Pointer clicks and drags go through to SwiftUI
/// for seeking and adjusting the selection, and the rest of the page scrolls normally.
struct WaveformGestures: NSViewRepresentable {
    @Binding var timeline: WaveformWindow

    func makeNSView(context: Context) -> Surface { Surface() }

    func updateNSView(_ surface: Surface, context: Context) {
        surface.timeline = $timeline
    }

    final class Surface: NSView {
        var timeline: Binding<WaveformWindow>?
        private enum Axis { case horizontal, vertical }
        private var axis: Axis?
        private var pinch: (initial: WaveformWindow, anchor: Double, scale: Double)?

        override func hitTest(_ point: NSPoint) -> NSView? {
            switch NSApp.currentEvent?.type {
            case .scrollWheel, .beginGesture, .magnify, .endGesture, .smartMagnify: super.hitTest(point)
            default: nil
            }
        }

        private func anchor(_ event: NSEvent) -> Double {
            let x = convert(event.locationInWindow, from: nil).x
            return min(1, max(0, (x - bounds.minX) / max(1, bounds.width)))
        }

        override func scrollWheel(with event: NSEvent) {
            // Ignore inertial zoom after the user lifts their fingers.
            guard let timeline, event.momentumPhase.isEmpty else { return }
            if event.phase.isEmpty || event.phase.contains(.began) { axis = nil }
            defer {
                if event.phase.contains(.ended) || event.phase.contains(.cancelled) { axis = nil }
            }
            let dx = event.scrollingDeltaX, dy = event.scrollingDeltaY
            guard dx != 0 || dy != 0 else { return }
            // Lock the dominant axis of each touch gesture so small diagonal drift
            // doesn't change magnification while panning.
            if axis == nil { axis = abs(dx) > abs(dy) ? .horizontal : .vertical }
            var next = timeline.wrappedValue
            if axis == .horizontal {
                let fraction = event.hasPreciseScrollingDeltas ? dx / max(1, bounds.width) : dx / 10
                next.pan(by: -fraction)
            } else {
                // Four wheel notches or 140 points of continuous movement doubles the zoom.
                let amount = Double(dy) / (event.hasPreciseScrollingDeltas ? 140 : 4)
                next.zoom(by: exp2(min(2, max(-2, amount))), at: anchor(event))
            }
            if next != timeline.wrappedValue { timeline.wrappedValue = next }
        }

        override func magnify(with event: NSEvent) {
            guard let timeline else { return }
            if pinch == nil || event.phase.contains(.began) {
                pinch = (timeline.wrappedValue, anchor(event), 1)
            }
            guard var pinch else { return }
            defer {
                if event.phase.isEmpty || event.phase.contains(.ended) || event.phase.contains(.cancelled) {
                    self.pinch = nil
                }
            }
            if event.phase.contains(.cancelled) {
                timeline.wrappedValue = pinch.initial
                return
            }
            pinch.scale = max(0.01, pinch.scale + event.magnification)
            self.pinch = pinch
            var next = pinch.initial
            next.zoom(by: pinch.scale, at: pinch.anchor)
            timeline.wrappedValue = next
        }

        override func smartMagnify(with event: NSEvent) {
            guard let timeline else { return }
            var next = timeline.wrappedValue
            if next.isZoomed {
                next = WaveformWindow(duration: next.duration)
            } else {
                next.zoom(by: 4, at: anchor(event))
            }
            timeline.wrappedValue = next
        }
    }
}
