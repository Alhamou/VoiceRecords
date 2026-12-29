import RecorderCore
import SwiftUI

struct RecordingPanel: View {
    let model: LibraryModel
    @Environment(SettingsModel.self) private var preferences
    @State private var title = ""
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var status: RecorderStatus? { model.recorder }
    private var active: Bool { status?.currentSessionID != nil }
    private var recording: Bool { status?.state == .recording }

    var body: some View {
        ScrollView {
            VStack(spacing: 32) {
                if let saving = status?.compression, !active {
                    VStack(spacing: 16) {
                        ProgressView(value: saving.progress).progressViewStyle(.circular).controlSize(.large)
                        Text("Saving recording…").font(.title2.weight(.semibold))
                        Text(saving.progress, format: .percent.precision(.fractionLength(0))).monospacedDigit()
                    }
                    .padding(.vertical, 48)
                } else {
                    clock
                    controls
                }
                HStack(spacing: 20) {
                    source(.system, device: status?.outputDeviceName ?? model.selectedDevices.output,
                           level: status?.systemLevelDBFS)
                    Divider()
                    source(.mic, device: status?.micDeviceName ?? model.selectedDevices.mic,
                           level: status?.micLevelDBFS)
                }
                .fixedSize(horizontal: false, vertical: true)
                .padding(18).audioSurface()
                .frame(maxWidth: 610)
                if let message = status?.warning ?? model.recorderError ?? preferences.message {
                    Label(message, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.secondary).multilineTextAlignment(.center)
                }
            }
            .padding(32).frame(maxWidth: .infinity)
        }
        .defaultScrollAnchor(.center, for: .alignment)
        .toolbar {
            if #available(macOS 26, *) {
                ToolbarSpacer(.flexible, placement: .primaryAction)
            }
            ToolbarItem(placement: .primaryAction) {
                SettingsLink { RecorderIcon.settings.glyph }.help("Settings").accessibilityLabel("Settings")
            }
        }
        .animation(reduceMotion ? nil : .smooth(duration: 0.23), value: status?.state)
        .onChange(of: status?.sessionTitle, initial: true) { _, value in title = value ?? "" }
    }

    private var clock: some View {
        VStack(spacing: 8) {
            if active {
                TextField("Recording title", text: $title)
                    .textFieldStyle(.plain).multilineTextAlignment(.center)
                    .font(.title2.weight(.semibold))
                    .onSubmit {
                        if let id = status?.currentSessionID { Task { await model.rename(id, title: title) } }
                    }
                Label(recording ? "Recording" : "Paused", systemImage: recording ? "circle.fill" : "pause.fill")
                    .imageScale(.small).font(.headline).foregroundStyle(recording ? Color.red : Color.secondary)
            } else {
                Text("Ready to record").font(.title3.weight(.medium)).foregroundStyle(.secondary)
            }
            Text(Format.clock(status?.recordedDuration ?? 0))
                .font(.system(size: 68, weight: .light, design: .rounded)).monospacedDigit()
                .accessibilityLabel("Recorded time " + Format.clock(status?.recordedDuration ?? 0))
            if let paused = status?.pausedDuration, paused > 0 {
                Text("Paused for \(Format.clock(paused))").monospacedDigit().foregroundStyle(.secondary)
            }
        }
    }

    private var controls: some View {
        HStack(alignment: .top, spacing: 32) {
            if active {
                Button {
                    Task { await model.perform(recording ? .pause : .resume) }
                } label: {
                    VStack(spacing: 26) {
                        Image(systemName: recording ? "pause.fill" : "play.fill")
                            .font(.title.weight(.medium))
                            .frame(width: 82, height: 82)
                            .background(Color(nsColor: .windowBackgroundColor), in: Circle())
                            .overlay { Circle().strokeBorder(.primary.opacity(0.22), lineWidth: 2) }
                        Text(recording ? "Pause" : "Resume").font(.title3.weight(.semibold))
                    }
                }
                .keyboardShortcut(.space, modifiers: [])
                .help(recording ? "Pause (Space)" : "Resume (Space)")
            }
            Button {
                Task {
                    if let id = status?.currentSessionID {
                        if title != status?.sessionTitle { await model.rename(id, title: title) }
                        await model.perform(.stop)
                    } else {
                        await model.perform(.start)
                    }
                }
            } label: {
                VStack(spacing: 26) {
                    ZStack {
                        Circle().fill(Color(nsColor: .windowBackgroundColor))
                            .overlay(Circle().strokeBorder(.red.opacity(0.7), lineWidth: 2))
                        RoundedRectangle(cornerRadius: active ? 10 : 36, style: .continuous)
                            .fill(.red.gradient)
                            .frame(width: active ? 36 : 66, height: active ? 36 : 66)
                    }
                    .frame(width: 82, height: 82)
                    .shadow(color: .red.opacity(0.22), radius: 15, y: 3)
                    HStack(spacing: 10) {
                        Text(active ? "Stop" : "Start Recording").font(.title3.weight(.semibold))
                        if !active {
                            Text("⌘R").font(.callout.weight(.medium)).foregroundStyle(.secondary)
                                .padding(.horizontal, 6).padding(.vertical, 2)
                                .background(.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 5))
                        }
                    }
                }
                .contentShape(Rectangle())
            }
            .keyboardShortcut("r", modifiers: active ? [.shift, .command] : .command)
            .accessibilityLabel(active ? "Stop Recording" : "Start Recording")
            .help(active ? "Stop and save recording (⇧⌘R)" : "Start Recording (⌘R)")
        }
        .buttonStyle(.plain)
        .padding(.top, 22)
        .frame(maxWidth: .infinity)
        .background(alignment: .top) {
            // Static illustration. Only the meters below represent live input.
            SoundRibbons().frame(maxWidth: 820).frame(height: 126)
        }
        .disabled(model.busy)
    }

    private func source(_ source: SessionMeta.Source, device: String?, level: Double?) -> some View {
        HStack(spacing: 10) {
            TrackBadge(source: source)
            VStack(alignment: .leading, spacing: 4) {
                Text(source.label).font(.headline)
                if source == .mic {
                    Menu {
                        Picker("Microphone", selection: Binding(
                            get: { preferences.settings.micDeviceUID },
                            set: { preferences.settings.micDeviceUID = $0 }
                        )) {
                            Text("Automatic").tag(String?.none)
                            if let uid = preferences.settings.micDeviceUID, !model.inputs.contains(where: { $0.uid == uid }) {
                                Text("Unavailable microphone").tag(Optional(uid)).disabled(true)
                            }
                            ForEach(model.inputs) { Text($0.name).tag(Optional($0.uid)) }
                        }
                        .pickerStyle(.inline)
                    } label: {
                        HStack(spacing: 4) {
                            Text(device ?? "No microphone")
                            Image(systemName: "chevron.down").font(.caption2.weight(.semibold))
                        }
                    }
                    .menuIndicator(.hidden).menuStyle(.borderlessButton).fixedSize(horizontal: false, vertical: true)
                    .help("Choose microphone")
                } else {
                    Text(device ?? "No output").foregroundStyle(.secondary)
                }
                if recording {
                    ProgressView(value: max(0, min(1, ((level ?? -60) + 60) / 60)))
                        .tint(source.tint)
                        .animation(reduceMotion ? nil : .linear(duration: 0.1), value: level)
                        .accessibilityLabel(source.label + " level")
                }
            }
            .lineLimit(1).truncationMode(.middle)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .help(device ?? source.label)
    }
}

