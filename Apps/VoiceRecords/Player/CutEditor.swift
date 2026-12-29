import RecorderCore
import SwiftUI

struct CutControls: View {
    let item: SessionItem
    let model: LibraryModel
    let player: SessionPlayer
    let range: Range<Double>
    let step: Double
    let select: (Range<Double>?) -> Void
    @State private var confirm = false
    @State private var saving = false

    private var removed: Double { range.upperBound - range.lowerBound }
    private var remaining: Double { player.duration - removed }

    private var validCut: Bool { remaining >= 0.05 && removed >= 0.01 - 1e-9 }

    var body: some View {
        VStack(spacing: 12) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 16) {
                    boundaries
                    Spacer(minLength: 8)
                    summary
                }
                VStack(spacing: 8) {
                    boundaries
                    summary
                }
            }
            HStack {
                if let error = player.previewError {
                    Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                } else if let duration = player.previewDuration {
                    Label("After cut  ·  \(Format.preciseTime(player.previewTime)) / \(Format.preciseTime(duration))",
                          systemImage: "waveform")
                        .monospacedDigit().foregroundStyle(Color.accentColor)
                } else if player.previewingCut {
                    Text("Preparing preview…")
                } else {
                    Text("Drag across the waveform or adjust the red handles to mark audio for removal.")
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .font(.callout)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) {
                    previewButtons
                    Spacer(minLength: 6)
                    editButtons
                }
                VStack(spacing: 10) {
                    HStack { previewButtons }
                    HStack { editButtons }
                }
            }
        }
        .alert("Remove the selected section?", isPresented: $confirm) {
            Button("Remove", role: .destructive) { saving = true }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Remove \(Format.preciseTime(range.lowerBound)) to \(Format.preciseTime(range.upperBound)) from all tracks. The original audio file will move to the Trash.")
        }
        .sheet(isPresented: $saving) {
            CutProgressSheet(item: item, range: range) {
                saving = false
                select(nil)
                Task { await model.reload() }
            }
        }
    }

    private var boundaries: some View {
        HStack(spacing: 18) {
            Stepper("Start  \(Format.preciseTime(range.lowerBound))", value: Binding(
                get: { range.lowerBound },
                set: { player.pause(); select($0..<range.upperBound) }
            ), in: 0...max(0, range.upperBound - 0.01), step: step)
            Stepper("End  \(Format.preciseTime(range.upperBound))", value: Binding(
                get: { range.upperBound },
                set: { player.pause(); select(range.lowerBound..<$0) }
            ), in: min(player.duration, range.lowerBound + 0.01)...player.duration, step: step)
        }
        .monospacedDigit().fixedSize()
    }

    private var summary: some View {
        VStack(alignment: .trailing, spacing: 2) {
            Text("\(Format.preciseTime(removed)) selected").fontWeight(.medium)
            Text("\(Format.preciseTime(remaining)) left").foregroundStyle(.secondary)
        }
        .font(.callout).monospacedDigit().fixedSize()
    }

    @ViewBuilder private var previewButtons: some View {
        Button("Play Selection", systemImage: "play.fill") { player.preview(range) }
            .help("Play just the section marked for removal")
        Button(player.previewingCut ? "Stop Preview" : "Preview After Cut",
               systemImage: player.previewingCut ? "stop.fill" : "headphones") {
            if player.previewingCut { player.pause() }
            else { player.previewAfterCut(range, meta: item.meta) }
        }
        .buttonStyle(.borderedProminent)
        .disabled(!validCut && !player.previewingCut)
        .help(player.previewingCut ? "Return to the original recording" :
            "Play from three seconds before the cut, skipping the selection without saving")
    }

    @ViewBuilder private var editButtons: some View {
        Button("Cancel") { player.pause(); select(nil) }.keyboardShortcut(.cancelAction)
        Button("Remove…", role: .destructive) { player.pause(); confirm = true }
            .disabled(!validCut)
    }

}

extension Format {
    static func preciseTime(_ seconds: Double) -> String {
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
