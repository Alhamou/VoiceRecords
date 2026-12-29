import RecorderCore
import SwiftUI

struct RecordingWaveform: View {
    let peaks: [Float]
    let player: SessionPlayer
    @Binding var selection: Range<Double>?
    @State private var anchor: Double?

    var body: some View {
        GeometryReader { geometry in
            let width = max(1, geometry.size.width)
            let duration = max(0.001, player.duration)
            Canvas { context, size in
                let maximum = max(peaks.max() ?? 1, 0.001)
                let step = width / CGFloat(max(1, peaks.count))
                let cursor = width * player.position / duration
                for (i, peak) in peaks.enumerated() {
                    let h = max(1, CGFloat(peak / maximum) * size.height * 0.9)
                    let rect = CGRect(x: CGFloat(i) * step, y: (size.height - h) / 2,
                                      width: max(1, step * 0.8), height: h)
                    context.fill(Path(rect), with: .color(rect.minX <= cursor ? .accentColor : .secondary))
                }
                if let selection {
                    let x1 = width * selection.lowerBound / duration
                    let x2 = width * selection.upperBound / duration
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
                let time = min(1, max(0, event.location.x / width)) * duration
                guard let selection else { player.seek(to: time); return }
                if anchor == nil {
                    player.pause()
                    let start = event.startLocation.x / width * duration
                    let left = abs(start - selection.lowerBound)
                    let right = abs(start - selection.upperBound)
                    if min(left, right) * width / duration <= 10 {
                        anchor = left < right ? selection.upperBound : selection.lowerBound
                    } else {
                        anchor = min(duration, max(0, start))
                    }
                }
                if let anchor, abs(event.translation.width) >= 1, abs(time - anchor) >= 0.01 {
                    self.selection = min(anchor, time)..<max(anchor, time)
                }
            }.onEnded { event in
                if selection != nil, abs(event.translation.width) < 1 {
                    player.seek(to: event.location.x / width * duration)
                }
                anchor = nil
            })
        }
        .frame(height: 96)
        .accessibilityElement().accessibilityLabel("Recording waveform")
        .accessibilityValue(Format.duration(player.position))
        .accessibilityAdjustableAction { direction in player.skip(direction == .increment ? 15 : -15) }
    }
}

struct CutControls: View {
    let item: SessionItem
    let model: LibraryModel
    let player: SessionPlayer
    let range: Range<Double>
    let select: (Range<Double>?) -> Void
    @State private var confirm = false
    @State private var saving = false

    private var removed: Double { range.upperBound - range.lowerBound }
    private var remaining: Double { player.duration - removed }

    var body: some View {
        VStack(spacing: 12) {
            Text("Drag across the waveform or move the red handles to select what to remove.")
                .font(.callout).foregroundStyle(.secondary)
            HStack(spacing: 16) {
                Stepper("Start  \(time(range.lowerBound))", value: Binding(
                    get: { range.lowerBound },
                    set: { player.pause(); select($0..<range.upperBound) }
                ), in: 0...max(0, range.upperBound - 0.01), step: 0.1)
                Stepper("End  \(time(range.upperBound))", value: Binding(
                    get: { range.upperBound },
                    set: { player.pause(); select(range.lowerBound..<$0) }
                ), in: min(player.duration, range.lowerBound + 0.01)...player.duration, step: 0.1)
                Button("Preview", systemImage: "play.fill") { player.preview(range) }
                    .help("Play just the selected section")
            }
            .monospacedDigit().fixedSize()
            HStack {
                Text("\(time(removed)) selected · \(time(remaining)) left")
                    .font(.callout).monospacedDigit()
                Spacer()
                Button("Cancel") { player.pause(); select(nil) }.keyboardShortcut(.cancelAction)
                Button("Remove…", role: .destructive) { player.pause(); confirm = true }
                    .buttonStyle(.borderedProminent).tint(.red)
                    .disabled(remaining < 0.05 || removed < 0.01)
            }
        }
        .alert("Remove the selected section?", isPresented: $confirm) {
            Button("Remove", role: .destructive) { saving = true }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Remove \(time(range.lowerBound)) to \(time(range.upperBound)) from all tracks. The original audio file will move to the Trash.")
        }
        .sheet(isPresented: $saving) {
            CutProgressSheet(item: item, range: range) {
                saving = false
                select(nil)
                Task { await model.reload() }
            }
        }
    }

    private func time(_ seconds: Double) -> String {
        let hundredths = Int((max(0, seconds) * 100).rounded())
        return Format.duration(Double(hundredths / 100)) + String(format: ".%02d", hundredths % 100)
    }
}

private struct CutProgressSheet: View {
    let item: SessionItem
    let range: Range<Double>
    let saved: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var progress = 0.0
    @State private var job: Task<Void, Never>?
    @State private var failure: String?
    @State private var originalKept = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let failure {
                Text("Couldn’t save the edit").font(.headline)
                Text(failure)
                Button("Close") { dismiss() }
            } else if originalKept {
                Text("Edit saved").font(.headline)
                Text("The original audio file couldn’t be moved to the Trash. It remains in the recording folder.")
                Button("Done") { saved() }
            } else {
                Text("Removing selection…").font(.headline)
                ProgressView(value: progress)
                Button("Cancel", role: .cancel) { job?.cancel() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(24).frame(width: 340)
        .interactiveDismissDisabled()
        .onAppear { job = Task { await save() } }
        .onDisappear { job?.cancel() }
    }

    private func save() async {
        do {
            let result = try await SessionEdit.remove(range, from: item.folder, meta: item.meta, progress: { value in
                await MainActor.run { progress = value }
            })
            if result == .originalKeptInFolder { originalKept = true } else { saved() }
        } catch {
            if Task.isCancelled { dismiss() } else { failure = error.localizedDescription }
        }
    }
}
