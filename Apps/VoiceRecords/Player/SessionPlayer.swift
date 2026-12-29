import AVFoundation
import Foundation
import Observation
import RecorderCore

/// Plays a finished recording or constructs an aligned timeline from raw parts.
@MainActor @Observable
final class SessionPlayer {
    private(set) var duration: Double = 0
    private(set) var position: Double = 0
    private(set) var isPlaying = false
    private(set) var loadError: String?
    private var finalFile: URL?
    private(set) var sessionID: String?
    var systemVolume: Float = 1 { didSet { applyMix() } }
    var micVolume: Float = 1 { didSet { applyMix() } }
    var systemMuted = false { didSet { applyMix() } }
    var micMuted = false { didSet { applyMix() } }
    var speed: Float = 1 { didSet { if isPlaying { player.rate = speed } } }

    @ObservationIgnored private let player = AVPlayer()
    @ObservationIgnored private var systemTrack: AVAssetTrack?
    @ObservationIgnored private var micTrack: AVAssetTrack?
    @ObservationIgnored nonisolated(unsafe) private var timeObserver: Any?
    @ObservationIgnored private var endObserver: NSObjectProtocol?

    init() {
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 10), queue: .main) { [weak self] time in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.position = time.seconds.isFinite ? time.seconds : 0
                self.isPlaying = self.player.rate != 0
            }
        }
    }

    deinit {
        if let timeObserver { player.removeTimeObserver(timeObserver) }
    }

    func load(_ item: SessionItem) async {
        let final = item.meta.finalFile.map { item.folder.appendingPathComponent($0) }
        guard item.id != sessionID || finalFile != final || player.currentItem == nil else { return }
        stop()
        sessionID = item.id
        finalFile = final
        loadError = nil
        do {
            let playerItem: AVPlayerItem
            if let final {
                let asset = AVURLAsset(url: final)
                let time = try await asset.load(.duration)
                let tracks = try await asset.loadTracks(withMediaType: .audio)
                guard !Task.isCancelled, sessionID == item.id else { return }
                if let roles = item.meta.finalTracks, roles.count == 2 {
                    guard roles.count == tracks.count else { throw CocoaError(.fileReadCorruptFile) }
                    for (role, track) in zip(roles, tracks) {
                        switch role {
                        case .system: systemTrack = track
                        case .mic: micTrack = track
                        }
                    }
                }
                duration = time.seconds
                playerItem = AVPlayerItem(asset: asset)
            } else {
                let built = try await Self.build(item)
                guard !Task.isCancelled, sessionID == item.id else { return }
                systemTrack = built.system
                micTrack = built.mic
                duration = built.composition.duration.seconds
                playerItem = AVPlayerItem(asset: built.composition)
            }
            player.replaceCurrentItem(with: playerItem)
            if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
            endObserver = NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification,
                                                                 object: playerItem, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.isPlaying = false }
            }
            applyMix()
        } catch {
            guard !Task.isCancelled, sessionID == item.id else { return }
            loadError = "Could not open this recording: \(error.localizedDescription)"
            duration = 0
        }
    }

    func pause() {
        player.pause()
        player.currentItem?.forwardPlaybackEndTime = .invalid
        isPlaying = false
    }

    func preview(_ selection: Range<Double>) {
        pause()
        seek(to: selection.lowerBound)
        player.currentItem?.forwardPlaybackEndTime = CMTime(seconds: selection.upperBound, preferredTimescale: 48_000)
        player.rate = speed
        isPlaying = true
    }

    func toggle() {
        guard player.currentItem != nil else { return }
        if player.rate != 0 { pause(); return }
        player.currentItem?.forwardPlaybackEndTime = .invalid
        if duration > 0, position >= duration - 0.05 { seek(to: 0) }
        player.rate = speed
        isPlaying = true
    }

    func seek(to seconds: Double) {
        player.currentItem?.forwardPlaybackEndTime = .invalid
        let t = max(0, min(duration, seconds))
        position = t
        player.seek(to: CMTime(seconds: t, preferredTimescale: 48_000), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func skip(_ delta: Double) { seek(to: position + delta) }

    func stop() {
        player.pause()
        isPlaying = false
        player.replaceCurrentItem(with: nil)
        sessionID = nil
        finalFile = nil
        systemTrack = nil
        micTrack = nil
        position = 0
        duration = 0
    }

    // MARK: mix / export

    private func currentMix() -> AVAudioMix? {
        var params: [AVAudioMixInputParameters] = []
        if let systemTrack {
            let p = AVMutableAudioMixInputParameters(track: systemTrack)
            p.setVolume(systemMuted ? 0 : systemVolume, at: .zero)
            params.append(p)
        }
        if let micTrack {
            let p = AVMutableAudioMixInputParameters(track: micTrack)
            p.setVolume(micMuted ? 0 : micVolume, at: .zero)
            params.append(p)
        }
        guard !params.isEmpty else { return nil }
        let mix = AVMutableAudioMix()
        mix.inputParameters = params
        return mix
    }

    private func applyMix() { player.currentItem?.audioMix = currentMix() }

    // MARK: building

    private struct Built: @unchecked Sendable {
        let composition: AVMutableComposition
        let system: AVMutableCompositionTrack?
        let mic: AVMutableCompositionTrack?
    }

    private static func build(_ item: SessionItem) async throws -> Built {
        let composition = AVMutableComposition()
        let system = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
        let mic = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
        var cursor = CMTime.zero
        var inserted = 0
        for part in item.meta.parts.sorted(by: { $0.index < $1.index }) {
            let systemURL = item.folder.appendingPathComponent(part.system.file)
            let micURL = item.folder.appendingPathComponent(part.mic.file)
            let partLength = CMTime(seconds: part.duration, preferredTimescale: 48_000)
            var longest = CMTime.zero
            for (url, track) in [(systemURL, system), (micURL, mic)] {
                guard FileManager.default.fileExists(atPath: url.path), let track else { continue }
                let asset = AVURLAsset(url: url)
                guard let source = try? await asset.loadTracks(withMediaType: .audio).first,
                      let length = try? await asset.load(.duration) else { continue }
                let range = CMTimeRange(start: .zero, duration: CMTimeMinimum(length, partLength))
                try track.insertTimeRange(range, of: source, at: cursor)
                longest = CMTimeMaximum(longest, range.duration)
                inserted += 1
            }
            cursor = cursor + (longest > .zero ? longest : partLength)
        }
        guard inserted > 0 else { throw CocoaError(.fileReadCorruptFile) }
        return Built(composition: composition,
                     system: system?.segments.isEmpty == false ? system : nil,
                     mic: mic?.segments.isEmpty == false ? mic : nil)
    }
}
