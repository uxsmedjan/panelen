import Foundation
import Testing
@testable import Panelpair

@MainActor final class TestMonitor: DisplayIO {
    var input: Int?
    var brightness: Int
    var responds = true
    var inputReads = 0
    var brightnessWrites = [Int]()
    var inputWrites = [Int]()
    var duringRead: ((VCP) -> Void)?
    var dropInputWrite = false
    init(_ brightness: Int = 40, input: Int? = nil) {
        self.brightness = brightness
        self.input = input
    }

    func read(_ code: VCP) async -> (current: Int, max: Int)? {
        duringRead?(code)
        await Task.yield()
        guard responds else { return nil }
        if code == .input {
            inputReads += 1
            return input.map { ($0, 3) }
        }
        return (brightness, 100)
    }

    func write(_ code: VCP, _ value: Int) async -> Bool {
        guard responds else { return false }
        if code == .input {
            inputWrites.append(value)
            if !dropInputWrite { input = value }
        } else {
            brightnessWrites.append(value)
            brightness = value
        }
        return true
    }
}

@Suite @MainActor struct DisplaySessionTests {
    @Test func independentFollowWithoutInputSupport() async {
        let left = TestMonitor(40)
        let right = TestMonitor(35)
        let a = DisplaySession(io: left, profile: .init(mode: .brightnessOnly, follow: true))
        let b = DisplaySession(io: right, profile: .init(mode: .brightnessOnly, follow: true))
        a.refresh()
        b.refresh()
        await a.settle()
        await b.settle()
        a.sync(0.5)
        b.sync(0.5)
        await a.settle()
        await b.settle()
        #expect(left.brightness == 33)
        #expect(right.brightness == 33)
        #expect(left.inputReads + right.inputReads == 0)
        a.drag(to: 0.62)
        a.endDrag(at: 0.5)
        await a.settle()
        #expect(left.brightness == 62)
        #expect(right.brightness == 33)
        #expect(a.profile.points["0.5"] == 0.62)
        #expect(b.profile.points.isEmpty)
    }
}

extension DisplaySessionTests {
    @Test func pauseWhileCheckingInputCancelsAutomaticWrites() async {
        let d = TestMonitor(70, input: 16)
        let session = DisplaySession(io: d, profile: .init(mode: .shared, follow: true, input: 16))
        session.refresh()
        await session.settle()
        d.duringRead = { [weak session] code in
            if code == .input { session?.setFollow(false) }
        }
        session.sync(0.5)
        await session.settle()
        #expect(!session.profile.follow)
        #expect(d.brightnessWrites.isEmpty)
    }

    @Test func staleRefreshCannotReplaceNewConnection() async {
        let old = TestMonitor(88, input: 15)
        let fresh = TestMonitor(22, input: 16)
        var saves = 0
        let a = DisplaySession(io: old, profile: .init(mode: .shared)) { _ in saves += 1 }
        let b = DisplaySession(io: fresh, profile: .init(mode: .shared)) { _ in saves += 1 }
        old.duringRead = { [weak a] _ in a?.disconnect() }
        a.refresh()
        b.refresh()
        await a.settle()
        await b.settle()
        #expect(!a.ready && a.currentInput == nil)
        #expect(b.brightness == 0.22 && b.currentInput == 16)
        #expect(saves == 1)
    }

    @Test func sharedDisplayDoesNotWriteToTheOtherMac() async {
        for input: Int? in [15, nil] {
            let d = TestMonitor(44, input: input)
            let session = DisplaySession(io: d, profile: .init(mode: .shared, follow: true, input: 16))
            session.refresh()
            await session.settle()
            session.sync(0.25)
            await session.settle()
            #expect(d.brightnessWrites.isEmpty)
        }
    }

    @Test func missingMonitorDoesNotStopItsNeighbor() async {
        let a = TestMonitor()
        a.responds = false
        let b = TestMonitor(34)
        let left = DisplaySession(io: a, profile: .init(mode: .brightnessOnly, follow: true))
        let right = DisplaySession(io: b, profile: .init(mode: .brightnessOnly, follow: true))
        left.refresh()
        right.refresh()
        await left.settle()
        await right.settle()
        left.sync(0.55)
        right.sync(0.55)
        await right.settle()
        #expect(!left.ready && left.status != nil)
        #expect(right.ready && b.brightness == 38)
    }
}

extension DisplaySessionTests {
    @Test func unconfirmedSwitchKeepsLastReportedInputAndShowsFailure() async {
        let d = TestMonitor(input: 16)
        d.dropInputWrite = true
        let s = DisplaySession(io: d, profile: .init(mode: .shared, input: 15), switchDelay: .zero)
        s.show(15)
        await s.settle()
        #expect(d.inputWrites == [15, 15, 15])
        #expect(s.currentInput == 16)
        #expect(s.notice != nil)
        #expect(!s.switching)
    }
}

