import AppKit
import SystemConfiguration

enum InputSource: Int, CaseIterable, Identifiable {
    case displayPort = 15
    case usbC = 16
    case hdmi1 = 17
    case hdmi2 = 18

    var id: Int { rawValue }

    var label: String {
        switch self {
        case .displayPort: "DisplayPort"
        case .usbC: "USB-C"
        case .hdmi1: "HDMI 1"
        case .hdmi2: "HDMI 2"
        }
    }
}

/// One owner of macOS notifications and one built-in sample shared by all sessions.
@MainActor
final class Controller {
    private(set) var sessions: [DisplaySession] = []
    private(set) var incomplete = false
    private(set) var searching = false
    var onChange: () -> Void = {}
    let thisName = SCDynamicStoreCopyComputerName(nil, nil) as String? ?? String(localized: "This Mac")
    private let store: ProfileStore
    private var discovery: PeerDiscovery?
    private var observers: [NSObjectProtocol] = []
    private var scan: Task<Void, Never>?
    private var loop: Task<Void, Never>?
    private var nap: Task<Void, Never>?
    private var napActivity: NSObjectProtocol?
    private var hasNotifications = false
    private var lastBuiltIn: Double?
    private var fastPollingUntil = ContinuousClock.now
    private var nextRetry = ContinuousClock.now
    private var lastLayout: [CGDirectDisplayID] = []
    private var retryCount = 0

    var canImport: Bool { sessions.count == 1 && !incomplete && store.legacyAvailable }
    var canShare: Bool { sessions.count == 1 && !incomplete && sessions.first?.shared == true }
    private var following: Bool { sessions.contains { $0.profile.follow && $0.ready && !$0.needsInputChoice } }

    init(store: ProfileStore = ProfileStore(defaults: .standard), autostart: Bool = true) {
        self.store = store
        guard autostart else { return }
        observeSystemEvents()
        discover()
        loop = Task { [weak self] in
            while !Task.isCancelled {
                let wait = self?.tick() ?? .seconds(60)
                let nap = Task { try? await Task.sleep(for: wait, tolerance: wait / 10); return () }
                self?.nap = nap
                await nap.value
                self?.nap = nil
                // Coalesce bursts from DisplayServices without delaying DDC on unrelated panels.
                try? await Task.sleep(for: .milliseconds(33))
            }
        }
    }

    private func wake() { nap?.cancel() }

