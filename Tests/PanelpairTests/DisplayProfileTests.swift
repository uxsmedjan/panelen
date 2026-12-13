import Foundation
import Testing
@testable import Panelpair

@Suite @MainActor struct DisplayProfileTests {
    @Test func previousSettingsStayWithOneConfirmedDisplay() throws {
        let suite = "PanelpairTests." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(15, forKey: "thisInput")
        defaults.set(true, forKey: "discovery")
        defaults.set(["0.5": 0.6], forKey: "curve")
        let store = ProfileStore(defaults: defaults)
        let home = PanelKey(vendor: 1, model: 20, serial: 51)
        let left = PanelKey(vendor: 2, model: 22, serial: 52)
        let right = PanelKey(vendor: 2, model: 22, serial: 53)
        #expect(store.load(left) == nil)
        #expect(store.importLegacy(for: home)?.input == 15)
        #expect(store.importLegacy(for: left) == nil)
        store.save(DisplayProfile(mode: .brightnessOnly, follow: true, points: ["0.5": 0.4]), for: left)
        store.save(DisplayProfile(mode: .brightnessOnly, follow: true), for: right)
        #expect(store.load(right)?.points.isEmpty == true)
        #expect(store.load(left)?.points["0.5"] == 0.4)
        #expect(store.load(home)?.points["0.5"] == 0.6)
        #expect(store.load(home)?.discovery == true)
        #expect(store.load(right)?.discovery == false)
        #expect(defaults.integer(forKey: "thisInput") == 15)
    }
}
