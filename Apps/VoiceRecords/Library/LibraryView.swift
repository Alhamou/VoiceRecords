import AppKit
import SwiftUI
import RecorderCore

struct LibraryView: View {
    @State private var model = LibraryModel()
    @State private var player = SessionPlayer()
    @State private var columns: NavigationSplitViewVisibility = .all
    let searchRequest: Int

    var body: some View {
        NavigationSplitView(columnVisibility: $columns) {
            LibrarySidebar(model: model, searchRequest: searchRequest)
                .frame(minWidth: 250, idealWidth: 280)
                .navigationSplitViewColumnWidth(min: 250, ideal: 280, max: 320)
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
            // Constrain just the detail column so toggling the sidebar never resizes the window.
            .navigationSplitViewColumnWidth(min: 560, ideal: 700)
        }
        .toolbar(removing: .title)
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Button {
                    columns = columns == .detailOnly ? .all : .detailOnly
                } label: {
                    RecorderIcon.sidebar.glyph
                }
                .keyboardShortcut("s", modifiers: [.control, .command])
                .help(columns == .detailOnly ? "Show Sidebar" : "Hide Sidebar")
                .accessibilityLabel("Toggle sidebar")
            }
        }
        .onChange(of: searchRequest) { columns = .all }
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

private struct LibrarySidebar: View {
    @Bindable var model: LibraryModel
    let searchRequest: Int

    var body: some View {
        let groups = model.visibleDays
        let count = groups.reduce(0) { $0 + $1.sessions.count }
        VStack(spacing: 0) {
            RecordingSearch(text: $model.search, request: searchRequest)
                .frame(height: 32)
                .padding(.horizontal, 14).padding(.vertical, 8)
            List(selection: $model.selectedSession) {
                NowRow(model: model).tag("now")
                ForEach(groups) { group in
                    Section(dayLabel(group.day)) {
                        ForEach(group.sessions) { item in
                            RecordingRow(item: item, model: model).tag(item.id)
                        }
                    }
                }
            }
            .listStyle(.sidebar)
            .overlay {
                if groups.isEmpty {
                    ContentUnavailableView {
                        Label(model.search.isEmpty ? (model.starredOnly ? "No favorites" : "No recordings") : "No matches",
                              systemImage: !model.search.isEmpty ? "magnifyingglass" : model.starredOnly ? "star" : "waveform")
                    } actions: {
                        if model.starredOnly || !model.search.isEmpty {
                            Button("Show All") { model.search = ""; model.starredOnly = false }
                        }
                    }
                }
            }
            Divider()
            HStack {
                SettingsLink { RecorderIcon.settings.glyph.frame(width: 28, height: 28) }
                    .accessibilityLabel("Settings").help("Settings")
                Spacer()
                Group {
                    if model.starredOnly { Text(count == 1 ? "1 favorite" : "\(count) favorites") }
                    else { Text(count == 1 ? "1 recording" : "\(count) recordings") }
                }
                .font(.callout).foregroundStyle(.secondary).monospacedDigit()
                Spacer()
                Toggle(isOn: $model.starredOnly) {
                    RecorderIcon.star(model.starredOnly).glyph.frame(width: 28, height: 28)
                }
                .toggleStyle(.button)
                .help(model.starredOnly ? "Show all recordings" : "Show favorites only")
                .accessibilityLabel("Favorites only")
            }
            .buttonStyle(.borderless).imageScale(.large).lineLimit(1)
            .padding(.horizontal, 16).padding(.vertical, 9)
        }
    }

    private func dayLabel(_ day: Date) -> String {
        if Calendar.current.isDateInToday(day) { return "Today" }
        if Calendar.current.isDateInYesterday(day) { return "Yesterday" }
        return day.formatted(date: .abbreviated, time: .omitted)
    }
}

/// Native search handles typing, Escape, clear, and selection. An explicit Find command
/// can arrive while the split view is still revealing its sidebar.
private struct RecordingSearch: NSViewRepresentable {
    @Binding var text: String
    let request: Int