    private func observeSystemEvents() {
        let workspace = NSWorkspace.shared.notificationCenter
        let changed: @Sendable (Notification) -> Void = { [weak self] _ in
            Task { @MainActor in self?.discover(after: .milliseconds(750)) }
        }
        let sleep: @Sendable (Notification) -> Void = { [weak self] _ in
            Task { @MainActor in self?.suspend() }
        }
        observers = [
            workspace.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main, using: changed),
            workspace.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main, using: changed),
            workspace.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main, using: sleep),
            NotificationCenter.default.addObserver(
                forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main, using: changed
            ),
        ]
    }

    private func retireSessions() {
        discovery?.stop()
        discovery = nil
        sessions.forEach { $0.disconnect() }
        sessions = []
        lastLayout = []
        updateAppNap(false)
    }

    private func suspend() {
        scan?.cancel()
        scan = nil
        retireSessions()
        nextRetry = .now + .seconds(60)
        searching = false
        incomplete = false
        onChange()
        wake()
    }

    func shutdown() {
        loop?.cancel()
        nap?.cancel()
        suspend()
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
    }

    /// Retire old handles immediately. Only the newest topology may publish a result.
    private func discover(after delay: Duration = .zero, retry: Bool = false) {
        scan?.cancel()
        if !retry {
            retireSessions()
            retryCount = 0
            searching = true
            onChange()
            hasNotifications = BuiltInDisplay.observeChanges { [weak self] in self?.wake() }
        }
        scan = Task { [weak self] in
            if delay > .zero { try? await Task.sleep(for: delay) }
            guard !Task.isCancelled else { return }
            let inventory = await DDCDisplay.scan()
            guard !Task.isCancelled, let self else { return }
            self.scan = nil
            self.bind(inventory, retry: retry)
        }
    }

    func bind(_ inventory: DisplayInventory, retry: Bool = false) {
        let ids = inventory.panels.map(\.screenID)
        searching = false
        nextRetry = .now + .seconds(5)
        let previous = sessions
        let sameLayout = retry && previous.count == ids.count && lastLayout == ids && incomplete == inventory.incomplete &&
            zip(previous, inventory.panels).allSatisfy { $0.key == $1.key }
        if sameLayout {
            if sessions.allSatisfy(\.ready) {
                onChange()
                return
            }
            if retryCount < 2 {
                retryCount += 1
                sessions.filter { !$0.ready }.forEach { $0.refresh() }
                return
            }
        }
        if !sameLayout { retireSessions() }
        retryCount = 0
        incomplete = inventory.incomplete
        lastLayout = ids
        let solo = ids.count == 1 && !incomplete
        sessions = inventory.panels.enumerated().map { index, panel in
            let key = panel.key
            if sameLayout, previous[index].ready { return previous[index] }
            let profile = store.load(key) ?? DisplayProfile(mode: solo ? .shared : .brightnessOnly)
            let session = DisplaySession(
                io: panel, profile: profile, name: panel.name, key: key, peerIdentity: panel.identity,
                dimmer: solo && profile.mode == .shared ? GammaDimmer(expectedID: panel.screenID) : nil
            ) { [store] profile in store.save(profile, for: key) }
            session.onChange = { [weak self] in self?.stateChanged() }
            return session
        }
        if sameLayout {
            for (old, new) in zip(previous, sessions) where old !== new { old.disconnect() }
        }
        sessions.filter { !$0.ready }.forEach { $0.refresh() }
        stateChanged()
    }

    func refresh() {
        if scan == nil && (sessions.isEmpty || incomplete) { discover(retry: true) }
        sessions.forEach { $0.refresh() }
    }

    func setMode(_ mode: DisplayProfile.Mode, for session: DisplaySession) {
        guard let key = session.key, sessions.contains(where: { $0 === session }) else { return }
        var profile = session.profile
        guard profile.mode != mode else { return }
        profile.mode = mode
        profile.follow = false
        store.save(profile, for: key)
        discover()
    }

    func importPreviousSettings() {
        guard canImport, let key = sessions.first?.key, store.importLegacy(for: key) != nil else { return }
        discover()
    }

    func endDrags() {
        let level = BuiltInDisplay.brightness()
        sessions.forEach { $0.endDrag(at: level) }
    }

    private func stateChanged() {
        updateDiscovery()
        onChange()
        wake()
    }

    /// Bonjour belongs to the single shared desk only. Never announce the office displays.
    private func updateDiscovery() {
        guard canShare, let session = sessions.first, session.ready, session.profile.discovery,
              let id = session.peerIdentity, let input = session.profile.input,
              InputSource(rawValue: input) != nil else {
            discovery?.stop()
            discovery = nil
            sessions.forEach { $0.setPeer(nil) }
            return
        }
        if discovery == nil {
            let uid = store.defaults.string(forKey: "instanceID") ?? UUID().uuidString
            store.defaults.set(uid, forKey: "instanceID")
            let service = PeerDiscovery(instanceID: uid)
            service.onChange = { [weak session] peers in
                let matches = peers.filter { $0.display == id && InputSource(rawValue: $0.input) != nil }
                session?.setPeer(matches.count == 1 ? matches.first : nil)
            }
            discovery = service
        }
        if session.needsInputChoice {
            discovery?.stopAdvertising()
        } else {
            discovery?.advertise(name: thisName, input: input, display: id)
        }
    }

    private func updateAppNap(_ needed: Bool) {
        if needed, napActivity == nil {
            napActivity = ProcessInfo.processInfo.beginActivity(
                options: .userInitiatedAllowingIdleSystemSleep,
                reason: "Following the built-in display's brightness"
            )
        } else if !needed, let activity = napActivity {
            ProcessInfo.processInfo.endActivity(activity)
            napActivity = nil
        }
    }

    private func tick() -> Duration {
        let now = ContinuousClock.now
        let retry = incomplete || sessions.isEmpty || sessions.contains(where: { !$0.ready })
        if retry, scan == nil, now >= nextRetry {
            nextRetry = now + .seconds(5)
            discover(retry: true)
        }
        guard following, let value = BuiltInDisplay.brightness() else {
            updateAppNap(false)
            lastBuiltIn = nil
            return retry || following ? .seconds(5) : .seconds(60)
        }
        updateAppNap(true)
        if value != lastBuiltIn {
            lastBuiltIn = value
            fastPollingUntil = now + .seconds(1)
        }
        synchronize(to: value)
        if hasNotifications { return .seconds(5) }
        return .milliseconds(now < fastPollingUntil ? 50 : 250)
    }

    /// Fan out one built-in sample without waiting for any individual DDC bus.
    func synchronize(to level: Double) {
        sessions.forEach { $0.sync(level) }
    }

    /// How fast a sync target may move, in levels a second. The whole range takes about three seconds,
    /// a change of a few levels well under one.
    nonisolated private static let maxGlideRate = 60.0
    /// The time a glide takes to cover about two thirds of the remaining distance.
    nonisolated private static let glideTime = 0.15

    /// One frame of a glide: an exponential ease toward the target, capped at `maxGlideRate`,
    /// that snaps once less than a twentieth of a level remains.
    nonisolated static func glide(from current: Double, to target: Double, over seconds: Double) -> Double {
        let eased = (target - current) * (1 - exp(-seconds / glideTime))
        let cap = maxGlideRate * seconds
        let next = current + min(max(eased, -cap), cap)
        return abs(target - next) < 0.05 ? target : next
    }
}
