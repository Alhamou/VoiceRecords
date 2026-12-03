import Foundation

struct LevelMeter {
    let rms: Double
    let peak: Double
    init(_ samples: [Float]) {
        var sum = 0.0, maximum = 0.0
        for sample in samples {
            let value = Double(sample)
            sum += value * value
            maximum = max(maximum, abs(value))
        }
        rms = sum > 0 ? 10 * log10(sum / Double(samples.count)) : -.infinity
        peak = 20 * log10(maximum)
    }
}
