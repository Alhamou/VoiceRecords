import Foundation

/// User pause survives recorder restarts (launchd relaunch, reboot).
/// `until == nil` while paused means "until I resume".
struct PauseState: Codable, Equatable {
    var paused = false
    var until: Date?

    static let url = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/VoiceRecords/state.json")

    static func load(from url: URL = PauseState.url) -> PauseState {
        guard let data = try? Data(contentsOf: url),
              let state = try? JSONDecoder().decode(PauseState.self, from: data) else { return PauseState() }
        if state.paused, let until = state.until, until <= Date() { return PauseState() }
        return state
    }

    func save(to url: URL = PauseState.url) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(self).write(to: url, options: .atomic)
    }
}
