import AppKit
import RecorderCore

/// Original 24-point artwork shared by the status item, the library and Settings previews.
/// Draw directly in color. A template image would let AppKit replace the red recording state.
enum RecorderIcon: Hashable, Sendable {
    case status(RecorderCore.Settings.MenuBarIcon, RecorderStatus.State)
    case record, stop, pause, resume, mic, speaker, warning, library, settings, sidebar
    case star(Bool), folder, export, info, trash, scissors, cancel, storage, excludedApps

    @MainActor private static var images: [RecorderIcon: NSImage] = [:]

    @MainActor var image: NSImage {
        if let hit = Self.images[self] { return hit }
        let side: CGFloat = if case .status = self { 20 } else { 18 }
        let image = NSImage(size: NSSize(width: side, height: side), flipped: true) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.saveGState()
            context.scaleBy(x: rect.width / 24, y: rect.height / 24)
            Ink(ctx: context).draw(self)
            context.restoreGState()
            return true
        }
        image.isTemplate = false
        Self.images[self] = image
        return image
    }

    static func title(_ state: RecorderStatus.State) -> String {
        switch state {
        case .idle: "Idle"
        case .recording: "Recording"
        case .paused: "Paused"
        case .error: "Recording error"
        }
    }
}

private struct Ink {
    let ctx: CGContext
    private let blue = 0x168AFF, coral = 0xFF343F, gold = 0xFFAC18, white = 0xFFFFFF
    private let violet = 0x8D76FF, mint = 0x10B6A3

    private func color(_ value: Int, alpha: CGFloat = 1) -> CGColor {
        CGColor(red: CGFloat(value >> 16) / 255, green: CGFloat(value >> 8 & 255) / 255,
                blue: CGFloat(value & 255) / 255, alpha: alpha)
    }

    private func box(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ radius: CGFloat) -> CGPath {
        CGPath(roundedRect: CGRect(x: x, y: y, width: w, height: h),
               cornerWidth: radius, cornerHeight: radius, transform: nil)
    }

    private func dot(_ x: CGFloat, _ y: CGFloat, _ radius: CGFloat) -> CGPath {
        CGPath(ellipseIn: CGRect(x: x - radius, y: y - radius, width: 2 * radius, height: 2 * radius), transform: nil)
    }

    private func line(_ points: [(CGFloat, CGFloat)], close: Bool = false) -> CGPath {
        let path = CGMutablePath()
        path.addLines(between: points.map { CGPoint(x: $0.0, y: $0.1) })
        if close { path.closeSubpath() }
        return path
    }

    private func stroke(_ path: CGPath, _ tint: Int, _ width: CGFloat = 2.2) {
        ctx.setStrokeColor(color(tint))
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.setLineWidth(width)
        ctx.addPath(path)
        ctx.strokePath()
    }

    private func fill(_ path: CGPath, _ tint: Int, alpha: CGFloat = 1) {
        ctx.setFillColor(color(tint, alpha: alpha))
        ctx.addPath(path)
        ctx.fillPath()
    }

    private func gloss(_ path: CGPath, _ top: Int, _ bottom: Int) {
        let bounds = path.boundingBox
        let stops = [color(top), color(bottom)] as CFArray
        guard let blend = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: stops, locations: nil)
        else { fill(path, bottom); return }
        ctx.saveGState()
        ctx.addPath(path)
        ctx.clip()
        ctx.drawLinearGradient(blend, start: bounds.origin, end: CGPoint(x: bounds.midX, y: bounds.maxY),
                               options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        ctx.restoreGState()
    }

    // Five capsules, with the detached beat on the fourth, also appear on the Dock icon.
    private func signal(_ tint: Int) {
        for (i, height) in [5, 10, 15, 9, 5].enumerated() {
            let x = 3.35 + CGFloat(i) * 3.8
            let h = CGFloat(height)
            fill(box(x, 12 - h / 2, 2.3, h, 1.15), tint)
            if i == 3 { fill(dot(x + 1.15, 5.2, 1.1), tint) }
        }
    }

