import CoreGraphics

/// Dims the external display below its own minimum by scaling its gamma table.
///
/// The gamma table belongs to this Mac's signal, so dimming never reaches the other Mac.
/// macOS restores the table when the app quits, and it resets the table after sleep and display
/// changes. Each new screen session captures a fresh baseline. The dimmer scales the table that
/// macOS set rather than replacing it, which keeps the display profile's calibration.
/// It works only with exactly one external display that is not mirrored, so it never dims
/// the wrong screen.
@MainActor
final class GammaDimmer {
    /// The wanted factor, from `BrightnessScale.floor` to 1.
    private(set) var factor = 1.0

    private var displayIDs: [CGDirectDisplayID] = []
    private var cachedDisplay: (id: CGDirectDisplayID, capacity: UInt32, until: ContinuousClock.Instant)?
    private var baseline = Table()
    private var applied = Table()
    private var current = Table()
    private var wanted = Table()

    private let expectedID: CGDirectDisplayID

    init(expectedID: CGDirectDisplayID) {
        self.expectedID = expectedID
    }

    var available: Bool { displayTarget() != nil }

    @discardableResult
    func set(_ requested: Double) -> Bool {
        let value = min(max(requested, BrightnessScale.floor), 1)
        if value == factor { return true }
        return apply(value)
    }

    /// If another screen just appeared, the single-display guard no longer holds.
    /// Restore only the exact table that this session installed on its original target.
    func restore() {
        cachedDisplay = nil
        guard factor != 1, applied.count > 0, baseline.display == expectedID,
              CGDisplayIsActive(expectedID) != 0, CGDisplayIsInMirrorSet(expectedID) == 0,
              current.read(from: expectedID, capacity: CGDisplayGammaTableCapacity(expectedID)),
              applied.matches(current), baseline.install() else { return }
        factor = 1
        applied.count = 0
    }

    private func apply(_ value: Double) -> Bool {
        guard let target = displayTarget() else { return false }
        guard current.read(from: target.id, capacity: target.capacity) else {
            cachedDisplay = nil
            return false
        }
        // A table that differs from the one the dimmer set is new: macOS reset it, or the display changed.
        if baseline.count == 0 || baseline.display != target.id || applied.count == 0 || !applied.matches(current) {
            swap(&baseline, &current)
        }
        // Install even a change within the tolerance of `matches`, or a glide would stop short of 1.
        wanted.scale(from: baseline, by: value)
        if wanted.install() {
            swap(&applied, &wanted)
            factor = value
            return true
        }
        cachedDisplay = nil
        return false
    }

    /// Returns the active external display and its table capacity, reusing a recent lookup
    /// for 250 ms so glide frames do not query CoreGraphics 60 times a second.
    private func displayTarget() -> (id: CGDirectDisplayID, capacity: UInt32)? {
        let now = ContinuousClock.now
        if let cached = cachedDisplay, now < cached.until {
            return (cached.id, cached.capacity)
        }
        guard let id = externalDisplay(), id == expectedID else {
            cachedDisplay = nil
            return nil
        }
        let capacity = CGDisplayGammaTableCapacity(id)
        guard capacity > 0 else {
            cachedDisplay = nil
            return nil
        }
        cachedDisplay = (id: id, capacity: capacity, until: now + .milliseconds(250))
        return (id, capacity)
    }

    /// The only active external display, or nil with none, several, or a mirrored display.
    private func externalDisplay() -> CGDirectDisplayID? {
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else { return nil }
        let needed = Int(count)
        if displayIDs.count < needed {
            displayIDs = [CGDirectDisplayID](repeating: 0, count: needed)
        }
        guard CGGetActiveDisplayList(count, &displayIDs, &count) == .success else { return nil }
        var found: CGDirectDisplayID?
        for i in 0..<Int(count) {
            let id = displayIDs[i]
            guard CGDisplayIsBuiltin(id) == 0 else { continue }
            if found != nil { return nil }
            found = id
        }
        guard let id = found, CGDisplayIsInMirrorSet(id) == 0 else { return nil }
        return id
    }

    private struct Table {
        var display: CGDirectDisplayID = 0
        var count = 0
        var red: [CGGammaValue] = []
        var green: [CGGammaValue] = []
        var blue: [CGGammaValue] = []

        mutating func read(from display: CGDirectDisplayID, capacity: UInt32) -> Bool {
            guard capacity > 0 else { return false }
            ensureCapacity(Int(capacity))
            var sampleCount: UInt32 = 0
            guard CGGetDisplayTransferByTable(display, capacity, &red, &green, &blue, &sampleCount) == .success,
                  sampleCount > 0, Int(sampleCount) <= red.count else { return false }
            self.display = display
            self.count = Int(sampleCount)
            return true
        }

        mutating func scale(from source: Table, by factor: Double) {
            ensureCapacity(source.count)
            display = source.display
            count = source.count
            let factor = CGGammaValue(factor)
            Self.scaleChannel(from: source.red, into: &red, count: count, by: factor)
            Self.scaleChannel(from: source.green, into: &green, count: count, by: factor)
            Self.scaleChannel(from: source.blue, into: &blue, count: count, by: factor)
        }

        /// Equal within the precision macOS keeps when it stores a table.
        func matches(_ other: Table) -> Bool {
            display == other.display && count == other.count
                && Self.channelsMatch(red, other.red, count: count)
                && Self.channelsMatch(green, other.green, count: count)
                && Self.channelsMatch(blue, other.blue, count: count)
        }

        func install() -> Bool {
            CGSetDisplayTransferByTable(display, UInt32(count), red, green, blue) == .success
        }

        private mutating func ensureCapacity(_ capacity: Int) {
            if red.count < capacity {
                red = [CGGammaValue](repeating: 0, count: capacity)
                green = [CGGammaValue](repeating: 0, count: capacity)
                blue = [CGGammaValue](repeating: 0, count: capacity)
            }
        }

        private static func scaleChannel(
            from source: [CGGammaValue], into destination: inout [CGGammaValue], count: Int, by factor: CGGammaValue
        ) {
            source.withUnsafeBufferPointer { src in
                destination.withUnsafeMutableBufferPointer { dst in
                    for i in 0..<count {
                        dst[i] = src[i] * factor
                    }
                }
            }
        }

        private static func channelsMatch(_ a: [CGGammaValue], _ b: [CGGammaValue], count: Int) -> Bool {
            a.withUnsafeBufferPointer { lhs in
                b.withUnsafeBufferPointer { rhs in
                    for i in 0..<count {
                        if !(abs(lhs[i] - rhs[i]) < 0.002) {
                            return false
                        }
                    }
                    return true
                }
            }
        }
    }
}
