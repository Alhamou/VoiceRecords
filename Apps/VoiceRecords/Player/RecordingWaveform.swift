import RecorderCore
import SwiftUI

struct RecordingWaveform: View {
    let file: URL
    let peaks: [Float]
    let player: SessionPlayer
    @Binding var window: WaveformWindow
    @Binding var selection: Range<Double>?
    @State private var anchor: Double?

    @State private var detail: [Float] = []
    @State private var loaded: WaveformWindow?
    @State private var failed = false

    var body: some View {
        GeometryReader { geometry in
            let inset: CGFloat = 7  // reserve the full handle even at either endpoint
            let width = max(1, geometry.size.width - inset * 2)
            let resolved = window.isZoomed && loaded == window
            let samples = resolved ? detail : peaks
            let position = player.position
            let scale = resolved ? 1 : window.zoom
            let offset = resolved ? 0 : window.start / window.duration
            VStack(spacing: 6) {
                Canvas { context, size in
                    context.translateBy(x: inset, y: 0)
                    let w = width, h = size.height
                    let plot = CGSize(width: w, height: h)
                    let cursor = w * window.fraction(at: position)
                    let path = bars(samples: samples, size: plot, scale: scale, offset: offset)
                    context.fill(path, with: .linearGradient(
                        Gradient(colors: [.blue, .cyan]), startPoint: .zero, endPoint: CGPoint(x: w, y: h)))
                    if cursor > 0 {
                        var played = context
                        played.clip(to: Path(CGRect(x: 0, y: 0, width: min(w, cursor), height: h)))
                        played.fill(path, with: .color(.indigo))
                    }
                    if let selection {
                        mark(selection, bars: path, size: plot, in: &context)
                    }
                    if (0...w).contains(cursor) {
                        let ink = GraphicsContext.Shading.color(selection == nil ? .red : .primary)
                        context.fill(Path(CGRect(x: cursor - 0.9, y: 1, width: 1.8, height: h - 1)), with: ink)
                        context.fill(Path(roundedRect: CGRect(x: cursor - 4.5, y: 0, width: 9, height: 6),
                                          cornerRadius: 2), with: ink)
                    }
                }
                WaveformRuler(window: window).padding(.horizontal, inset)
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { event in
                let time = window.time(at: (event.location.x - inset) / width)
                guard let selection else { player.seek(to: time); return }
                if anchor == nil {
                    player.pause()
                    let start = window.time(at: (event.startLocation.x - inset) / width)
                    let left = abs(start - selection.lowerBound)
                    let right = abs(start - selection.upperBound)
                    if min(left, right) * width / window.length <= 12 {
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
                    player.seek(to: window.time(at: (event.location.x - inset) / width))
                }
                anchor = nil
            })
            .overlay {
                WaveformGestures(timeline: $window).padding(.horizontal, inset)
            }
        }
        .frame(height: selection == nil ? 158 : 100)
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
        .help("Scroll up or down or pinch to zoom here. Swipe sideways to pan. Smart Zoom toggles the full recording.")
        .accessibilityAdjustableAction { direction in player.skip(direction == .increment ? 15 : -15) }
    }

    // Each bar covers an interval of real samples. Fall back to the overview's coordinates
    // until a panned or zoomed detail request finishes.
    private func bars(samples: [Float], size: CGSize, scale: Double, offset: Double) -> Path {
        var path = Path()
        guard !samples.isEmpty else { return path }
        let count = max(1, Int(size.width / 3.5))
        let step = size.width / CGFloat(count)
        let maximum = max(samples.max() ?? 1, 0.001)
        func index(_ bar: Int) -> Int {
            let fraction = offset + Double(bar) / Double(count) / scale
            return min(samples.count, max(0, Int(fraction * Double(samples.count))))
        }
        for bar in 0..<count {
            let start = min(samples.count - 1, index(bar))
            let end = max(start + 1, index(bar + 1))
            let peak = samples[start..<end].max() ?? 0
            let height = max(2, CGFloat(peak / maximum) * (size.height - 14))
            let rect = CGRect(x: CGFloat(bar) * step + 0.55, y: (size.height - height) / 2,
                              width: step - 1.1, height: height)
            path.addRoundedRect(in: rect, cornerSize: CGSize(width: 1.2, height: 1.2))
        }
        return path
    }

    private func mark(_ selection: Range<Double>, bars: Path, size: CGSize, in context: inout GraphicsContext) {
        let w = size.width, h = size.height
        let left = w * window.fraction(at: selection.lowerBound)
        let right = w * window.fraction(at: selection.upperBound)
        guard right >= 0, left <= w else { return }
        let rect = CGRect(x: max(0, left), y: 0, width: min(right, w) - max(left, 0), height: h)
        let area = Path(rect)
        context.fill(area, with: .color(.red.opacity(0.16)))
        var selected = context
        selected.clip(to: area)
        selected.fill(bars, with: .color(.red))
        for x in [left, right] where (0...w).contains(x) {
            context.fill(Path(CGRect(x: x - 1, y: 0, width: 2, height: h)), with: .color(.red))
            let grip = CGRect(x: x - 6, y: h / 2 - 16, width: 12, height: 32)
            context.fill(Path(roundedRect: grip, cornerRadius: 5), with: .color(.red))
            context.fill(Path(roundedRect: grip.insetBy(dx: 5, dy: 8), cornerRadius: 1), with: .color(.white))
        }
    }
}

private struct WaveformRuler: View {
    let window: WaveformWindow

