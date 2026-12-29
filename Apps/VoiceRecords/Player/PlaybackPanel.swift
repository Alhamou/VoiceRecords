import RecorderCore
import SwiftUI

struct PlaybackPanel: View {
    let item: SessionItem
    let model: LibraryModel
    let player: SessionPlayer
    let peaks: [Float]
    @Binding var window: WaveformWindow
    @Binding var selection: Range<Double>?
    @State private var scrub: Double?

    var body: some View {
        VStack(spacing: selection == nil ? 14 : 10) {
            if let error = player.loadError {
                Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
            }
            HStack {
                PlaybackClock(player: player, scrub: scrub)
                Spacer()
                if item.meta.finalFile != nil, player.duration > 0.25 {
                    WaveformZoom(window: $window, selection: selection, player: player)
                }
            }
            if let name = item.meta.finalFile, player.duration > 0, !peaks.isEmpty || selection != nil || window.isZoomed {
                RecordingWaveform(file: item.folder.appendingPathComponent(name), peaks: peaks, player: player,
                                  window: $window, selection: $selection)
                    .id(item.id + name)
            } else {
                Slider(value: Binding(get: { scrub ?? player.position }, set: { scrub = $0 }),
                       in: 0...max(player.duration, 0.1)) { editing in
                    if !editing, let scrub { player.seek(to: scrub); self.scrub = nil }
                }
                .accessibilityLabel("Playback position")
                .frame(height: selection == nil ? 158 : 100)
            }
            if window.isZoomed {
                WaveformNavigation(window: $window)
            }
            TransportControls(player: player, editing: selection != nil)
            if let selection {
                Divider()
                CutControls(item: item, model: model, player: player, range: selection,
                            step: window.isZoomed ? 0.01 : 0.1) { next in
                    self.selection = next
                    if let next, window.isZoomed {
                        let changed = next.lowerBound != selection.lowerBound ? next.lowerBound : next.upperBound
                        if changed < window.start || changed > window.end {
                            window.show(length: window.length, centeredAt: changed)
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 20).padding(.vertical, selection == nil ? 18 : 14)
        .audioSurface(radius: 22)
    }
}

private struct PlaybackClock: View {
    let player: SessionPlayer
    let scrub: Double?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            Text(Format.duration(scrub ?? player.position))
                .font(.system(.title2, design: .rounded, weight: .semibold))
            Text("/").foregroundStyle(.tertiary)
            Text(Format.duration(player.duration)).foregroundStyle(.secondary)
        }
        .monospacedDigit().fixedSize()
        .accessibilityElement(children: .combine)
    }
}

private struct TransportControls: View {
    @Bindable var player: SessionPlayer
    let editing: Bool

    var body: some View {
        HStack(spacing: 20) {
            Button { player.skip(-15) } label: {
                Image(systemName: "gobackward.15").frame(width: 34, height: 34).contentShape(Rectangle())
            }
            .accessibilityLabel("Back 15 seconds").help("Back 15 seconds")
            Button { player.toggle() } label: {
                Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                    .offset(x: player.isPlaying ? 0 : 1.5)
                    .foregroundStyle(Color(nsColor: .windowBackgroundColor))
                    .frame(width: editing ? 44 : 52, height: editing ? 44 : 52)
                    .background(.primary, in: Circle())
                    .contentShape(Circle())
            }
            .keyboardShortcut(.space, modifiers: [])
            .accessibilityLabel(player.isPlaying ? "Pause playback" : "Play recording")
            .help(player.isPlaying ? "Pause (Space)" : "Play (Space)")
            Button { player.skip(15) } label: {
                Image(systemName: "goforward.15").frame(width: 34, height: 34).contentShape(Rectangle())
            }
            .accessibilityLabel("Forward 15 seconds").help("Forward 15 seconds")
        }
        .font(.title2.weight(.medium)).buttonStyle(.plain)
        .frame(maxWidth: .infinity)
        .overlay(alignment: .trailing) {
            Menu {
                Picker("Playback speed", selection: $player.speed) {
                    Text("1×").tag(Float(1))
                    Text("1.5×").tag(Float(1.5))
                    Text("2×").tag(Float(2))
                }
                .pickerStyle(.inline)
            } label: {
                HStack(spacing: 5) {
                    Text(player.speed.formatted(.number.precision(.fractionLength(0...1))) + "×")
                        .font(.body.weight(.semibold)).monospacedDigit()
                    Image(systemName: "chevron.down").font(.caption2.weight(.bold))
                }
                .padding(.horizontal, 12).frame(height: 30)
                .background(.primary.opacity(0.06), in: Capsule())
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .accessibilityLabel("Playback speed").accessibilityValue("\(player.speed) times")
            .help("Playback speed")
        }
        .disabled(player.duration <= 0)
    }
}

struct TrackMixer: View {
    let item: SessionItem
    @Bindable var player: SessionPlayer
    let editing: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: editing ? 10 : 16) {
            Text("Audio tracks").font(.title3.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            TrackRow(source: .system, detail: item.outputDevices.joined(separator: ", "),
                     muted: $player.systemMuted, volume: $player.systemVolume)
            Divider().padding(.leading, 46)
            TrackRow(source: .mic, detail: item.micDevices.joined(separator: ", "),
                     muted: $player.micMuted, volume: $player.micVolume)
        }
        .padding(.horizontal, 4)
    }
}

private struct TrackRow: View {
    let source: SessionMeta.Source
    let detail: String
    @Binding var muted: Bool
    @Binding var volume: Float

    var body: some View {
        HStack(spacing: 12) {
            TrackBadge(source: source)
            VStack(alignment: .leading, spacing: 2) {
                Text(source.label).font(.headline)
                if !detail.isEmpty {
                    Text(detail).font(.callout).foregroundStyle(.secondary)
                        .truncationMode(.middle).help(detail)
                }
            }
            .lineLimit(1).frame(minWidth: 108, maxWidth: .infinity, alignment: .leading)
            Image(systemName: muted || volume == 0 ? "speaker.slash.fill" : "speaker.wave.2.fill")
                .foregroundStyle(.secondary).imageScale(.small).frame(width: 16)
            Slider(value: $volume, in: 0...1)
                .accessibilityLabel("\(source.label) volume")
                .frame(minWidth: 92, maxWidth: 220).disabled(muted)
            Text(muted ? "Off" : volume.formatted(.percent.precision(.fractionLength(0))))
                .font(.callout).monospacedDigit().foregroundStyle(.secondary)
                .frame(width: 44, alignment: .trailing)
            Toggle(source.label, isOn: Binding(get: { !muted }, set: { muted = !$0 }))
                .labelsHidden().toggleStyle(.switch).controlSize(.small)
                .help(muted ? "Unmute \(source.label)" : "Mute \(source.label)")
        }
        .tint(source.tint)
    }
}
