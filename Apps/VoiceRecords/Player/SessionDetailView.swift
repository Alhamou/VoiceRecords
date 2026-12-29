import AppKit
import RecorderCore
import SwiftUI
import UniformTypeIdentifiers

struct SessionDetailView: View {
    let item: SessionItem
    let model: LibraryModel
    let player: SessionPlayer
    @State private var exportJob: ExportJob?
    @State private var window = WaveformWindow(duration: 0)
    @State private var selection: Range<Double>?
    @State private var confirmDelete = false
    @State private var showInfo = false
    @State private var title = ""
    @State private var peaks: [Float] = []

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: selection == nil ? 22 : 16) {
                header
                if item.isLive {
                    Label("Playback is available when recording ends.", systemImage: "record.circle")
                        .foregroundStyle(.secondary)
                } else {
                    PlaybackPanel(item: item, model: model, player: player, peaks: peaks,
                                  window: $window, selection: $selection)
                    if item.meta.finalFile == nil || item.meta.finalTracks?.count == 2 {
                        TrackMixer(item: item, player: player, editing: selection != nil)
                    }
                }
            }
            .frame(maxWidth: 1080, alignment: .leading)
            .padding(.horizontal, 28).padding(.top, 16).padding(.bottom, selection == nil ? 24 : 14)
            .frame(maxWidth: .infinity)
        }
        .toolbar { actions }
        .task(id: item.id + item.meta.state.rawValue + (item.meta.finalFile ?? "")) {
            selection = nil
            showInfo = false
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
        VStack(alignment: .leading, spacing: 7) {
            TextField("Recording title", text: $title)
                .textFieldStyle(.plain).lineLimit(1)
                .font(.system(.largeTitle, design: .rounded, weight: .bold))
                .help("Rename recording and press Return")
                .onSubmit {
                    title = title.trimmingCharacters(in: .whitespacesAndNewlines)
                    if title.isEmpty { title = item.meta.displayTitle }
                    else { Task { await model.rename(item.id, title: title) } }
                }
            HStack(spacing: 8) {
                if !item.appNames.isEmpty {
                    HStack(spacing: 4) {
                        SourceIcon(item: item, size: 18)
                        Text(item.appNames.joined(separator: ", ")).help(item.appNames.joined(separator: ", "))
                    }
                    Text("·")
                }
                if !item.meta.hasDefaultTitle {
                    Text(item.start.formatted(date: .abbreviated, time: .shortened)).fixedSize()
                    Text("·")
                }
                if item.meta.finalFile != nil {
                    Text("M4A")
                    Text("·")
                }
                if let tracks = item.meta.finalTracks {
                    Text(tracks.count == 1 ? "1 track" : "\(tracks.count) tracks").fixedSize()
                    Text("·")
                }
                Text(item.fileSize).fixedSize()
            }
            .lineLimit(1).foregroundStyle(.secondary)
        }
    }

    @ToolbarContentBuilder private var actions: some ToolbarContent {
        if #available(macOS 26, *) {
            ToolbarSpacer(.flexible, placement: .primaryAction)
        }
        ToolbarItemGroup(placement: .primaryAction) {
            Button { model.toggleStar(item) } label: {
                RecorderIcon.star(item.meta.starred).glyph
            }
            .accessibilityLabel(item.meta.starred ? "Remove from favorites" : "Add to favorites")
            .help("Starred recordings are never deleted automatically")
            .disabled(item.isLive)
            Button { model.showInFinder(item) } label: { RecorderIcon.folder.glyph }
                .accessibilityLabel("Show in Finder").help("Show in Finder")
            Menu {
                if let roles = item.meta.finalTracks {
                    Button("Export Both (mixed)…") { export(.both) }.disabled(roles.count != 2)
                    Button("Export System Audio Only…") { export(.system) }.disabled(!roles.contains(.system))
                    Button("Export Microphone Only…") { export(.mic) }.disabled(!roles.contains(.mic))
                } else {
                    Button("Export…") { export(.both) }
                }
            } label: { RecorderIcon.export.glyph }
            .accessibilityLabel("Export recording").help("Export recording")
            .disabled(item.meta.finalFile == nil || exportJob != nil || selection != nil)
            Button { showInfo.toggle() } label: { RecorderIcon.info.glyph }
                .accessibilityLabel("Recording information").help("Recording information")
                .popover(isPresented: $showInfo, arrowEdge: .bottom) { RecordingInfo(item: item) }
            Button(role: .destructive) { confirmDelete = true } label: { RecorderIcon.trash.glyph }
                .accessibilityLabel("Move to Trash").help("Move to Trash").disabled(item.isLive || selection != nil)
        }
        if #available(macOS 26, *) {
            ToolbarSpacer(.fixed, placement: .primaryAction)
        }
        ToolbarItem(placement: .primaryAction) {
            Button { toggleEditor() } label: {
                Label { Text(selection == nil ? "Edit" : "Cancel") } icon: {
                    (selection == nil ? RecorderIcon.scissors : .cancel).glyph
                }
            }
            .labelStyle(.titleAndIcon)
            .keyboardShortcut("e")
            .help(selection == nil ? "Remove a section of this recording" : "Cancel editing")
            .disabled(item.meta.finalFile == nil || player.sessionID != item.id || player.duration < 0.1)
        }
    }

    private func toggleEditor() {
        player.pause()
        if selection != nil { selection = nil; return }
        let length = min(10, window.length / 5)
        let position = (window.start...window.end).contains(player.position) ? player.position : window.time(at: 0.4)
        let start = min(position, window.end - length)
        selection = start..<min(window.end, start + length)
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

private struct RecordingInfo: View {
    let item: SessionItem

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("Recording information", systemImage: "info.circle").font(.headline)
            Divider()
            ScrollView {
                Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 9) {
                    row("Recorded", item.start.formatted(date: .long, time: .shortened))
                    row("Status", item.meta.state.rawValue.capitalized)
                    row("Length", item.isLive ? "Recording…" : Format.duration(item.duration))
                    row("Size", item.fileSize)
                    row("Parts", "\(item.meta.parts.count)")
                    row("Output", item.outputDevices.joined(separator: ", "))
                    row("Microphone", item.micDevices.joined(separator: ", "))
                    if item.meta.micDeviceChanges.count > 1 {
                        row("Mic changes", item.meta.micDeviceChanges.map {
                            "\($0.time.formatted(date: .omitted, time: .standard)) → \($0.device?.deviceName ?? "none")"
                        }.joined(separator: "\n"))
                    }
                    row("Apps", item.appNames.joined(separator: ", "))
                    row("Folder", item.folder.path)
                }
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 360).scrollBounceBehavior(.basedOnSize)
        }
        .padding(20).frame(width: 384)
    }

    private func row(_ label: String, _ value: String) -> some View {
        GridRow(alignment: .firstTextBaseline) {
            Text(label).foregroundStyle(.secondary).fixedSize()
            Text(value.isEmpty ? "—" : value).fixedSize(horizontal: false, vertical: true)
        }
    }
}
