import AppKit
import Foundation
import Observation
import RecorderCore

struct SessionItem: Identifiable, Equatable {
    let folder: URL
    var meta: SessionMeta
    var id: String { meta.id }

    var bytes: Int64 = 0
    var start: Date { meta.startedAt }
    var duration: TimeInterval { meta.parts.reduce(0) { $0 + $1.duration } }
    var isLive: Bool { meta.state == .recording }
    var appNames: [String] {
        var seen = Set<String>()
        return meta.audibleApps.map { Self.friendlyName($0) }.filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    /// Audio often comes from helper processes ("Microsoft Teams ModuleHost", "Safari Graphics and
    /// Media"); show the app people recognise instead.
    static func friendlyName(_ app: SessionMeta.App) -> String {
        let id = app.bundleID.lowercased()
        if id.hasPrefix("com.apple.webkit") { return "Safari" }
        if id.contains("systemsoundserver") || app.name == "systemsoundserverd" { return "System sounds" }
        if id.hasPrefix("com.microsoft.teams") { return "Microsoft Teams" }
        if id.hasPrefix("com.google.chrome") { return "Google Chrome" }
        if id.hasPrefix("com.anthropic.claudefordesktop") { return "Claude" }
        var name = app.name
        for suffix in [" ModuleHost", " Graphics and Media", " Helper (Renderer)", " Helper (GPU)", " Helper (Plugin)", " Helper", " Web Content", " Networking"] {
            if name.hasSuffix(suffix) { name = String(name.dropLast(suffix.count)) }
        }
        return name
    }
    var micDevices: [String] {
        var seen = Set<String>()
        return meta.parts.compactMap(\.mic.deviceName).filter { seen.insert($0).inserted }
    }
    var outputDevices: [String] {
        var seen = Set<String>()
        return meta.parts.compactMap(\.system.deviceName).filter { seen.insert($0).inserted }
    }
}

struct DayGroup: Identifiable, Equatable {
    let day: Date
    var sessions: [SessionItem]
    var id: Date { day }
}

@MainActor @Observable
final class LibraryModel {
    private(set) var days: [DayGroup] = []
    private(set) var settings = (try? RecorderCore.Settings.load()) ?? RecorderCore.Settings()
    private(set) var recorder: RecorderStatus?
    private(set) var recorderError: String?
    var search = ""
    var selectedSession: String?
    var showAll = false
    var selectedDevices: (mic: String?, output: String?) = (nil, nil)
    private var all: [SessionItem] = []
    private var store: RecordingStore { RecordingStore(root: URL(fileURLWithPath: settings.storageRoot)) }

    var visibleDays: [DayGroup] {
        let query = search.trimmingCharacters(in: .whitespaces)
        return days.compactMap { group in
            let matches = group.sessions.filter { item in
                (showAll || item.duration > 0) && (query.isEmpty ||
                ([item.meta.displayTitle, item.start.formatted()] + item.appNames).contains { $0.localizedCaseInsensitiveContains(query) })
            }
            return matches.isEmpty ? nil : DayGroup(day: group.day, sessions: matches)
        }
    }

    func session(_ id: String?) -> SessionItem? { id.flatMap { id in all.first { $0.id == id } } }

    func reload() async {
        settings = (try? RecorderCore.Settings.load()) ?? RecorderCore.Settings()
        let store = self.store
        let items = await Task.detached { store.browse().map {
            SessionItem(folder: $0.folder, meta: $0.meta, bytes: $0.meta.finalBytes ?? SettingsModel.folderSize($0.folder))
        } }.value
        guard items != all else { return }
        all = items
        let calendar = Calendar.current
        let grouped = Dictionary(grouping: items) { calendar.startOfDay(for: $0.start) }
        days = grouped.map { DayGroup(day: $0.key, sessions: $0.value.sorted { $0.start > $1.start }) }
            .sorted { $0.day > $1.day }
    }

    func refreshRecorder() async {
        do {
            let latest = try await RecorderClient.status()
            let savingChanged = latest.compression?.sessionID != recorder?.compression?.sessionID
            recorder = latest
            recorderError = recorder?.state == .error ? recorder?.lastError : nil
            if savingChanged { await reload() }
        } catch {
            recorder = nil
            recorderError = "Recorder not reachable"
        }
    }

    // MARK: recording controls

    private(set) var inputs: [AudioDeviceInfo] = AudioDevices.inputs()
    private(set) var busy = false
    func perform(_ command: RecordingEngine.Command) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do {
            if command == .start && Agent.status != "enabled" { try Agent.service.register() }
            recorder = try await RecorderClient.perform(command)
            recorderError = recorder?.lastError
            await reload()
        } catch { recorderError = error.localizedDescription }
    }
    func rename(_ id: String, title: String) async {
        let clean = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        do {
            if recorder?.currentSessionID == id {
                guard try await RecorderClient.rename(id, title: clean) else { throw CocoaError(.fileWriteUnknown) }
                await refreshRecorder()
            } else if let item = session(id), !item.isLive {
                try store.update(in: item.folder) { $0.title = clean }
            }
            await reload()
        } catch { recorderError = error.localizedDescription }
    }

    func setMic(_ uid: String?) async {
        var next = (try? RecorderCore.Settings.load()) ?? RecorderCore.Settings()
        next.micDeviceUID = uid
        do {
            try next.save()
            settings = next
            try await RecorderClient.reloadSettings()
        } catch { recorderError = error.localizedDescription }
        await refreshRecorder()
    }

    func refreshInputs() {
        inputs = AudioDevices.inputs().filter { !$0.isVirtual }
        selectedDevices = AudioDevices.selection(settings: settings)
    }

    // MARK: actions

    func toggleStar(_ item: SessionItem) {
        guard !item.isLive else { return }      // the recorder owns meta.json while a session is open
        do {
            try store.update(in: item.folder) { $0.starred.toggle() }
            Task { await reload() }
        } catch { NSSound.beep() }
    }

    func showInFinder(_ item: SessionItem) {
        NSWorkspace.shared.activateFileViewerSelecting([item.folder])
    }

    func moveToTrash(_ item: SessionItem) {
        guard !item.isLive else { return }
        do {
            try FileManager.default.trashItem(at: item.folder, resultingItemURL: nil)
            if selectedSession == item.id { selectedSession = nil }
            all.removeAll { $0.id == item.id }
            days = days.compactMap { group in
                let rest = group.sessions.filter { $0.id != item.id }
                return rest.isEmpty ? nil : DayGroup(day: group.day, sessions: rest)
            }
        } catch { NSSound.beep() }
    }


}

enum Format {
    static func duration(_ seconds: TimeInterval) -> String {
        let s = Int(seconds.rounded())
        if s >= 3600 { return String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) }
        return String(format: "%d:%02d", s / 60, s % 60)
    }
}
