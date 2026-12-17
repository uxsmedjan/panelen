import Foundation
import Testing
@testable import Panelen

/// Learned points, as (built-in level, external value) pairs.
struct Points: Sendable, CustomTestStringConvertible {
    let pairs: [(level: Double, value: Double)]

    init(_ pairs: (Double, Double)...) {
        self.pairs = pairs.map { (level: $0.0, value: $0.1) }
    }

    var curve: BrightnessCurve {
        var curve = BrightnessCurve()
        for pair in pairs { curve.learn(level: pair.level, value: pair.value) }
        return curve
    }

    var testDescription: String {
        pairs.map { "(\($0.level), \($0.value))" }.joined(separator: " ")
    }
}

private let cases: [Points] = [
    Points((0.1, 0.8)),
    Points((0.05, 0.1)),
    Points((0, 0.6)),
    Points((0, 0)),
    Points((1, 0.3)),
    Points((1, 1)),
    Points((0.5, 0.5)),
    Points((0.75, 0.74)),
    Points((0.3, 0.02)),
    Points((0.1, 0.8), (0.9, 0.95)),
    Points((0.05, 0.1), (0.5, 0.4), (0.9, 0.7)),
    Points((0, 0.6), (1, 0.3)),
    Points((0.2, 0.5), (0.6, 0.55)),
    Points((0.02, 0.9)),
]

private let levels = (0...200).map { Double($0) / 200 }

@Suite struct BrightnessCurveTests {
    @Test(arguments: cases)
    func reproducesEveryLearnedPoint(points: Points) {
        let curve = points.curve
        for pair in points.pairs {
            #expect(abs(curve.value(at: pair.level) - pair.value) < 1e-9, "at level \(pair.level)")
        }
    }

    @Test(arguments: cases)
    func staysFiniteAndInRange(points: Points) {
        let curve = points.curve
        for level in levels {
            let value = curve.value(at: level)
            #expect(value.isFinite && value >= 0 && value <= 1, "at level \(level): \(value)")
        }
    }

    @Test(arguments: cases.filter { points in
        let values = points.pairs.sorted { $0.level < $1.level }.map(\.value)
        return zip(values, values.dropFirst()).allSatisfy { $0 <= $1 }
    })
    func risesWhenLearnedValuesRise(points: Points) {
        let values = levels.map(points.curve.value(at:))
        for (level, pair) in zip(levels.dropFirst(), zip(values, values.dropFirst())) {
            #expect(pair.0 <= pair.1 + 1e-12, "falls at level \(level)")
        }
    }

    @Test func defaultCurveIsPowerCurve() {
        let curve = BrightnessCurve()
        #expect(curve.value(at: 0) == 0)
        #expect(curve.value(at: 1) == 1)
        #expect(abs(curve.value(at: 0.5) - pow(0.5, 1.6)) < 1e-12)
    }

    @Test func dimmerPointKeepsLowRangeVisible() {
        #expect(Points((0.75, 0.4)).curve.value(at: 0.3) > 0.05)
    }

    @Test func brighterPointLiftsLowerLevels() {
        #expect(Points((0.5, 0.5)).curve.value(at: 0.2) > BrightnessCurve().value(at: 0.2))
    }

    @Test func nearbyPointReplacesOldOne() {
        var curve = Points((0.5, 0.5)).curve
        curve.learn(level: 0.52, value: 0.4)
        #expect(curve.points.count == 1)
        #expect(abs(curve.value(at: 0.52) - 0.4) < 1e-9)
    }

    @Test func storageRoundTrips() {
        let curve = Points((0.1, 0.8), (0.9, 0.95)).curve
        #expect(BrightnessCurve(storage: curve.storage) == curve)
    }
}
