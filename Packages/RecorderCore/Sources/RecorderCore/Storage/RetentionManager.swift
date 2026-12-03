import Foundation

struct RetentionManager {
    let store: RecordingStore

    func run(now: Date, settings: Settings, trash: (URL) throws -> Void = {
        try FileManager.default.trashItem(at: $0, resultingItemURL: nil)
    }) throws {
        var items: [(folder: URL, meta: SessionMeta, size: Int64)] = []
        for (folder, meta) in try store.sessions() {
            let files = try store.fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.fileSizeKey])
            let size = try files.reduce(Int64(0)) { try $0 + Int64($1.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) }
            items.append((folder, meta, size))
        }
        var bytes = items.reduce(Int64(0)) { $0 + $1.size }
        // 0 means "no limit" for both settings (never "delete everything").
        let cutoff = settings.retentionDays > 0 ? now.addingTimeInterval(-Double(settings.retentionDays) * 86400) : nil
        let limit = settings.maxStorageGB > 0 ? settings.maxStorageGB * 1e9 : nil
        for item in items.sorted(by: { $0.meta.startedAt < $1.meta.startedAt }) {
            let tooOld = cutoff.map { item.meta.startedAt < $0 } ?? false
            let tooBig = limit.map { Double(bytes) > $0 } ?? false
            guard !item.meta.starred, item.meta.state != .recording, item.meta.state != .needsCompression, tooOld || tooBig else { continue }
            try trash(item.folder)
            bytes -= item.size
        }
    }

    static func lowDisk(_ bytes: Int64?) -> Bool { bytes.map { $0 < 2_000_000_000 } ?? false }
}