    private func microphone(_ tint: Int, state: RecorderStatus.State = .idle) {
        let cradle = CGMutablePath()
        cradle.move(to: CGPoint(x: 3.4, y: 10.4))
        cradle.addCurve(to: CGPoint(x: 20.6, y: 10.4), control1: CGPoint(x: 3.4, y: 21.7),
                         control2: CGPoint(x: 20.6, y: 21.7))
        stroke(cradle, tint, 2.6)
        stroke(line([(12, 19), (12, 22)]), tint, 2.5)
        stroke(line([(8.8, 22), (15.2, 22)]), tint, 2.6)
        fill(box(6.45, 0.6, 11.1, 15.2, 5.55), tint)
        if state == .paused {
            pause(at: 8.2, width: 2, height: 6)
        } else if state == .recording {
            fill(dot(12, 8, 2.5), white)
        } else {
            for (x, h) in [(9.4, 3.0), (12.0, 7.0), (14.6, 4.6)] {
                fill(box(x - 0.8, 8.2 - h / 2, 1.6, h, 0.8), white)
            }
        }
    }

    private func pause(at y: CGFloat = 12, width: CGFloat = 3.3, height: CGFloat = 10) {
        for x in [12 - width, 12 + width] { fill(box(x - width / 2, y - height / 2, width, height, width / 2), white) }
    }

    private func status(_ style: RecorderCore.Settings.MenuBarIcon, _ state: RecorderStatus.State) {
        if state == .error { draw(.warning); return }
        let (top, bottom) = switch state {
        case .recording: (0xFF5147, 0xF00024)
        case .paused: (0xFFBC24, 0xF47B00)
        default: (0x24BCFF, 0x2259EE)
        }
        // A thin neutral keyline keeps the silhouettes legible over both bright and dark wallpaper.
        ctx.setShadow(offset: .zero, blur: 1.4, color: color(0x101828, alpha: 0.48))
        switch style {
        case .signal:
            gloss(box(0.8, 1, 22.4, 22, 6.4), top, bottom)
            ctx.setShadow(offset: .zero, blur: 0, color: nil)
            if state == .paused { pause() } else { signal(white) }
        case .microphone:
            microphone(state == .idle ? blue : state == .paused ? 0xFF9900 : 0xFF2334, state: state)
        case .disc:
            gloss(dot(12, 12, 11.1), top, bottom)
            ctx.setShadow(offset: .zero, blur: 0, color: nil)
            if state == .paused {
                pause()
            } else {
                stroke(dot(12, 12, 7.1), white, 1.8)
                fill(dot(12, 12, state == .idle ? 1.9 : 4.3), white)
                if state == .idle { fill(dot(17, 7, 2.1), white) }
            }
        }
    }