private struct TestConnection: PanelConnection {
    let key: PanelKey
    let screenID: UInt32
    let device: TestMonitor
    let name = "Identical QHD displays"
    let identity: String? = nil

    func read(_ code: VCP) async -> (current: Int, max: Int)? {
        await device.read(code)
    }
    func write(_ code: VCP, _ value: Int) async -> Bool {
        await device.write(code, value)
    }
}

extension DisplaySessionTests {
    @Test func swapCablesAndRestoreThePhysicalPanelsCurve() async throws {
        let suite = "PanelpairTests." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = ProfileStore(defaults: defaults)
        let controller = Controller(store: store, autostart: false)
        defer { controller.shutdown() }
        let first = TestConnection(key: PanelKey(vendor: 1, model: 27, serial: 47), screenID: 1, device: TestMonitor(33))
        let second = TestConnection(key: PanelKey(vendor: 1, model: 27, serial: 48), screenID: 2, device: TestMonitor(33))
        controller.bind(.init(panels: [first, second], screenCount: 2, serviceCount: 2))
        try #require(controller.sessions.count == 2)
        for panel in controller.sessions {
            await panel.settle()
            #expect(!panel.shared && !panel.profile.discovery)
            panel.setFollow(true)
        }
        let retired = controller.sessions[0]
        retired.drag(to: 0.62)
        retired.endDrag(at: 0.5)
        await retired.settle()
        let otherPort = TestConnection(key: first.key, screenID: 30, device: first.device)
        controller.bind(.init(panels: [second, otherPort], screenCount: 2, serviceCount: 2))
        for panel in controller.sessions { await panel.settle() }
        #expect(controller.sessions[1].profile.points["0.5"] == 0.62)
        #expect(controller.sessions[0].profile.points.isEmpty)
        #expect(!controller.canShare)
        retired.drag(to: 0.9)
        controller.synchronize(to: 0.5)
        for panel in controller.sessions { await panel.settle() }
        #expect(first.device.brightness == 62)
        #expect(second.device.brightness == 33)
        #expect(first.device.inputReads + second.device.inputReads == 0)
    }
}

extension DisplaySessionTests {
    @Test func pauseOneWhileTheOtherKeepsFollowing() async {
        let d1 = TestMonitor(34)
        let d2 = TestMonitor(34)
        let a = DisplaySession(io: d1, profile: .init(mode: .brightnessOnly, follow: true))
        let b = DisplaySession(io: d2, profile: .init(mode: .brightnessOnly, follow: true))
        a.refresh()
        b.refresh()
        await a.settle()
        await b.settle()
        a.setFollow(false)
        a.sync(0.55)
        b.sync(0.55)
        await b.settle()
        #expect(d1.brightness == 34 && d1.brightnessWrites.isEmpty)
        #expect(d2.brightness == 38)
        #expect(d2.inputReads == 0)
    }

    @Test func unknownPeerInputAndDedicatedSwitchCannotWrite() async {
        let a = TestMonitor()
        let b = TestMonitor()
        let shared = DisplaySession(io: a, profile: .init(mode: .shared))
        let direct = DisplaySession(io: b, profile: .init(mode: .brightnessOnly))
        shared.show(250)
        direct.show(16)
        await shared.settle()
        await direct.settle()
        #expect(a.inputWrites.isEmpty)
        #expect(b.inputWrites.isEmpty)
    }

    @Test func aManualDragCoalescesAndResetOnlyClearsThatProfile() async {
        let d = TestMonitor(39)
        let s = DisplaySession(io: d, profile: .init(mode: .brightnessOnly, follow: true))
        s.refresh()
        await s.settle()
        s.drag(to: 0.20)
        s.drag(to: 0.60)
        s.drag(to: 0.15)
        s.endDrag(at: 0.5)
        await s.settle()
        #expect(d.brightnessWrites == [15])
        #expect(s.profile.points == ["0.5": 0.15])
        s.resetCurve()
        #expect(s.profile.points.isEmpty)
    }

    @Test func inputCanSwitchBackAfterOtherMacOwnedDisplay() async {
        let d = TestMonitor(50, input: 16)
        let s = DisplaySession(io: d, profile: .init(mode: .shared, input: 15), switchDelay: .zero)
        s.refresh()
        await s.settle()
        #expect(s.currentInput == 16)
        s.show(15)
        await s.settle()
        #expect(s.currentInput == 15 && s.notice == nil)
        #expect(d.inputWrites == [15])
    }
}