    var body: some View {
        Canvas { context, size in
            let minimum = window.length * (window.duration >= 3600 ? 86 : 64) / max(1, size.width)
            let intervals: [Double] = [0.01, 0.02, 0.05, 0.1, 0.2, 0.5, 1, 2, 5, 10, 15, 30, 60,
                                       120, 300, 600, 900, 1800, 3600, 7200, 14400, 28800]
            let interval = intervals.first { $0 >= minimum } ?? max(1, minimum.rounded(.up))
            let tick = interval / 5
            guard tick > 0 else { return }
            let first = Int((window.start / tick).rounded(.up))
            let last = Int((window.end / tick).rounded(.down))
            guard first <= last else { return }
            for i in first...last {
                let time = Double(i) * tick
                let x = size.width * window.fraction(at: time)
                let major = i.isMultiple(of: 5)
                let line = CGRect(x: x - 0.5, y: 0, width: 1, height: major ? 7 : 3)
                context.fill(Path(line), with: .color(.secondary.opacity(major ? 0.7 : 0.35)))
                if major {
                    let label = interval < 1 ? Format.preciseTime(time) : Format.duration(time)
                    let text = context.resolve(Text(label).font(.caption2).monospacedDigit().foregroundStyle(.secondary))
                    let half = text.measure(in: size).width / 2
                    context.draw(text, at: CGPoint(x: min(size.width - half, max(half, x)), y: 16))
                }
            }
        }
        .frame(height: 23).accessibilityHidden(true)
    }
}

struct WaveformZoom: View {
    @Binding var window: WaveformWindow
    let selection: Range<Double>?
    let player: SessionPlayer

    var body: some View {
        HStack(spacing: 8) {
            Button { zoom(by: 0.5) } label: { Image(systemName: "minus.magnifyingglass").frame(width: 24, height: 24) }
                .disabled(!window.isZoomed).accessibilityLabel("Zoom out").help("Zoom out")
            Button {
                window = WaveformWindow(duration: window.duration)
            } label: {
                Text(window.zoom.formatted(.number.precision(.fractionLength(0...1))) + "×")
                    .monospacedDigit().frame(minWidth: 34)
            }
            .help("Show entire recording")
            .accessibilityLabel("Show entire recording").accessibilityValue("\(window.zoom) times")
            Button { zoom(by: 2) } label: { Image(systemName: "plus.magnifyingglass").frame(width: 24, height: 24) }
                .disabled(!window.canZoomIn).accessibilityLabel("Zoom in").help("Zoom in")
            if let selection {
                Divider().frame(height: 14)
                Button("Zoom to Selection") { window.fit(selection) }
                    .help("Show the selection with room to adjust both handles")
            }
        }
        .buttonStyle(.plain).font(.callout.weight(.medium)).fixedSize()
        .padding(.horizontal, 10).padding(.vertical, 3)
        .background(.primary.opacity(0.06), in: Capsule())
    }

    private func zoom(by factor: Double) {
        let length = window.length / factor
        let visible = window.start...window.end
        let position = player.position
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
