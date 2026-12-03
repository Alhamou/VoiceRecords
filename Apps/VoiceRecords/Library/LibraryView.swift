import AppKit
import SwiftUI
import RecorderCore

struct LibraryView: View {
    @State private var model = LibraryModel()
    @State private var player = SessionPlayer()
    @State private var columns: NavigationSplitViewVisibility = .all

    var body: some View {
        NavigationSplitView(columnVisibility: $columns) {
            List(selection: $model.selectedSession) {
                Label("Now", systemImage: "record.circle").tag("now")
                ForEach(model.visibleDays) { group in
                    Section(Calendar.current.isDateInToday(group.day) ? "Today" : Calendar.current.isDateInYesterday(group.day) ?
                            "Yesterday" : group.day.formatted(date: .abbreviated, time: .omitted)) {
                        ForEach(group.sessions) { item in
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Text(item.meta.displayTitle).font(.headline).lineLimit(1)
                                    if item.meta.starred { Image(systemName: "star.fill").imageScale(.small) }
                                }
                                HStack(spacing: 4) {
                                    Text(item.start.formatted(date: .omitted, time: .shortened) + " · " + Format.duration(item.duration) + " ·")
                                    if let saving = model.recorder?.compression, saving.sessionID == item.id {
                                        Text("Saving…")
                                        ProgressView(value: saving.progress).frame(width: 48)
                                    } else {
                                        Text(ByteCountFormatter.string(fromByteCount: item.bytes, countStyle: .file))
                                    }
                                }
                                .lineLimit(1).font(.caption).foregroundStyle(.secondary)
                                if !item.appNames.isEmpty {
                                    HStack(spacing: 4) {
                                        ForEach(item.meta.audibleApps.prefix(3), id: \.bundleID) { app in
                                            if let icon = AppIconCache.icon(for: app.bundleID) {
                                                Image(nsImage: icon).resizable().frame(width: 14, height: 14)
                                            }
                                        }
                                        Text(item.appNames.joined(separator: ", ")).lineLimit(1)
                                    }.font(.caption).foregroundStyle(.secondary)
                                }
                            }.padding(.vertical, 4).tag(item.id)
                        }
                    }
                }
            }
            .safeAreaInset(edge: .bottom) {
                Toggle("Show all recordings", isOn: $model.showAll).controlSize(.small)
                    .padding(12).frame(maxWidth: .infinity, alignment: .leading).background(.bar)
            }
            .navigationSplitViewColumnWidth(288)   // fixed: rows never re-wrap while it animates
            .toolbar(removing: .sidebarToggle)
        } detail: {
            Group {
            if let item = model.session(model.selectedSession), item.id != model.recorder?.currentSessionID {
                SessionDetailView(item: item, model: model, player: player)
                    .onDisappear { player.stop() }
            } else {
                RecordingPanel(model: model)
            }
            }
            // The minimum lives on the detail column, not on the whole window: a window minimum made
            // the window itself grow and shrink each time the sidebar opened or closed (the judder).
            .navigationSplitViewColumnWidth(min: 560, ideal: 700)
        }
        // No title, search or system sidebar button in the toolbar: the system button jumps between
        // the sidebar and the window edge while the sidebar animates. Ours stays next to the
        // window buttons.
        .toolbar(removing: .title)
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Button {
                    // No extra withAnimation: the split view animates itself; a second animation made it judder.
                    columns = columns == .detailOnly ? .all : .detailOnly
                } label: {
                    Image(systemName: "sidebar.left")
                }
                .help(columns == .detailOnly ? "Show Sidebar" : "Hide Sidebar")
            }
        }
        .frame(minHeight: 620)
        .task {
            model.selectedSession = "now"
            while !Task.isCancelled {
                await model.reload()
                model.refreshInputs()
                try? await Task.sleep(for: .seconds(3))
            }
        }
        .task {
            while !Task.isCancelled {
                await model.refreshRecorder()
                try? await Task.sleep(for: .milliseconds(model.recorder?.compression != nil ? 200 : model.recorder?.state == .recording ? 100 : 800))
            }
        }
    }
}

private struct RecordingPanel: View {
    let model: LibraryModel
    @State private var title = ""
    private var status: RecorderStatus? { model.recorder }
    private var active: Bool { status?.currentSessionID != nil }
    private var recording: Bool { status?.state == .recording }

