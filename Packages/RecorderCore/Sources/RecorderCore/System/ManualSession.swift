import Foundation

struct ManualSession: Codable {
    var state = RecorderStatus.State.idle
    var folder: URL?
    var sessionID: String?
    var boot: String?
    var pausedSeconds: TimeInterval = 0
    var pausedAt: Date?

    static func bootID() throws -> String {
        var buffer = [CChar](repeating: 0, count: 64)
        var size = buffer.count
        guard sysctlbyname("kern.bootsessionuuid", &buffer, &size, nil, 0) == 0 else {
            throw POSIXError(.EIO)
        }
        return String(decoding: buffer.prefix(while: { $0 != 0 }).map(UInt8.init(bitPattern:)), as: UTF8.self)
    }

    mutating func start(folder: URL, boot: String) {
        guard state == .idle else { return }
        self.folder = folder
        sessionID = folder.lastPathComponent
        self.boot = boot
        state = .recording
    }
    mutating func pause(at date: Date) {
        guard state == .recording else { return }
        state = .paused
        pausedAt = date
    }
    mutating func resume(at date: Date) {
        guard state == .paused else { return }
        pausedSeconds = pausedDuration(at: date)
        pausedAt = nil
        state = .recording
    }
    mutating func stop() { self = Self() }
    func pausedDuration(at date: Date) -> TimeInterval {
        pausedSeconds + (pausedAt.map { max(0, date.timeIntervalSince($0)) } ?? 0)
    }

    static let url = Settings.defaultURL.deletingLastPathComponent().appendingPathComponent("state.json")
    static func load(from url: URL = url, boot: String? = nil) throws -> Self {
        guard FileManager.default.fileExists(atPath: url.path) else { return Self() }
        let data = try Data(contentsOf: url)
        if let old = try JSONSerialization.jsonObject(with: data) as? [String: Any], old["paused"] != nil { return Self() }
        let saved = try JSONDecoder().decode(Self.self, from: data)
        return boot == nil || saved.boot == boot ? saved : Self()
    }
    func save(to url: URL = Self.url) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(self).write(to: url, options: .atomic)
    }
}
