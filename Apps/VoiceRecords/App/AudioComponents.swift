import AppKit
import RecorderCore
import SwiftUI

extension SessionMeta.Source {
    var label: String { self == .system ? "System audio" : "Microphone" }
    var tint: Color { self == .system ? .blue : .orange }
    var icon: RecorderIcon { self == .system ? .speaker : .mic }
}

struct TrackBadge: View {
    let source: SessionMeta.Source

    var body: some View {
        source.icon.glyph
            .frame(width: 34, height: 34)
            .background(source.tint.opacity(0.14), in: RoundedRectangle(cornerRadius: 10))
            .accessibilityHidden(true)
    }
}

extension View {
    func audioSurface(radius: CGFloat = 18) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        return background(Color(nsColor: .controlBackgroundColor).opacity(0.72), in: shape)
            .overlay { shape.strokeBorder(.primary.opacity(0.08), lineWidth: 1).allowsHitTesting(false) }
    }
}

struct SourceIcon: View {
    let item: SessionItem
    let size: CGFloat

    var body: some View {
        Group {
            if let app = item.meta.audibleApps.first, let icon = AppIconCache.icon(for: app) {
                Image(nsImage: icon).resizable().interpolation(.high)
            } else {
                Image(systemName: "waveform")
                    .font(.system(size: size * 0.5, weight: .medium))
                    .frame(width: size, height: size)
                    .background(.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: size * 0.3))
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// Resolve a helper to the application whose audio it carries. Cache misses as well as icons
/// so scrolling or animating the sidebar never repeats a workspace lookup.
@MainActor
private enum AppIconCache {
    static var cache: [String: NSImage?] = [:]

    static func icon(for app: SessionMeta.App) -> NSImage? {
        let bundle = switch SessionItem.friendlyName(app) {
        case "Safari": "com.apple.Safari"
        case "Google Chrome": "com.google.Chrome"
        default: app.bundleID
        }
        if let cached = cache[bundle] { return cached }
        let image = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle)
            .map { NSWorkspace.shared.icon(forFile: $0.path) }
        cache.updateValue(image, forKey: bundle)
        return image
    }
}

extension RecorderIcon {
    @MainActor var glyph: Image {
        Image(nsImage: image).renderingMode(.original)
    }
}
