import RecorderCore
import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct SessionDetailView: View {
    let item: SessionItem
    let model: LibraryModel
    @Bindable var player: SessionPlayer
    @State private var exportJob: ExportJob?
    @State private var window = WaveformWindow(duration: 0)
    @State private var selection: Range<Double>?
    @State private var confirmDelete = false
    @State private var scrub: Double?
    @State private var title = ""
    @State private var peaks: [Float] = []
    @State private var expanded = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                header
                if item.isLive {
                    Label("This session is still being recorded. It can be played when it ends.", systemImage: "record.circle")
                        .foregroundStyle(.secondary)
                } else {
                    transport
                    if item.meta.finalFile == nil || item.meta.finalTracks?.count == 2 { tracks }
                }
                DisclosureGroup("Recording information", isExpanded: $expanded) { info }
            }
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .task(id: item.id + item.meta.state.rawValue + (item.meta.finalFile ?? "")) {
            selection = nil
            title = item.meta.displayTitle
            peaks = []
            if item.isLive { player.stop() } else { await player.load(item) }
            guard !Task.isCancelled else { return }
            window = WaveformWindow(duration: player.duration)
            if let name = item.meta.finalFile {
                let result = try? await Waveform.peaks(for: item.folder.appendingPathComponent(name))
                if !Task.isCancelled { peaks = result ?? [] }
            }
        }
        .sheet(item: $exportJob) { job in ExportProgressSheet(job: job) }
        .confirmationDialog("Move this recording to the Trash?", isPresented: $confirmDelete) {
            Button("Move to Trash", role: .destructive) { player.stop(); model.moveToTrash(item) }
        }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 4) {
                TextField("Recording title", text: $title).textFieldStyle(.plain).font(.title.weight(.semibold)).lineLimit(1)
                    .onSubmit { Task { await model.rename(item.id, title: title) } }
                Text(item.start.formatted(date: .complete, time: .shortened)).foregroundStyle(.secondary)
                Text(item.appNames.isEmpty ? "No app detected" : item.appNames.joined(separator: ", "))
                    .foregroundStyle(.secondary)
            }
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            // Fixed-size action group: while the sidebar opens the detail column narrows for a moment,
            // and without this the buttons were pushed out and popped back in (a visible flicker).
            HStack(spacing: 14) {
            Button {
                player.pause()
                if selection == nil {
                    let length = min(10, window.length / 5)
                    let position = (window.start...window.end).contains(player.position) ? player.position : window.time(at: 0.4)
                    let start = min(position, window.end - length)
                    selection = start..<min(window.end, start + length)
                } else {
                    selection = nil
                }
            } label: {
                Image(systemName: "scissors").foregroundStyle(selection == nil ? Color.secondary : Color.accentColor)
            }
            .accessibilityLabel(selection == nil ? "Remove a section" : "Cancel editing")
            .help(selection == nil ? "Remove a section of this recording" : "Cancel editing")
            .disabled(item.meta.finalFile == nil || player.sessionID != item.id || player.duration < 0.1)
            Button { model.toggleStar(item) } label: {
                Image(systemName: item.meta.starred ? "star.fill" : "star")
            }
            .accessibilityLabel(item.meta.starred ? "Unstar recording" : "Star recording")
            .help("Starred recordings are never deleted automatically")
            .disabled(item.isLive)
            Button { model.showInFinder(item) } label: { Image(systemName: "folder") }
                .accessibilityLabel("Show in Finder").help("Show in Finder")
            Menu {
                if let roles = item.meta.finalTracks {
                    Button("Export Both (mixed)…") { export(.both) }.disabled(roles.count != 2)
                    Button("Export System Audio Only…") { export(.system) }.disabled(!roles.contains(.system))
                    Button("Export Microphone Only…") { export(.mic) }.disabled(!roles.contains(.mic))
                } else {
                    Button("Export…") { export(.both) }
                }
            } label: { Image(systemName: "square.and.arrow.up") }
                .accessibilityLabel("Export recording").help("Export…")
                .disabled(item.meta.finalFile == nil || exportJob != nil || selection != nil)
            Button(role: .destructive) { confirmDelete = true } label: { Image(systemName: "trash") }
                .accessibilityLabel("Delete recording").help("Move to Trash")
                .disabled(item.isLive || selection != nil)
            }
            .fixedSize()
            .layoutPriority(1)
        }
        .buttonStyle(.borderless)
        .imageScale(.large)
    }

    private var transport: some View {
        VStack(spacing: 10) {
            if let error = player.loadError {
                Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
            }
            if let name = item.meta.finalFile, player.duration > 0, !peaks.isEmpty || selection != nil || window.isZoomed {
                RecordingWaveform(file: item.folder.appendingPathComponent(name), peaks: peaks, player: player,
                                  window: window, selection: $selection)
                    .id(item.id + name)
            } else {
                Slider(value: Binding(get: { scrub ?? player.position },
                                      set: { scrub = $0 }),
                       in: 0...max(player.duration, 0.1)) { editing in
                    if !editing, let scrub { player.seek(to: scrub); self.scrub = nil }
                }
            }
            HStack {
                Text(Format.duration(scrub ?? player.position)).monospacedDigit().fixedSize()
                Spacer()
                if item.meta.finalFile != nil, player.duration > 0.25 {
                    WaveformZoom(window: $window, selection: selection, position: player.position)
                    Spacer()
                }
                Text(Format.duration(player.duration)).monospacedDigit().foregroundStyle(.secondary).fixedSize()
            }
            .font(.caption)
            if window.isZoomed {
                WaveformNavigation(window: $window)
            }
            HStack(spacing: 18) {
                Button { player.skip(-15) } label: { Image(systemName: "gobackward.15") }
                Button { player.toggle() } label: {
                    Image(systemName: player.isPlaying ? "pause.circle.fill" : "play.circle.fill").font(.system(size: 34))
                }
                .accessibilityLabel(player.isPlaying ? "Pause playback" : "Play recording")
                .keyboardShortcut(.space, modifiers: [])
                Button { player.skip(15) } label: { Image(systemName: "goforward.15") }
                Picker("Speed", selection: $player.speed) {
                    Text("1×").tag(Float(1)); Text("1.5×").tag(Float(1.5)); Text("2×").tag(Float(2))
                }
                .labelsHidden().pickerStyle(.segmented).fixedSize()
            }
            .buttonStyle(.borderless)
            .imageScale(.large)
            if let selection {
                Divider()
                CutControls(item: item, model: model, player: player, range: selection,
                            step: window.isZoomed ? 0.01 : 0.1) { next in
                    self.selection = next
                    if let next, window.isZoomed {
                        let changed = next.lowerBound != selection.lowerBound ? next.lowerBound : next.upperBound
                        if changed < window.start || changed > window.end {
                            window.show(length: window.length, centeredAt: changed)
                        }
                    }
                }
            }
        }
        .padding(14)
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 12))
    }

    private var tracks: some View {
        VStack(alignment: .leading, spacing: 10) {
            trackRow("System audio", detail: item.outputDevices.joined(separator: ", "), color: .blue,
                     muted: $player.systemMuted, volume: $player.systemVolume)
            trackRow("Microphone", detail: item.micDevices.joined(separator: ", "), color: .orange,
                     muted: $player.micMuted, volume: $player.micVolume)
        }
    }

    private func trackRow(_ title: String, detail: String, color: Color, muted: Binding<Bool>, volume: Binding<Float>) -> some View {
        HStack(spacing: 10) {
            Toggle(title, isOn: Binding(get: { !muted.wrappedValue }, set: { muted.wrappedValue = !$0 }))
                .labelsHidden().toggleStyle(.switch).tint(color).controlSize(.small)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).lineLimit(1)
                if !detail.isEmpty { Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
            }
            .layoutPriority(1)
            Spacer(minLength: 8)
            Image(systemName: "speaker.wave.2.fill").foregroundStyle(.secondary).imageScale(.small)
            Slider(value: volume, in: 0...1).accessibilityLabel("\(title) volume").frame(minWidth: 70, maxWidth: 120).disabled(muted.wrappedValue)
        }
    }

    private var info: some View {
        GroupBox {
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
                row("Status", item.meta.state.rawValue.capitalized)
                row("Length", item.isLive ? "recording…" : Format.duration(item.duration))
                row("Parts", "\(item.meta.parts.count)")
                row("Output", item.outputDevices.joined(separator: ", "))
                row("Microphone", item.micDevices.joined(separator: ", "))
                if item.meta.micDeviceChanges.count > 1 {
                    row("Mic changes", item.meta.micDeviceChanges.map {
                        "\($0.time.formatted(date: .omitted, time: .standard)) → \($0.device?.deviceName ?? "none")"
                    }.joined(separator: "\n"))
                }
                row("Apps", item.appNames.joined(separator: ", "))
                row("Size", ByteCountFormatter.string(fromByteCount: item.bytes, countStyle: .file))
                row("Folder", item.folder.path)
            }
            .font(.callout)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func row(_ label: String, _ value: String) -> some View {
        GridRow {
            Text(label).foregroundStyle(.secondary)
            Text(value.isEmpty ? "—" : value)
        }
    }

    private func export(_ selection: SessionExport.Selection) {
        guard let name = item.meta.finalFile else { return }
        let file = item.folder.appendingPathComponent(name)
        let suffix = switch selection {
        case .both: ""
        case .system: " (System)"
        case .mic: " (Mic)"
        }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.mpeg4Audio]
        panel.nameFieldStringValue = "VoiceRecords " + item.start.formatted(.iso8601.year().month().day().dateSeparator(.dash)) +
            " " + item.start.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits)) + suffix + ".m4a"
        panel.nameFieldStringValue = panel.nameFieldStringValue.replacingOccurrences(of: ":", with: "-")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        exportJob = ExportJob(file: file, meta: item.meta, selection: selection, destination: url)
    }
}

