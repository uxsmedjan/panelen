import Foundation
import Testing
@testable import Panelpair

@Suite struct BrightnessScaleTests {
    @Test func hardwareOnlyUsesWholeSlider() {
        let scale = BrightnessScale(maxHardware: 100, supportsDimming: false)
        for level in [0, 3, 10, 20, 50, 100] {
            let value = scale.level(fraction: Double(level) / 100)
            #expect(scale.hardware(at: value) == level)
            #expect(scale.gamma(at: value) == 1)
            #expect(scale.fraction(at: scale.level(hardware: level, gamma: 0.35)) == Double(level) / 100)
        }
    }

    @Test(arguments: [100, 50, 255, 1])
    func dimsOnlyAtHardwareZero(maxHardware: Int) {
        let scale = BrightnessScale(maxHardware: maxHardware)
        #expect(scale.top == maxHardware + scale.dimSteps)
        #expect(scale.hardware(at: 0) == 0 && scale.gamma(at: 0) == BrightnessScale.floor)
        #expect(scale.hardware(at: Double(scale.top)) == maxHardware && scale.gamma(at: Double(scale.top)) == 1)
        for level in stride(from: 0.0, through: Double(scale.top), by: 0.25) {
            #expect(scale.hardware(at: level) == 0 || scale.gamma(at: level) == 1, "at level \(level)")
        }
    }

    @Test(arguments: [100, 50, 255])
    func risesThroughBothRanges(maxHardware: Int) {
        let scale = BrightnessScale(maxHardware: maxHardware)
        for level in 0..<scale.top {
            let lower = (scale.hardware(at: Double(level)), scale.gamma(at: Double(level)))
            let upper = (scale.hardware(at: Double(level + 1)), scale.gamma(at: Double(level + 1)))
            #expect(upper.0 > lower.0 || upper.1 > lower.1, "at level \(level)")
        }
    }

    @Test(arguments: [100, 50, 255])
    func readsBackEveryLevel(maxHardware: Int) {
        let scale = BrightnessScale(maxHardware: maxHardware)
        for level in (0...scale.top).map(Double.init) + [0.3, 7.5, Double(scale.dimSteps) - 0.01] {
            let back = scale.level(hardware: scale.hardware(at: level), gamma: scale.gamma(at: level))
            #expect(abs(back - level) < 1e-9, "at level \(level)")
            #expect(abs(scale.level(fraction: scale.fraction(at: level)) - level) < 1e-9)
        }
    }

    @Test func hardwareAboveZeroIgnoresGamma() {
        let scale = BrightnessScale(maxHardware: 100)
        #expect(scale.level(hardware: 40, gamma: 0.5) == Double(40 + scale.dimSteps))
    }

    @Test func dimsAFifthOfTheScale() {
        let scale = BrightnessScale(maxHardware: 100)
        #expect(scale.dimSteps == 25)
        #expect(scale.fraction(at: Double(scale.dimSteps)) == BrightnessScale.dimFraction)
    }

    /// Each level in the dimmed range changes the light by the same ratio, taking light as
    /// the signal to the power 2.2.
    @Test func dimsEvenly() {
        let scale = BrightnessScale(maxHardware: 100)
        let ratios = (0..<scale.dimSteps).map {
            pow(scale.gamma(at: Double($0 + 1)) / scale.gamma(at: Double($0)), 2.2)
        }
        #expect(ratios.allSatisfy { abs($0 - ratios[0]) < 1e-9 })
    }

    /// A curve stored before the dimmed range keeps every point's hardware level, whatever the display's range.
    @Test(arguments: [50, 100, 255])
    func convertedCurveKeepsHardwareLevel(maxHardware: Int) {
        let scale = BrightnessScale(maxHardware: maxHardware)
        for step in 0...1000 {
            let value = Double(step) / 1000
            let level = scale.level(fraction: scale.fraction(fromHardwareFraction: value))
            #expect(scale.hardware(at: level) == Int((value * Double(maxHardware)).rounded()), "value \(value)")
            #expect(scale.gamma(at: level) == 1, "value \(value)")
        }
    }
}

@Suite struct GlideTests {
    @Test(arguments: [(0.0, 125.0), (125.0, 0.0), (30.0, 33.0), (10.0, 9.5)])
    func reachesTargetWithoutOvershoot(from start: Double, to target: Double) {
        var level = start
        var frames = 0
        while level != target, frames < 1000 {
            let next = Controller.glide(from: level, to: target, over: 0.016)
            #expect(abs(target - next) <= abs(target - level), "moves away at frame \(frames)")
            #expect((next - level) * (target - start) >= 0, "turns back at frame \(frames)")
            level = next
            frames += 1
        }
        #expect(level == target)
        // About three seconds for the whole range, under one for a few levels.
        #expect(Double(frames) * 0.016 < (abs(target - start) > 10 ? 3.2 : 1))
    }

    @Test func capsLargeSteps() {
        let step = Controller.glide(from: 0, to: 125, over: 0.1)
        #expect(step <= 6.0 + 1e-9)
        #expect(step > 5.9)
    }

    @Test func smallStepIsProportional() {
        let next = Controller.glide(from: 10, to: 11, over: 0.15)
        #expect(abs(next - (10 + (1 - exp(-1.0)))) < 1e-9)
    }
}