    var body: some View {
        VStack(spacing: 24) {
            if active {
                TextField("Recording title", text: $title)
                    .textFieldStyle(.plain).multilineTextAlignment(.center).font(.title2)
                    .onSubmit { if let id = status?.currentSessionID { Task { await model.rename(id, title: title) } } }
                HStack {
                    if recording {
                        Image(systemName: "circle.fill").foregroundStyle(.red).symbolEffect(.pulse)
                    }
                    Text(recording ? "Recording" : "Paused").font(.headline)
                }
                Text(clock(status?.recordedDuration ?? 0))
                    .font(.system(size: 64, weight: .light, design: .rounded)).monospacedDigit()
                    .foregroundStyle(recording ? .primary : .secondary)
                    .accessibilityLabel("Recorded time " + clock(status?.recordedDuration ?? 0))
                if (status?.pausedDuration ?? 0) > 0 { Text("Paused " + clock(status?.pausedDuration ?? 0)).foregroundStyle(.secondary) }
                if recording {
                    VStack(spacing: 16) {
                        meter("Microphone", status?.micLevelDBFS)
                        meter("System audio", status?.systemLevelDBFS)
                    }
                }
                HStack(spacing: 16) {
                    Button(recording ? "Pause" : "Resume", systemImage: recording ? "pause.fill" : "play.fill") {
                        Task { await model.perform(recording ? .pause : .resume) }
                    }
                    Button("Stop", systemImage: "stop.fill") {
                        Task {
                            if let id = status?.currentSessionID, title != status?.sessionTitle {
                                await model.rename(id, title: title)
                            }
                            await model.perform(.stop)
                        }
                    }
                        .buttonStyle(.borderedProminent)
                }.controlSize(.large)
            } else if let saving = status?.compression {
                Text("Saving recording…").font(.title2)
                ProgressView(value: saving.progress)
                Text(saving.progress, format: .percent.precision(.fractionLength(0))).monospacedDigit()
            } else {
                Button { Task { await model.perform(.start) } } label: {
                    Image(systemName: "record.circle").font(.system(size: 64)).foregroundStyle(.red)
                }.buttonStyle(.plain).accessibilityLabel("Start Recording")
                Text("Start Recording").font(.largeTitle.weight(.semibold))
                Text("Record what your Mac plays and what you say.").foregroundStyle(.secondary)
            }
            HStack(spacing: 16) {
                Label(status?.micDeviceName ?? model.selectedDevices.mic ?? "No microphone", systemImage: "mic")
                Label(status?.outputDeviceName ?? model.selectedDevices.output ?? "No output", systemImage: "speaker.wave.2")
            }.fixedSize().font(.callout)
            if let message = status?.warning ?? model.recorderError { Text(message).font(.callout).foregroundStyle(.secondary) }
        }
        .padding(32).frame(maxWidth: 540).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 24))
        .padding(32).frame(maxWidth: .infinity, maxHeight: .infinity)
        .disabled(model.busy)
        .animation(.smooth, value: status?.state)
        .onChange(of: status?.sessionTitle, initial: true) { _, value in title = value ?? "" }
    }

    private func clock(_ seconds: Double) -> String {
        let s = Int(seconds)
        return String(format: "%02d:%02d:%02d", s / 3600, s / 60 % 60, s % 60)
    }
    private func meter(_ name: String, _ db: Double?) -> some View {
        HStack {
            Text(name).frame(width: 100, alignment: .leading)
            ProgressView(value: max(0, min(1, ((db ?? -60) + 60) / 60)))
                .animation(.linear(duration: 0.1), value: db).accessibilityLabel(name + " level")
        }
    }
}



/// App icons for the sidebar rows. Looking them up on disk in `body` ran on every animation frame
/// while the sidebar opened, which made it judder.
@MainActor
enum AppIconCache {
    private static var cache: [String: NSImage?] = [:]
    static func icon(for bundleID: String) -> NSImage? {
        if let hit = cache[bundleID] { return hit }
        let image = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
            .map { NSWorkspace.shared.icon(forFile: $0.path) }
        image?.size = NSSize(width: 28, height: 28)
        cache[bundleID] = image
        return image
    }
}
