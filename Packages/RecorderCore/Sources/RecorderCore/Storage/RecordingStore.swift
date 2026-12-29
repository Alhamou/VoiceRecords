import Foundation

public struct RecordingStore: Sendable {
    public let root: URL
    var fm: FileManager { .default }
    public init(root: URL) { self.root = root }

    func open(at date: Date) throws -> (URL, SessionMeta) {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyy/MM/dd"
        let day = root.appendingPathComponent(format.string(from: date))
        format.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        let id = format.string(from: date) + "_" + UUID().uuidString.lowercased()
        let folder = day.appendingPathComponent(id)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let meta = SessionMeta(title: SessionMeta.defaultTitle(date), id: id, startedAt: date,
                               appVersion: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev")
        try save(meta, in: folder)
        return (folder, meta)
    }

    public func save(_ meta: SessionMeta, in folder: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(meta).write(to: folder.appendingPathComponent("meta.json"), options: .atomic)
    }

    public func update(in folder: URL, _ change: (inout SessionMeta) throws -> Void) throws {
        let url = folder.appendingPathComponent("meta.json")
        var coordinationError: NSError?
        var result: Result<Void, Error>?
        NSFileCoordinator().coordinate(writingItemAt: url, options: [], error: &coordinationError) { target in
            result = Result {
                var meta = try JSONDecoder().decode(SessionMeta.self, from: Data(contentsOf: target))
                try change(&meta)
                try save(meta, in: target.deletingLastPathComponent())
            }
        }
        if let coordinationError { throw coordinationError }
        try result?.get()
    }

    func sessions() throws -> [(URL, SessionMeta)] {
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        let files = fm.enumerator(at: root, includingPropertiesForKeys: [.isSymbolicLinkKey], options: [.skipsHiddenFiles])
        var entries: [(URL, SessionMeta)] = []
        while let url = files?.nextObject() as? URL {
            guard url.lastPathComponent == "meta.json",
                  try url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == false else { continue }
            let folder = url.deletingLastPathComponent()
            let meta = try JSONDecoder().decode(SessionMeta.self, from: Data(contentsOf: url))
            if folder.lastPathComponent == meta.id { entries.append((folder, meta)) }
        }
        return entries
    }

    /// For the library UI: like `sessions()` but skips unreadable folders instead of failing.
    public func browse() -> [(folder: URL, meta: SessionMeta)] {
        guard let files = fm.enumerator(at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { return [] }
        var entries: [(folder: URL, meta: SessionMeta)] = []
        while let url = files.nextObject() as? URL {
            guard url.lastPathComponent == "meta.json",
                  let data = try? Data(contentsOf: url),
                  let meta = try? JSONDecoder().decode(SessionMeta.self, from: data) else { continue }
            let folder = url.deletingLastPathComponent()
            if folder.lastPathComponent == meta.id { entries.append((folder, meta)) }
        }
        return entries.sorted { $0.meta.startedAt > $1.meta.startedAt }
    }

    func recover(except id: String? = nil) throws {
        for entry in browse() {
            var meta = try reconcile(in: entry.folder, meta: entry.meta)
            let folder = entry.folder
            guard meta.state == .recording, meta.id != id else { continue }
            meta.state = .interrupted
            meta.endedAt = meta.parts.last.map { $0.start.addingTimeInterval($0.duration) } ?? meta.startedAt
            try save(meta, in: folder)
        }
    }
}
