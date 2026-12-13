import Testing
@testable import Panelpair

@Suite struct DisplayIdentityTests {
    let a = PanelKey(vendor: 1, model: 27, serial: 101)
    let b = PanelKey(vendor: 1, model: 27, serial: 102)

    @Test func matchPhysicalPanelOnlyWhenUnambiguous() {
        #expect(PanelKey.match(a, routes: [b, a], screens: [a, b]) == 0)
        #expect(PanelKey.match(b, routes: [b, a], screens: [a, b]) == 1)
        #expect(PanelKey.match(b, routes: [a, b], screens: [b, a]) == 0)
        #expect(PanelKey.match(a, routes: [a, b], screens: [a, a]) == nil)
        #expect(PanelKey.match(a, routes: [a, a], screens: [a, b]) == nil)
        #expect(PanelKey.match(nil, routes: [nil], screens: [a]) == nil)
        let zero = PanelKey(vendor: 1, model: 27, serial: 0)
        #expect(PanelKey.match(zero, routes: [zero], screens: [zero]) == nil)
        #expect(a.digest != b.digest)
    }
}

extension DisplayIdentityTests {
    @Test func validateBaseBlockAndSerialByteOrder() {
        var block = [UInt8](repeating: 0, count: 128)
        block.replaceSubrange(0..<16, with: [0,255,255,255,255,255,255,0, 0x11,0x22, 0x44,0x33, 1,2,3,4])
        block[127] = 0 &- block.prefix(127).reduce(UInt8(0), &+)
        #expect(MonitorEDID(block)?.key == PanelKey(vendor: 0x1122, model: 0x3344, serial: 0x04030201))
        block[18] = 1
        #expect(MonitorEDID(block) == nil)
        #expect(MonitorEDID([]) == nil)
    }
}