    func makeNSView(context: Context) -> NSSearchField {
        let field = NSSearchField()
        field.placeholderString = "Search recordings"
        field.setAccessibilityLabel("Search recordings")
        field.controlSize = .large
        field.sendsSearchStringImmediately = true
        field.target = context.coordinator
        field.action = #selector(Coordinator.search(_:))
        return field
    }

    func updateNSView(_ field: NSSearchField, context: Context) {
        if field.stringValue != text { field.stringValue = text }
        guard context.coordinator.handled != request else { return }
        context.coordinator.handled = request
        DispatchQueue.main.async { field.selectText(nil) }
    }

    func makeCoordinator() -> Coordinator { Coordinator(text: $text) }

    @MainActor final class Coordinator: NSObject {
        @Binding var text: String
        var handled = 0

        init(text: Binding<String>) { _text = text }

        @objc func search(_ field: NSSearchField) { text = field.stringValue }
    }
}

private struct NowRow: View {
    let model: LibraryModel

    var body: some View {
        let active = model.recorder?.currentSessionID != nil
        let paused = model.recorder?.state == .paused
        HStack(spacing: 9) {
            RecorderIcon.status(model.recorder?.menuBarIcon ?? .signal, model.recorder?.state ?? .idle).glyph
                .frame(width: 30)
                .accessibilityHidden(true)
            Text(active ? (paused ? "Paused" : "Recording") : "Now").font(.headline)
            Spacer()
            if active {
                Text(Format.duration(model.recorder?.recordedDuration ?? 0)).monospacedDigit()
            }
        }
        .padding(.vertical, 6)
    }
}

private struct RecordingRow: View {
    let item: SessionItem
    let model: LibraryModel

    var body: some View {
        let time = item.start.formatted(date: .omitted, time: .shortened)
        let automatic = item.meta.hasDefaultTitle
        HStack(spacing: 9) {
            SourceIcon(item: item, size: 30)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 4) {
                    Group {
                        if automatic {
                            ViewThatFits(in: .horizontal) {
                                Text("Recording \(time)").fixedSize()
                                Text(time)
                            }
                        } else {
                            Text(item.meta.displayTitle)
                        }
                    }
                    .font(.headline).monospacedDigit()
                    if item.meta.starred {
                        Image(systemName: "star.fill").font(.caption).accessibilityLabel("Favorite")
                    }
                }
                HStack(spacing: 4) {
                    if !automatic { Text(time).fixedSize() }
                    if !item.appNames.isEmpty {
                        if !automatic { Text("·") }
                        Text(item.appNames.joined(separator: ", "))
                    }
                    if automatic && item.appNames.count <= 1 {
                        if !item.appNames.isEmpty { Text("·") }
                        Text(item.fileSize).fixedSize()
                    }
                }
                .font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            RowDuration(model: model, item: item)
        }
        .lineLimit(1).padding(.vertical, 7)
        .accessibilityElement(children: .combine)
        .help(item.meta.displayTitle)
        .contextMenu {
            Button { model.toggleStar(item) } label: {
                Label { Text(item.meta.starred ? "Remove from Favorites" : "Add to Favorites") } icon: {
                    RecorderIcon.star(!item.meta.starred).glyph
                }
            }
            .disabled(item.isLive)
            Button { model.showInFinder(item) } label: {
                Label { Text("Show in Finder") } icon: { RecorderIcon.folder.glyph }
            }
        }
    }
}

// Agent meter updates can arrive ten times a second. Only the saving indicator in each
// row depends on recorder status, so don't recompute its title, date and app names.
private struct RowDuration: View {
    let model: LibraryModel
    let item: SessionItem

    var body: some View {
        if let saving = model.recorder?.compression, saving.sessionID == item.id {
            ProgressView(value: saving.progress).progressViewStyle(.circular).controlSize(.small)
                .accessibilityLabel("Saving recording")
        } else {
            Text(Format.duration(item.duration)).monospacedDigit().font(.callout)
                .foregroundStyle(.secondary).fixedSize()
        }
    }
}
