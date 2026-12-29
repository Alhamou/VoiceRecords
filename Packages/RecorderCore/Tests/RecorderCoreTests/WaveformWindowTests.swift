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
