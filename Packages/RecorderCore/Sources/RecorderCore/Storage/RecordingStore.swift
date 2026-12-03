import Foundation

struct RecordingStore {
    let root: URL
    let fm = FileManager.default

    func open(at date: Date) throws -> (URL, SessionMeta) {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyy/MM/dd"
        let day = root.appendingPathComponent(format.string(from: date))
        format.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        let id = format.string(from: date) + "_" + UUID().uuidString.lowercased()
        let folder = day.appendingPathComponent(id)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let meta = SessionMeta(id: id, startedAt: date,
                               appVersion: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev")
        try save(meta, in: folder)
        return (folder, meta)
    }

    func save(_ meta: SessionMeta, in folder: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(meta).write(to: folder.appendingPathComponent("meta.json"), options: .atomic)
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

    func recover() throws {
        for (folder, var meta) in try sessions() where meta.state == .recording {
            meta.state = .interrupted
            meta.endedAt = meta.parts.last.map { $0.start.addingTimeInterval($0.duration) } ?? meta.startedAt
            try save(meta, in: folder)
        }
    }
}