private struct ExportJob: Identifiable {
    let id = UUID()
    let file: URL
    let meta: SessionMeta
    let selection: SessionExport.Selection
    let destination: URL
}

private struct ExportProgressSheet: View {
    let job: ExportJob
    @Environment(\.dismiss) private var dismiss
    @State private var progress = 0.0
    @State private var exportTask: Task<Void, Never>?
    @State private var exported = false
    @State private var errorMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(exported ? "Exported" : errorMessage == nil ? "Exporting…" : "Export failed").font(.headline)
            Text(job.destination.lastPathComponent).lineLimit(1).truncationMode(.middle)
            if exported {
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([job.destination]) }
            } else if let errorMessage {
                Text(errorMessage).foregroundStyle(.secondary)
                Button("Close") { dismiss() }
            } else {
                HStack {
                    ProgressView(value: progress)
                    Text(progress, format: .percent.precision(.fractionLength(0))).monospacedDigit()
                }
                Button("Cancel", role: .cancel) { exportTask?.cancel() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(24).frame(width: 360)
        .onAppear { exportTask = Task { await run() } }
        .onDisappear { exportTask?.cancel() }
    }

    private func run() async {
        do {
            try await SessionExport.write(file: job.file, meta: job.meta, selection: job.selection, to: job.destination) { value in
                await MainActor.run { progress = value }
            }
            exported = true
            try await Task.sleep(for: .seconds(3))
            dismiss()
        } catch {
            if Task.isCancelled { dismiss() } else { errorMessage = error.localizedDescription }
        }
    }
}