/// Two bundles of curves echo the system and microphone ribbons on the app icon.
private struct SoundRibbons: View {
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Canvas { context, size in
            let w = size.width, h = size.height
            for source in [SessionMeta.Source.system, .mic] {
                let direction: CGFloat = source == .system ? 1 : -1
                let color = source.tint
                let ink = GraphicsContext.Shading.linearGradient(
                    Gradient(colors: [.clear, color, source == .system ? .cyan : .yellow, color, .clear]),
                    startPoint: .zero, endPoint: CGPoint(x: w, y: 0))
                for i in 0...22 {
                    let a = CGFloat(i) / 22
                    var line = Path()
                    func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
                        CGPoint(x: x * w, y: h * (0.5 + direction * y))
                    }
                    line.move(to: point(0, 0.04))
                    line.addCurve(to: point(0.23, -0.18 + 0.35 * a),
                                  control1: point(0.1, -0.03 - 0.3 * a), control2: point(0.13, 0.30 + 0.14 * a))
                    line.addCurve(to: point(0.5, 0),
                                  control1: point(0.33, -0.66 + 0.56 * a), control2: point(0.36 + a * 0.06, 0.52 + 0.15 * a))
                    line.addCurve(to: point(0.77, 0.17 - 0.36 * a),
                                  control1: point(0.64 - 0.06 * a, -0.52 - 0.15 * a), control2: point(0.68, 0.58 - 0.45 * a))
                    line.addCurve(to: point(1, -0.05),
                                  control1: point(0.86, -0.24 - 0.27 * a), control2: point(0.9, 0.24 - 0.15 * a))
                    context.opacity = (scheme == .dark ? 0.8 : 0.95) * (0.32 + 0.68 * a)
                    context.stroke(line, with: ink, lineWidth: i == 22 ? 1.7 : 0.85)
                }
            }
        }
        .accessibilityHidden(true)
    }
}

private extension Format {
    static func clock(_ seconds: Double) -> String {
        let s = Int(seconds)
        return String(format: "%02d:%02d:%02d", s / 3600, s / 60 % 60, s % 60)
    }
}
