import SwiftUI
import RecorderCore

struct LibraryView: View {
    @State private var model = LibraryModel()
    @State private var player = SessionPlayer()
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        NavigationSplitView {
            List(model.visibleDays, selection: $model.selectedDay) { group in
                VStack(alignment: .leading, spacing: 2) {
                    Text(group.day.formatted(.dateTime.weekday(.wide).day().month(.wide)))
                    Text("\(group.sessions.count) recordings · \(Format.duration(group.total))")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .tag(group.day)
            }
            .navigationSplitViewColumnWidth(min: 190, ideal: 220)
            .overlay {
                if model.days.isEmpty {
                    ContentUnavailableView("No recordings yet", systemImage: "waveform",
                                           description: Text("Sessions appear here as soon as your Mac plays or hears sound."))
                }
            }
        } content: {
            List(model.sessionsForSelectedDay, selection: $model.selectedSession) { item in
                SessionRow(item: item).tag(item.id)
                    .contextMenu { actions(for: item) }
            }
            .navigationSplitViewColumnWidth(min: 260, ideal: 320)
        } detail: {
            Group {
                if let item = model.session(model.selectedSession) {
                    SessionDetailView(item: item, model: model, player: player)
                } else {
                    ContentUnavailableView("Select a recording", systemImage: "play.circle")
                }
            }
            .navigationSplitViewColumnWidth(min: 400, ideal: 460)
        }
        .searchable(text: $model.search, placement: .toolbar, prompt: "Apps, devices, dates")
        .toolbar {
            ToolbarItemGroup(placement: .principal) {
                RecorderStatusBadge(model: model)
                Button {
                    Task { await model.setRecording(!model.isRecordingOn) }
                } label: {
                    Label(model.isRecordingOn ? "Stop Recording" : "Start Recording",
                          systemImage: model.isRecordingOn ? "stop.circle.fill" : "record.circle")
                        .labelStyle(.titleAndIcon)
                }
                .tint(model.isRecordingOn ? .red : .accentColor)
                .help(model.isRecordingOn ? "Stop recording until you start it again" : "Start recording")
                Menu {
                    Picker("Microphone", selection: Binding(
                        get: { model.settings.micDeviceUID },
                        set: { uid in Task { await model.setMic(uid) } })) {
                        Text("Automatic").tag(String?.none)
                        ForEach(model.inputs) { device in
                            Text(device.name).tag(String?.some(device.uid))
                        }
                    }
                    .pickerStyle(.inline)
                } label: {
                    Label(model.recorder?.micDeviceName ?? "Microphone", systemImage: "mic")
                        .labelStyle(.titleAndIcon)
                }
                .onAppear { model.refreshInputs() }
                .help("Which microphone to record")
            }
        }
        .frame(minWidth: 1060, minHeight: 560)
        .task {
            // Library and recorder state refresh while the window is open.
            while !Task.isCancelled {
                await model.reload()
                await model.refreshRecorder()
                model.refreshInputs()
                try? await Task.sleep(for: .seconds(3))
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await model.reload() } }
        }
    }

    @ViewBuilder
    private func actions(for item: SessionItem) -> some View {
        Button(item.meta.starred ? "Unstar" : "Star (keep forever)") { model.toggleStar(item) }
            .disabled(item.isLive)
        Button("Show in Finder") { model.showInFinder(item) }
        Divider()
        Button("Move to Trash", role: .destructive) { model.moveToTrash(item) }
            .disabled(item.isLive)
    }
}

private struct SessionRow: View {
    let item: SessionItem

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: item.isLive ? "record.circle.fill" : (item.meta.state == .interrupted ? "exclamationmark.circle" : "waveform"))
                .foregroundStyle(item.isLive ? .red : (item.meta.state == .interrupted ? .orange : .secondary))
                .frame(width: 18)
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(item.start.formatted(date: .omitted, time: .shortened)).font(.headline)
                    Text(item.isLive ? "recording…" : Format.duration(item.duration))
                        .foregroundStyle(.secondary).monospacedDigit()
                    Spacer()
                    if item.meta.starred { Image(systemName: "star.fill").foregroundStyle(.yellow) }
                }
                Text(item.appNames.isEmpty ? "—" : item.appNames.joined(separator: ", "))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                HStack(spacing: 6) {
                    if item.hasMicAudio { Badge(text: "Mic", color: .orange) }
                    if item.hasSystemAudio { Badge(text: "System", color: .blue) }
                }
            }
        }
        .padding(.vertical, 3)
    }
}

struct Badge: View {
    let text: String
    let color: Color
    var body: some View {
        Text(text).font(.caption2.weight(.semibold))
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(color.opacity(0.18), in: Capsule())
            .foregroundStyle(color)
    }
}

private struct RecorderStatusBadge: View {
    let model: LibraryModel

    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 8, height: 8)
            Text(label).font(.callout)
        }
        .padding(.horizontal, 10).padding(.vertical, 4)
        .background(.quaternary.opacity(0.5), in: Capsule())
        .help(model.recorder?.warning ?? model.recorderError ?? "")
    }

    private var label: String {
        guard let status = model.recorder else { return model.recorderError ?? "…" }
        if status.userPaused { return "Paused" }
        if let warning = status.warning { return warning }
        switch status.state {
        case .recording: return "Recording · " + Format.duration(status.sessionDuration)
        case .idle: return "Waiting for sound"
        case .paused: return "Paused"
        case .error: return status.lastError ?? "Error"
        }
    }

    private var color: Color {
        guard let status = model.recorder else { return .gray }
        if status.userPaused { return .gray }
        if status.warning != nil || status.state == .error { return .yellow }
        return status.state == .recording ? .red : .green
    }
}
