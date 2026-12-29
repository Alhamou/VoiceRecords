import Testing
@testable import RecorderCore

@Test func waveformCoordinatesAndPanning() {
    var window = WaveformWindow(duration: 7_200)
    window.show(length: 2, centeredAt: 6_001)
    #expect(window.start == 6_000 && window.end == 6_002)
    #expect(window.time(at: 0.75) == 6_001.5)
    #expect(window.fraction(at: 6_001.5) == 0.75)
    #expect(window.fraction(at: 5_999) < 0 && window.fraction(at: 6_003) > 1)
    #expect(window.time(at: -1) == window.start && window.time(at: 2) == window.end)
    window.move(to: 7_300)
    #expect(window.start == 7_198 && window.end == 7_200)
    window.move(to: -1)
    #expect(window.start == 0)
    window.show(length: 9_000, centeredAt: 500)
    #expect(!window.isZoomed && window.zoom == 1)
}

@Test func horizontalScrollUsesVisibleIntervalAndStopsAtRecordingEdges() {
    var window = WaveformWindow(duration: 100)
    window.pan(by: 1)
    #expect(window.start == 0)
    window.zoom(by: 4, at: 0.5)
    window.pan(by: 0.5)
    #expect(window.start == 50 && window.end == 75)
    window.pan(by: -1)
    #expect(window.start == 25 && window.end == 50)
    window.pan(by: -10)
    #expect(window.start == 0 && window.zoom == 4)
    window.pan(by: 10)
    window.pan(by: .nan)
    #expect(window.start == 75 && window.end == 100)
}

@Test func zoomFitsBothSelectionHandles() {
    var window = WaveformWindow(duration: 185)
    for selection in [0.0..<5, 123.45..<123.48, 181..<185] {
        window.fit(selection)
        #expect(window.start <= selection.lowerBound && window.end >= selection.upperBound)
        #expect(window.length >= 0.25)
    }
    window.fit(8..<8.01)
    #expect(!window.canZoomIn && window.length == 0.25)
    var short = WaveformWindow(duration: 0.15)
    short.fit(0..<0.05)
    #expect(!short.isZoomed && !short.canZoomIn)
}

@Test func pointerZoomKeepsTimeUnderCursor() {
    for fraction in [0.0, 0.12, 0.5, 0.75, 1.0] {
        var window = WaveformWindow(duration: 7_200)
        let anchor = window.time(at: fraction)
        for factor in [2.0, 1.12, 0.97, 5_000, 4, 0.2, 0.9] {
            window.zoom(by: factor, at: fraction)
            #expect(abs(window.time(at: fraction) - anchor) < 1e-8)
            #expect(window.start >= 0 && window.end <= window.duration && window.length >= 0.25)
        }
        window.zoom(by: 0.00001, at: fraction)
        #expect(window == WaveformWindow(duration: 7_200))
    }
}

@Test func pointerZoomClampsAtEdgesAndIgnoresInvalidEvents() {
    var window = WaveformWindow(duration: 100)
    window.show(length: 20, centeredAt: 12)
    window.zoom(by: 0.5, at: 1)
    #expect(window.start == 0 && window.end == 40)
    window.move(to: 60)
    window.zoom(by: 0.5, at: 0)
    #expect(window.start == 20 && window.end == 100)
    let before = window
    for invalid in [0, -1, Double.nan, Double.infinity] {
        window.zoom(by: invalid, at: 0.5)
    }
    window.zoom(by: 2, at: .nan)
    #expect(window == before)
    var clip = WaveformWindow(duration: 0.1)
    clip.zoom(by: 100, at: 0.9)
    #expect(!clip.isZoomed)
}