    func draw(_ icon: RecorderIcon) {
        switch icon {
        case let .status(style, state): status(style, state)
        case .mic: microphone(0xF99624)
        case .speaker:
            let speaker = line([(3, 9), (7, 9), (12, 5), (12, 19), (7, 15), (3, 15)], close: true)
            stroke(speaker, blue)
            fill(speaker, blue)
            for (x, dy) in [(16.0, 3.0), (19.0, 6.0)] {
                let arc = CGMutablePath()
                arc.move(to: .init(x: x, y: 12 - dy))
                arc.addQuadCurve(to: .init(x: x, y: 12 + dy), control: .init(x: x + 3.8, y: 12))
                stroke(arc, blue)
            }
        case .record:
            stroke(dot(12, 12, 9.7), coral)
            gloss(dot(12, 12, 6.6), 0xFF5E54, 0xF00735)
        case .stop:
            gloss(box(2, 2, 20, 20, 6), 0xFF5E54, 0xF00735)
            fill(box(7.7, 7.7, 8.6, 8.6, 2), white)
        case .resume:
            gloss(dot(12, 12, 10.5), 0x21D8BD, 0x02A972)
            let play = line([(10, 7.7), (16.4, 12), (10, 16.3)], close: true)
            stroke(play, white, 1.5)
            fill(play, white)
        case .pause:
            gloss(dot(12, 12, 10.5), 0xFFCB3C, 0xFF8212)
            pause()
        case .warning:
            fill(box(1, 1, 22, 22, 6.2), 0xEA571E)
            fill(box(10.6, 5, 2.8, 9.4, 1.4), white)
            fill(dot(12, 17.9, 1.55), white)
        case .library:
            gloss(box(2, 3, 20, 18, 4), 0x8B94FF, 0x5558EB)
            for i in 0..<3 {
                fill(box(5.5, 6.8 + CGFloat(i) * 4.1, [10, 13, 8][i], 2.1, 1.05), white)
            }
        case .settings:
            for (y, x) in [(5.2, 9.0), (12.0, 16.0), (18.8, 8.0)] {
                stroke(line([(3, y), (21, y)]), 0x8190A6, 2.3)
                fill(dot(x, y, 3.35), y == 12 ? violet : blue)
                fill(dot(x, y, 1.28), white)
            }
        case .storage:
            gloss(box(1, 4.1, 22, 15.8, 4.2), 0x79BFFF, 0x316BF0)
            fill(box(3, 12, 18, 5.8, 2.5), white)
            fill(dot(17.5, 14.9, 1.5), mint)
            stroke(line([(6.5, 14.9), (12.4, 14.9)]), blue, 1.7)
        case .excludedApps:
            fill(box(2.1, 2.1, 8.2, 8.2, 2.4), violet)
            fill(box(2.1, 13.7, 8.2, 8.2, 2.4), blue)
            fill(box(13.7, 2.1, 8.2, 8.2, 2.4), mint)
            fill(dot(17.8, 17.8, 5.3), coral)
            stroke(line([(15.3, 17.8), (20.3, 17.8)]), white, 1.9)
        case .sidebar:
            stroke(box(1.8, 3.7, 20.4, 16.6, 4), blue, 2.1)
            fill(box(4.4, 6.3, 4.8, 11.4, 1.7), blue)
            stroke(line([(12, 9), (18, 9)]), 0x60B8FF, 1.8)
            stroke(line([(12, 13), (16, 13)]), 0x60B8FF, 1.8)
        case let .star(active):
            let star = line([(12, 1.9), (15.1, 8), (22, 9.2), (17, 14.2), (18.2, 21.1),
                             (12, 18), (5.8, 21.1), (7, 14.2), (2, 9.2), (8.9, 8)], close: true)
            if active { gloss(star, 0xFFD04B, 0xFF8819) }
            stroke(star, gold, 2.1)
        case .folder:
            fill(box(1.4, 4, 10, 9, 2.6), blue)
            fill(box(1.4, 6, 21.2, 14.8, 3.1), blue)
            gloss(box(1.4, 8.5, 21.2, 12.3, 3.1), 0x73D8FF, 0x168AFF)
        case .export:
            stroke(line([(4, 13), (4, 20), (20, 20), (20, 13)]), mint, 2.5)
            stroke(line([(12, 15), (12, 3)]), mint, 2.6)
            stroke(line([(7.4, 7.5), (12, 2.9), (16.6, 7.5)]), mint, 2.6)
        case .info:
            stroke(dot(12, 12, 9.8), blue)
            fill(dot(12, 7.5, 1.5), blue)
            fill(box(10.7, 10.5, 2.6, 7, 1.3), blue)
        case .trash:
            stroke(line([(5.4, 7), (6.6, 21), (17.4, 21), (18.6, 7)]), coral)
            stroke(line([(3.2, 6), (20.8, 6)]), coral, 2.4)
            stroke(line([(9.4, 2.8), (14.6, 2.8)]), coral)
            for x: CGFloat in [10, 14] { stroke(line([(x, 10), (x, 17)]), coral, 1.7) }
        case .scissors:
            stroke(line([(8, 8.2), (21, 19)]), violet, 2.5)
            stroke(line([(8, 15.8), (21, 5)]), violet, 2.5)
            for y: CGFloat in [6.3, 17.7] { stroke(dot(5.5, y, 3.3), violet) }
            fill(dot(12.5, 12, 1.25), white)
        case .cancel:
            stroke(line([(5, 5), (19, 19)]), 0x8493A9, 2.8)
            stroke(line([(5, 19), (19, 5)]), 0x8493A9, 2.8)
        }
    }
}
