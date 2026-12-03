import AppKit
import Foundation
import Observation
import RecorderCore

struct SessionItem: Identifiable, Equatable {
    let folder: URL
    var meta: SessionMeta
    var id: String { meta.id }

    var start: Date { meta.startedAt }
    var duration: TimeInterval { meta.parts.reduce(0) { $0 + $1.duration } }
    var isLive: Bool { meta.state == .recording }
    var appNames: [String] {
        var seen = Set<String>()
        return meta.audibleApps.map(\.name).filter { !$0.isEmpty && seen.insert($0).inserted }
    }
    var hasSystemAudio: Bool { meta.parts.contains { ($0.system.peakDb ?? -.infinity) > -60 } }
    var hasMicAudio: Bool { meta.parts.contains { ($0.mic.peakDb ?? -.infinity) > -50 } }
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
    var total: TimeInterval { sessions.reduce(0) { $0 + $1.duration } }
}

@MainActor @Observable
final class LibraryModel {
    private(set) var days: [DayGroup] = []
    private(set) var settings = (try? RecorderCore.Settings.load()) ?? RecorderCore.Settings()
    private(set) var recorder: RecorderStatus?
    private(set) var recorderError: String?
    var search = ""
    var selectedDay: Date?
    var selectedSession: String?

    private var all: [SessionItem] = []
    private var store: RecordingStore { RecordingStore(root: URL(fileURLWithPath: settings.storageRoot)) }

    var visibleDays: [DayGroup] {
        let query = search.trimmingCharacters(in: .whitespaces).lowercased()
        guard !query.isEmpty else { return days }
        return days.compactMap { group in
            let matches = group.sessions.filter { item in
                item.appNames.contains { $0.lowercased().contains(query) }
                    || item.micDevices.contains { $0.lowercased().contains(query) }
                    || item.outputDevices.contains { $0.lowercased().contains(query) }
                    || item.start.formatted(date: .long, time: .shortened).lowercased().contains(query)
            }
            return matches.isEmpty ? nil : DayGroup(day: group.day, sessions: matches)
        }
    }

    var sessionsForSelectedDay: [SessionItem] {
        guard let day = selectedDay else { return visibleDays.first?.sessions ?? [] }
        return visibleDays.first { $0.day == day }?.sessions ?? []
    }

    func session(_ id: String?) -> SessionItem? { id.flatMap { id in all.first { $0.id == id } } }

    func reload() async {
        settings = (try? RecorderCore.Settings.load()) ?? RecorderCore.Settings()
        let store = self.store
        let items = await Task.detached { store.browse().map { SessionItem(folder: $0.folder, meta: $0.meta) } }.value
        guard items != all else { return }
        all = items
        let calendar = Calendar.current
        let grouped = Dictionary(grouping: items) { calendar.startOfDay(for: $0.start) }
        days = grouped.map { DayGroup(day: $0.key, sessions: $0.value.sorted { $0.start > $1.start }) }
            .sorted { $0.day > $1.day }
        if let day = selectedDay, !days.contains(where: { $0.day == day }) { selectedDay = nil }
        if selectedDay == nil { selectedDay = days.first?.day }
    }

    func refreshRecorder() async {
        do {
            recorder = try await RecorderClient.status()
            recorderError = nil
        } catch {
            recorder = nil
            recorderError = "Recorder not reachable"
        }
    }

    // MARK: recording controls

    private(set) var inputs: [AudioDeviceInfo] = AudioDevices.inputs()
    var isRecordingOn: Bool { Agent.status == "enabled" && recorder?.userPaused == false }

    func setRecording(_ on: Bool) async {
        do {
            if on {
                if Agent.status != "enabled" { try Agent.service.register() }
                try await RecorderClient.setPaused(false, until: nil)
            } else {
                try await RecorderClient.setPaused(true, until: nil)
            }
        } catch { recorderError = error.localizedDescription }
        await refreshRecorder()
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

    func refreshInputs() { inputs = AudioDevices.inputs().filter { !$0.isVirtual } }

    // MARK: actions

    func toggleStar(_ item: SessionItem) {
        guard !item.isLive else { return }      // the recorder owns meta.json while a session is open
        var meta = item.meta
        meta.starred.toggle()
        do {
            try store.save(meta, in: item.folder)
            replace(item.id) { $0.meta = meta }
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

    private func replace(_ id: String, _ change: (inout SessionItem) -> Void) {
        if let i = all.firstIndex(where: { $0.id == id }) { change(&all[i]) }
        for d in days.indices {
            if let i = days[d].sessions.firstIndex(where: { $0.id == id }) { change(&days[d].sessions[i]) }
        }
    }
}

enum Format {
    static func duration(_ seconds: TimeInterval) -> String {
        let s = Int(seconds.rounded())
        if s >= 3600 { return String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) }
        return String(format: "%d:%02d", s / 60, s % 60)
    }
}
