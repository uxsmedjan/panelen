import CoreGraphics

/// Dims the external display below its own minimum by scaling its gamma table.
///
/// The gamma table belongs to this Mac's signal, so dimming never reaches the other Mac.
/// macOS restores the table when the app quits, and it resets the table after sleep and display
/// changes, so the controller calls `reapply()` after those. The dimmer scales the table that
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

    func set(_ factor: Double) {
        let factor = min(max(factor, BrightnessScale.floor), 1)
        guard factor != self.factor else { return }
        self.factor = factor
        apply()
    }

    /// Applies the wanted factor again, for example after macOS reset the table.
    func reapply() {
        cachedDisplay = nil
        apply()
    }

    private func apply() {
        guard let target = displayTarget() else { return }
        guard current.read(from: target.id, capacity: target.capacity) else {
            cachedDisplay = nil
            return
        }
        // A table that differs from the one the dimmer set is new: macOS reset it, or the display changed.
        if baseline.count == 0 || baseline.display != target.id || applied.count == 0 || !applied.matches(current) {
            swap(&baseline, &current)
        }
        // Install even a change within the tolerance of `matches`, or a glide would stop short of 1.
        wanted.scale(from: baseline, by: factor)
        if wanted.install() {
            swap(&applied, &wanted)
        } else {
            cachedDisplay = nil
        }
    }

    /// Returns the active external display and its table capacity, reusing a recent lookup
    /// for 250 ms so glide frames do not query CoreGraphics 60 times a second.
    private func displayTarget() -> (id: CGDirectDisplayID, capacity: UInt32)? {
        let now = ContinuousClock.now
        if let cached = cachedDisplay, now < cached.until {
            return (cached.id, cached.capacity)
        }
        guard let id = externalDisplay() else {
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
