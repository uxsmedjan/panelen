import Foundation

/// Maps the built-in panel's brightness (0...1) to the external display's brightness (0...1).
///
/// The default is a power curve: the built-in slider is perceptual, while the external display's
/// scale is closer to linear light. The exponent is an estimate, not a measurement.
/// Each manual adjustment while following stores a point: the wanted external brightness at that
/// built-in level. Every point is reproduced exactly at its own level. Between points the curve runs
/// straight from point to point. Below the first point it follows the default curve's shape down to
/// level 0, so the low range never flattens to black, as an additive offset would. Above the last
/// point it follows the default curve's shape too: up to full brightness at level 1 when the point
/// is brighter than the default, or in proportion when it is dimmer.
struct BrightnessCurve: Equatable {
    static let exponent = 1.6

    private(set) var points: [Double: Double] = [:]

    init() {}

    init(storage: [String: Double]) {
        for (key, value) in storage {
            if let level = Double(key) { points[level] = value }
        }
    }

    var storage: [String: Double] {
        Dictionary(uniqueKeysWithValues: points.map { (String($0.key), $0.value) })
    }

    var isEmpty: Bool { points.isEmpty }

    func value(at level: Double) -> Double {
        let level = level.clamped01
        let sorted = points.sorted { $0.key < $1.key }
        guard let first = sorted.first, let last = sorted.last else { return Self.base(level) }
        if level <= first.key { return Self.below(first, at: level) }
        if level >= last.key { return Self.above(last, at: level) }
        let upper = sorted.firstIndex { $0.key >= level }!
        let lower = sorted[upper - 1]
        let fraction = (level - lower.key) / (sorted[upper].key - lower.key)
        return lower.value + fraction * (sorted[upper].value - lower.value)
    }

    /// Records that `value` is the wanted external brightness at built-in `level`.
    /// A new point replaces any point closer than 0.05.
    mutating func learn(level: Double, value: Double) {
        let level = level.clamped01
        points = points.filter { abs($0.key - level) >= 0.05 }
        points[level] = value.clamped01
    }

    private static func base(_ level: Double) -> Double {
        pow(level, exponent)
    }

    /// From level 0 up to the point, scaled so it ends at the point's value.
    /// A point at level 0 holds its value there, since the default curve is 0 at that level.
    private static func below(_ point: (key: Double, value: Double), at level: Double) -> Double {
        let start = base(point.key)
        guard start > 0 else { return point.value }
        return point.value * base(level) / start
    }

    /// From the point up to level 1. A point brighter than the default rises with the default curve
    /// to full brightness; a dimmer point keeps its proportion to the default, staying below 1.
    private static func above(_ point: (key: Double, value: Double), at level: Double) -> Double {
        let start = base(point.key)
        guard point.key < 1 else { return point.value }
        if point.value >= start {
            return point.value + (1 - point.value) * (base(level) - start) / (1 - start)
        }
        return point.value * base(level) / start
    }
}

private extension Double {
    var clamped01: Double { min(max(self, 0), 1) }
}
