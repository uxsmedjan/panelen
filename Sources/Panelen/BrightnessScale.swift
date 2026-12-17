import Foundation

/// The external display's brightness scale: a software-dimmed range below the display's own
/// minimum, then the display's hardware range.
///
/// Levels run from 0 to `top` and may fall between whole numbers, so dimming can move smoothly.
/// The lowest `dimSteps` levels keep the hardware at 0 and dim the picture through the gamma table,
/// from `floor` at level 0 up to full signal. The factor rises geometrically, so each level changes
/// the light by the same ratio and the dimming looks even. The levels above map one to one onto
/// the hardware's brightness levels, rounded to the nearest. Many displays stay much brighter at
/// hardware 0 than a MacBook at its lowest setting, and the dimmed range closes that gap.
struct BrightnessScale: Equatable {
    /// The part of the scale below the display's own minimum.
    static let dimFraction = 0.2
    /// The gamma factor at level 0. It scales the signal, so the light falls to roughly
    /// a tenth of the display's own minimum, and the picture stays readable.
    static let floor = 0.35

    let maxHardware: Int

    let supportsDimming: Bool

    init(maxHardware: Int, supportsDimming: Bool = true) {
        self.supportsDimming = supportsDimming
        self.maxHardware = max(maxHardware, 1)
    }

    var dimSteps: Int {
        guard supportsDimming else { return 0 }
        return max(Int((Double(maxHardware) * Self.dimFraction / (1 - Self.dimFraction)).rounded()), 1)
    }

    var top: Int { maxHardware + dimSteps }

    func hardware(at level: Double) -> Int {
        min(max(Int((level - Double(dimSteps)).rounded()), 0), maxHardware)
    }

    func gamma(at level: Double) -> Double {
        guard level < Double(dimSteps) else { return 1 }
        return pow(Self.floor, 1 - max(level, 0) / Double(dimSteps))
    }

    /// The level that a hardware level and a gamma factor show. Above hardware 0 the gamma
    /// factor plays no part, since the scale dims only at hardware 0.
    func level(hardware: Int, gamma: Double) -> Double {
        if hardware > 0 { return Double(min(hardware, maxHardware) + dimSteps) }
        let gamma = min(max(gamma, Self.floor), 1)
        return (1 - log(gamma) / log(Self.floor)) * Double(dimSteps)
    }

    func level(fraction: Double) -> Double {
        min(max(fraction, 0), 1) * Double(top)
    }

    func fraction(at level: Double) -> Double {
        level / Double(top)
    }

    /// Converts a fraction of the hardware range, as curves stored before the dimmed range,
    /// into a fraction of this scale that shows the same hardware level.
    func fraction(fromHardwareFraction value: Double) -> Double {
        let hardware = (min(max(value, 0), 1) * Double(maxHardware)).rounded()
        return fraction(at: Double(dimSteps) + hardware)
    }
}
