import RecorderCore
import SwiftUI

struct RecordingWaveform: View {
    let file: URL
    let peaks: [Float]
    let player: SessionPlayer
    let window: WaveformWindow
    @Binding var selection: Range<Double>?
    @State private var anchor: Double?

    @State private var detail: [Float] = []
    @State private var loaded: WaveformWindow?
    @State private var failed = false

    var body: some View {
        GeometryReader { geometry in
            let width = max(1, geometry.size.width)
            let resolved = window.isZoomed && loaded == window
            let samples = resolved ? detail : peaks
            Canvas { context, size in
                let maximum = max(samples.max() ?? 1, 0.001)
                let scale = resolved ? 1 : window.zoom
                let step = width * scale / CGFloat(max(1, samples.count))
                let offset = resolved ? 0 : width * window.start / window.length
                let cursor = width * window.fraction(at: player.position)
                for (i, peak) in samples.enumerated() {
                    let x = CGFloat(i) * step - offset
                    guard x + step >= 0, x <= width else { continue }
                    let h = max(1, CGFloat(peak / maximum) * size.height * 0.9)
                    let rect = CGRect(x: x, y: (size.height - h) / 2,
                                      width: max(1, step * (scale > 1 ? 1 : 0.8)), height: h)
                    context.fill(Path(rect), with: .color(rect.minX <= cursor ? .accentColor : .secondary))
                }
                if let selection {
                    let x1 = width * window.fraction(at: selection.lowerBound)
                    let x2 = width * window.fraction(at: selection.upperBound)
                    let area = CGRect(x: x1, y: 0, width: x2 - x1, height: size.height)
                    context.fill(Path(area), with: .color(.red.opacity(0.24)))
                    context.stroke(Path(area), with: .color(.red), lineWidth: 2)
                    for x in [x1, x2] {
                        let handle = CGRect(x: x - 5, y: size.height / 2 - 14, width: 10, height: 28)
                        context.fill(Path(roundedRect: handle, cornerRadius: 4), with: .color(.red))
                        context.fill(Path(handle.insetBy(dx: 4, dy: 7)), with: .color(.white))
                    }
                    context.fill(Path(CGRect(x: cursor, y: 0, width: 1, height: size.height)), with: .color(.primary))
                }
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { event in
                let time = window.time(at: event.location.x / width)
                guard let selection else { player.seek(to: time); return }
                if anchor == nil {
                    player.pause()
                    let start = window.time(at: event.startLocation.x / width)
                    let left = abs(start - selection.lowerBound)
                    let right = abs(start - selection.upperBound)
                    if min(left, right) * width / window.length <= 10 {
                        anchor = left < right ? selection.upperBound : selection.lowerBound
                    } else {
                        anchor = start
                    }
                }
                if let anchor, abs(event.translation.width) >= 1, abs(time - anchor) >= 0.01 {
                    self.selection = min(anchor, time)..<max(anchor, time)
                }
            }.onEnded { event in
                if selection != nil, abs(event.translation.width) < 1 {
                    player.seek(to: window.time(at: event.location.x / width))
                }
                anchor = nil
            })
        }
        .frame(height: 96)
        .overlay(alignment: .topTrailing) {
            if window.isZoomed && loaded != window {
                if failed {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        .help("Could not load waveform detail. Showing the overview.")
                } else {
                    ProgressView().controlSize(.small).allowsHitTesting(false)
                }
            }
        }
        .task(id: window) { [window] in
            failed = false
            guard window.isZoomed, loaded != window else { return }
            do {
                // Wait for continuous panning to settle before seeking into a long recording.
                try await Task.sleep(for: .milliseconds(90))
                let result = try await Waveform.peaks(for: file, in: window)
                try Task.checkCancellation()
                detail = result
                loaded = window
            } catch {
                if !Task.isCancelled { failed = true }
            }
        }
        .accessibilityElement().accessibilityLabel("Recording waveform")
        .accessibilityValue(Format.duration(player.position))
        .accessibilityAdjustableAction { direction in player.skip(direction == .increment ? 15 : -15) }
    }
}

struct WaveformZoom: View {
    @Binding var window: WaveformWindow
    let selection: Range<Double>?
    let position: Double

    var body: some View {
        HStack(spacing: 10) {
            Button { zoom(by: 0.5) } label: { Image(systemName: "minus.magnifyingglass") }
                .disabled(!window.isZoomed).accessibilityLabel("Zoom out").help("Zoom out")
            Button {
                window = WaveformWindow(duration: window.duration)
            } label: {
                Text(window.zoom.formatted(.number.precision(.fractionLength(0...1))) + "×")
                    .monospacedDigit().frame(minWidth: 34)
            }
            .disabled(!window.isZoomed).help("Show entire recording")
            .accessibilityLabel("Show entire recording").accessibilityValue("\(window.zoom) times")
            Button { zoom(by: 2) } label: { Image(systemName: "plus.magnifyingglass") }
                .disabled(!window.canZoomIn).accessibilityLabel("Zoom in").help("Zoom in")
            if let selection {
                Button("Zoom to Selection") { window.fit(selection) }
                    .help("Show the selection with room to adjust both handles")
            }
        }
        .buttonStyle(.borderless).font(.callout).fixedSize()
    }

    private func zoom(by factor: Double) {
        let length = window.length / factor
        let visible = window.start...window.end
        var center = visible.contains(position) ? position : window.time(at: 0.5)
        if let selection {
            let left = selection.lowerBound, right = selection.upperBound
            if visible.contains(left) && visible.contains(right) && right - left < length {
                center = (left + right) / 2
            } else if visible.contains(left) || visible.contains(right) {
                // Keep a handle reachable when the selection is wider than the new view.
                let focus = window.time(at: 0.5)
                center = visible.contains(left) && (!visible.contains(right) || abs(left - focus) <= abs(right - focus))
                    ? left : right
            }
        }
        window.show(length: length, centeredAt: center)
    }
}

struct WaveformNavigation: View {
    @Binding var window: WaveformWindow

    var body: some View {
        HStack(spacing: 8) {
            Text(Format.preciseTime(window.start))
            Button { window.move(to: window.start - window.length / 2) } label: {
                Image(systemName: "chevron.left")
            }
            .disabled(window.start <= 0).accessibilityLabel("Earlier audio")
            Slider(value: Binding(get: { window.start }, set: { window.move(to: $0) }),
                   in: 0...max(0.0001, window.duration - window.length))
                .accessibilityLabel("Visible recording interval")
                .accessibilityValue("\(Format.preciseTime(window.start)) to \(Format.preciseTime(window.end))")
                .help("Move through the recording without changing the selection")
            Button { window.move(to: window.start + window.length / 2) } label: {
                Image(systemName: "chevron.right")
            }
            .disabled(window.end >= window.duration).accessibilityLabel("Later audio")
            Text(Format.preciseTime(window.end))
        }
        .buttonStyle(.borderless).controlSize(.small).font(.caption).monospacedDigit()
    }
}
