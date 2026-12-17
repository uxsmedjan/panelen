import AppKit
import Observation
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

enum Side: Hashable {
    case thisMac
    case otherMac
}

@MainActor
@Observable
final class Controller {
    private(set) var displayName: String?
    /// Brightness shown in the menu, as a fraction of `scale`: software dimming, then the hardware range.
    /// Updated only while the menu is open so SwiftUI does not re-render a hidden slider on every glide frame.
    private(set) var brightness: Double = 0
    /// Whether the main menu is open and displaying `brightness`.
    @ObservationIgnored var isMenuOpen = false {
        didSet {
            if isMenuOpen, brightness != currentBrightness {
                brightness = currentBrightness
            }
        }
    }
    private(set) var currentInput: Int?
    private(set) var status: String?

    /// True when this Mac's input was guessed and another Mac on the same display claims it.
    /// DDC reports the active input from every input, so a Mac that starts while the display
    /// shows the other Mac guesses the other Mac's input. Until the user picks under Settings,
    /// this Mac neither advertises nor syncs.
    private(set) var needsInputChoice = false

    /// A line for the menu about a problem the user can act on.
    var notice: String? {
        status ?? (needsInputChoice ? String(localized: "Choose this Mac's input under Settings.") : nil)
    }

    /// The other Mac connected to the same display, found on the local network.
    /// Nil while no such Mac runs Panelen, and then the menu shows only this Mac.
    private(set) var peer: Peer?

    var follow: Bool {
        didSet {
            defaults.set(follow, forKey: Keys.follow)
            lastSynced = nil
            if isRunning { updateAppNap() }
            wake()
        }
    }

    var thisInput: InputSource {
        didSet {
            defaults.set(thisInput.rawValue, forKey: Keys.thisInput)
            advertise()
            wake()
        }
    }

    /// Whether this Mac looks for, and announces itself to, other Macs on the local network.
    /// Off by default: announcing shares this Mac's name with every device on the network,
    /// including public Wi-Fi, so the user turns it on.
    var discoveryEnabled: Bool {
        didSet {
            defaults.set(discoveryEnabled, forKey: Keys.discovery)
            if isRunning { updateDiscovery() }
        }
    }

    /// This Mac's name from System Settings > General > About.
    let thisName = SCDynamicStoreCopyComputerName(nil, nil) as String? ?? String(localized: "This Mac")

    /// Which Mac the display shows, or nil when it shows an input neither Mac uses.
    var shownSide: Side? {
        if currentInput == thisInput.rawValue { return .thisMac }
        if let peer, currentInput == peer.input { return .otherMac }
        return nil
    }

    var hasLearnedCurve: Bool { !curve.isEmpty }

    /// Values are fractions of `scale`.
    private var curve: BrightnessCurve {
        didSet { defaults.set(curve.storage, forKey: Keys.curve) }
    }

    private var scale: BrightnessScale { BrightnessScale(maxHardware: maxLevel) }

    /// A curve from before the dimmed range stores fractions of the hardware range.
    /// `refresh` converts it once it knows the display's range; sync waits until then.
    @ObservationIgnored private var curveNeedsConversion: Bool

    @ObservationIgnored private let defaults = UserDefaults.standard
    /// True while `thisInput` is a first-run guess rather than the user's choice.
    @ObservationIgnored private var inputGuessed: Bool {
        get { defaults.bool(forKey: Keys.thisInputGuessed) }
        set { defaults.set(newValue, forKey: Keys.thisInputGuessed) }
    }
    @ObservationIgnored private var display: DDCDisplay?
    @ObservationIgnored private var displayIdentity: String?
    @ObservationIgnored private var discovery: PeerDiscovery?
    @ObservationIgnored private var peers: [Peer] = []
    @ObservationIgnored private let dimmer = GammaDimmer()
    /// The display's maximum hardware brightness level.
    @ObservationIgnored private var maxLevel = 100
    /// Live brightness on `scale`, forwarded to `brightness` only while the menu is open.
    @ObservationIgnored private var currentBrightness = 0.0 {
        didSet {
            if isMenuOpen, brightness != currentBrightness {
                brightness = currentBrightness
            }
        }
    }
    /// The level on `scale` that the display shows, and the hardware part of it.
    @ObservationIgnored private var deviceLevel: Double?
    @ObservationIgnored private var deviceHardware: Int?
    @ObservationIgnored private var targetLevel: Double?
    @ObservationIgnored private var smoothTarget = false
    @ObservationIgnored private var writer: Task<Void, Never>?
    /// Runs while an input switch waits for the display to confirm it. Sync rests meanwhile.
    @ObservationIgnored private var switcher: Task<Void, Never>?
    /// When the display stopped answering, or nil while it answers.
    @ObservationIgnored private var silentSince: ContinuousClock.Instant?
    @ObservationIgnored private var isDragging = false
    @ObservationIgnored private var dragGeneration = 0
    @ObservationIgnored private var lastSynced: Double? {
        didSet {
            if oldValue != nil, lastSynced == nil {
                reschedule()
            }
        }
    }
    @ObservationIgnored private var lastBuiltIn: Double?
    @ObservationIgnored private var fastPollingUntil = ContinuousClock.now
    @ObservationIgnored private var hasNotifications = false
    @ObservationIgnored private var nap: Task<Void, Never>?
    @ObservationIgnored private var wakeRequested = false
    @ObservationIgnored private var napIsStale = false
    @ObservationIgnored private var nextInputCheck = Date.distantPast
    @ObservationIgnored private var nextDiscovery = Date.distantPast
    @ObservationIgnored private var isRunning = false
    @ObservationIgnored private var napActivity: NSObjectProtocol?
    @ObservationIgnored private var observers: [NSObjectProtocol] = []

    private enum Keys {
        static let follow = "follow"
        static let thisInput = "thisInput"
        static let thisInputGuessed = "thisInputGuessed"
        static let curve = "curve"
        static let curveOnDimmingScale = "curveOnDimmingScale"
        static let instanceID = "instanceID"
        static let discovery = "discovery"
    }

    init(autostart: Bool = true) {
        follow = defaults.bool(forKey: Keys.follow)
        thisInput = InputSource(rawValue: defaults.integer(forKey: Keys.thisInput)) ?? .usbC
        discoveryEnabled = defaults.bool(forKey: Keys.discovery)
        let stored = defaults.dictionary(forKey: Keys.curve) as? [String: Double] ?? [:]
        curve = BrightnessCurve(storage: stored)
        curveNeedsConversion = !stored.isEmpty && !defaults.bool(forKey: Keys.curveOnDimmingScale)
        if !curveNeedsConversion {
            defaults.set(true, forKey: Keys.curveOnDimmingScale)
        }
        if autostart {
            isRunning = true
            updateAppNap()
            observeSystemEvents()
            updateDiscovery()
            // Sync starts after the first refresh, which finds the display and this Mac's input,
            // so neither a notification nor the poll can sync before then.
            Task {
                await refresh()
                observeBuiltInChanges()
                await runSyncLoop()
            }
        }
    }

    // MARK: - System integration

    /// While following, ask macOS not to nap the app. App Nap throttles the sync loop's timer:
    /// measured, the display followed after about 1.8 s instead of 0.3 s once the app had idled.
    /// The activity still allows idle system sleep and display sleep.
    private func updateAppNap() {
        if follow, napActivity == nil {
            napActivity = ProcessInfo.processInfo.beginActivity(
                options: .userInitiatedAllowingIdleSystemSleep,
                reason: "Following the built-in display's brightness"
            )
        } else if !follow, let activity = napActivity {
            ProcessInfo.processInfo.endActivity(activity)
            napActivity = nil
        }
    }

    /// Finds the display again after the Mac or its screens wake, and after displays are
    /// connected, disconnected or reconfigured. The old AV service handle may be stale by then.
    private func observeSystemEvents() {
        let workspace = NSWorkspace.shared.notificationCenter
        let reconnect: @Sendable (Notification) -> Void = { [weak self] _ in
            Task { @MainActor in self?.reconnect() }
        }
        observers = [
            workspace.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main, using: reconnect),
            workspace.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main, using: reconnect),
            NotificationCenter.default.addObserver(
                forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main, using: reconnect
            ),
        ]
    }

    /// Drops the display handle and refreshes after a short pause, since a waking monitor
    /// ignores DDC for a moment. Clearing `lastSynced` and `deviceHardware` makes sync write
    /// the current level again, since the display's own menu or the other Mac may have changed it.
    /// macOS resets gamma tables after these events, and `refresh` dims the display again
    /// once it answers, so the dimming never lands on a display that Panelen does not control.
    /// Re-registers built-in brightness notifications in case the built-in display's ID changed.
    private func reconnect() {
        display = nil
        nextDiscovery = .distantPast
        nextInputCheck = .distantPast
        silentSince = nil
        lastSynced = nil
        deviceHardware = nil
        observeBuiltInChanges()
        wake()
        Task {
            try? await Task.sleep(for: .seconds(2))
            await refresh()
            wake()
        }
    }

    // MARK: - Other Mac

    /// Starts or stops discovery to match `discoveryEnabled`. Stopping forgets every peer,
    /// so the menu goes back to showing only this Mac.
    private func updateDiscovery() {
        if discoveryEnabled, discovery == nil {
            let id = defaults.string(forKey: Keys.instanceID) ?? UUID().uuidString
            defaults.set(id, forKey: Keys.instanceID)
            let discovery = PeerDiscovery(instanceID: id)
            discovery.onChange = { [weak self] peers in
                self?.peers = peers
                self?.updatePeer()
            }
            self.discovery = discovery
            advertise()
        } else if !discoveryEnabled, let discovery {
            discovery.stop()
            self.discovery = nil
            peers = []
            updatePeer()
        }
    }

    /// Advertises this Mac while it is connected to a display it can identify
    /// and knows its own input.
    private func advertise() {
        guard isRunning else { return }
        if let displayIdentity, !needsInputChoice {
            discovery?.advertise(name: thisName, input: thisInput.rawValue, display: displayIdentity)
        } else {
            discovery?.stopAdvertising()
        }
    }

    /// Picks the first Mac that reports the same display, and yields a guessed input it claims.
    private func updatePeer() {
        let match = peers.first { $0.display == displayIdentity }
        if match != peer { peer = match }
        let conflict = inputGuessed && match?.input == thisInput.rawValue
        if conflict != needsInputChoice {
            needsInputChoice = conflict
            lastSynced = nil
            advertise()
            wake()
        }
    }

    /// Sets this Mac's input from the menu. A choice by the user is never yielded.
    func chooseThisInput(_ source: InputSource) {
        inputGuessed = false
        thisInput = source
        updatePeer()
        advertise()
    }

    /// Re-reads brightness and input from the display. Called at launch and whenever the menu opens.
    func refresh() async {
        // A drag that never ended, for example when the menu closed mid-drag, must not block sync.
        isDragging = false
        guard let display = await connectedDisplay() else { return }
        let generation = dragGeneration
        guard let luminance = await display.read(.luminance) else { return fail() }
        maxLevel = max(luminance.max, 1)
        convertCurveIfNeeded()
        // A drag or a write during the read makes it stale. Still restore the dimming,
        // which macOS may have reset after a wake or a display change.
        if dragGeneration != generation || writer != nil {
            dimmer.reapply()
            return
        }
        deviceHardware = luminance.current
        // The scale dims only at hardware 0. Above it, the other Mac or the display's own menu
        // set the brightness, so stop dimming.
        if luminance.current > 0 {
            dimmer.set(1)
        }
        dimmer.reapply()
        deviceLevel = scale.level(hardware: luminance.current, gamma: dimmer.factor)
        if targetLevel == nil, !isDragging, let deviceLevel {
            currentBrightness = scale.fraction(at: deviceLevel)
        }
        guard await readInput(display) else { return }
        // On first run, guess that the display shows this Mac. `updatePeer` takes the guess back
        // if another Mac on the same display already claims that input.
        if defaults.object(forKey: Keys.thisInput) == nil,
           let current = currentInput, let source = InputSource(rawValue: current) {
            inputGuessed = true
            thisInput = source
            updatePeer()
        }
    }

    // MARK: - Manual brightness

    /// Called while the brightness slider is dragged. `value` is a fraction of `scale`.
    func dragBrightness(to value: Double) {
        isDragging = true
        dragGeneration += 1
        currentBrightness = min(max(value, 0), 1)
        let level = scale.level(fraction: currentBrightness)
        if scale.hardware(at: level) == 0, deviceHardware == 0 {
            dimmer.set(scale.gamma(at: level))
            deviceLevel = level
        }
        request(level, smooth: false)
    }

    /// Called when a drag ends. While following, the chosen level teaches the curve.
    /// The menu also calls it when it closes, in case the slider never reported the end.
    func endBrightnessDrag() {
        guard isDragging else { return }
        isDragging = false
        defer { wake() }
        guard follow, !curveNeedsConversion, let level = BuiltInDisplay.brightness() else { return }
        curve.learn(level: level, value: currentBrightness)
        lastSynced = scale.level(fraction: curve.value(at: level))
    }

    func resetCurve() {
        curve = BrightnessCurve()
        curveNeedsConversion = false
        defaults.set(true, forKey: Keys.curveOnDimmingScale)
        lastSynced = nil
        wake()
    }

    /// Converts a curve from before the dimmed range, so every learned point keeps its hardware level.
    private func convertCurveIfNeeded() {
        guard curveNeedsConversion else { return }
        curve = BrightnessCurve(storage: curve.storage.mapValues(scale.fraction(fromHardwareFraction:)))
        curveNeedsConversion = false
        defaults.set(true, forKey: Keys.curveOnDimmingScale)
    }

    // MARK: - Input

    /// Switches the display's input to this Mac or the other Mac.
    func show(_ side: Side) {
        guard let input = side == .thisMac ? thisInput.rawValue : peer?.input else { return }
        lastSynced = nil
        // The other Mac sets the hardware level while it has the display.
        deviceHardware = nil
        // Stop a sync glide, so it neither disturbs the switch nor writes after it.
        targetLevel = nil
        silentSince = nil
        switcher?.cancel()
        switcher = Task {
            await switchInput(to: input)
            if !Task.isCancelled {
                switcher = nil
                wake()
            }
        }
    }

    /// Writes the input and reads it back, since a display can drop the command without an error.
    /// A display that is busy switching gives no reply, so only a reply with another input
    /// counts as a dropped command. `currentInput` ends as what the display reports.
    private func switchInput(to input: Int) async {
        guard let display = await connectedDisplay() else { return }
        for _ in 0..<3 {
            if Task.isCancelled { return }
            if await display.write(.input, input) { currentInput = input }
            repeat {
                try? await Task.sleep(for: .seconds(1.5))
                if Task.isCancelled { return }
                if await readInput(display) { break }
            } while self.display != nil
            // Without a display, `fail` has given up and reported the error.
            if self.display == nil || currentInput == input { return }
        }
    }

    // MARK: - Brightness writes

    /// Sets a new target and starts the writer if it is idle. Later targets replace earlier ones.
    private func request(_ level: Double, smooth: Bool) {
        targetLevel = min(max(level, 0), Double(scale.top))
        smoothTarget = smooth
        guard writer == nil else { return }
        writer = Task {
            await drive()
            writer = nil
        }
    }

    /// Moves the display toward `targetLevel` on `scale`. Slider drags jump straight to the target.
    /// Sync targets glide there: each frame covers part of the remaining distance, at most
    /// `maxGlideRate` levels a second, so the light changes in small even steps rather than in
    /// a few large ones.
    ///
    /// When a sync glide is in the hardware range and needs a new hardware level, the iteration
    /// reads the display's input first, then computes the glide step across the time the read took,
    /// writes DDC, and applies gamma and state. A sync glide crossing up from the dimmed range
    /// computes the frame first and reads the input when the hardware level changes. In both paths,
    /// every sync DDC write checks the input first, so a write never lands after the other Mac
    /// takes the display and a failed read never leads to a write. Slider drags skip the read
    /// because they reflect the user's own choice.
    ///
    /// In the dimmed range the glide changes only this Mac's gamma table, which never reaches
    /// the other Mac. Each iteration applies the frame first and then waits until 16 ms after the
    /// iteration started when no DDC I/O ran and more steps remain.
    private func drive() async {
        var lastFrame = ContinuousClock.now
        while var target = targetLevel {
            let frameStart = ContinuousClock.now
            guard let display = await connectedDisplay() else {
                targetLevel = nil
                return
            }
            var didIO = false
            var inputChecked = false
            if smoothTarget, (deviceLevel ?? target) >= Double(scale.dimSteps),
               scale.hardware(at: target) != deviceHardware {
                guard await readInput(display) else {
                    targetLevel = nil
                    return
                }
                didIO = true
                inputChecked = true
                guard let latest = targetLevel else { return }
                if !smoothTarget { continue }
                // Forget the sync level and the hardware level, which the other Mac sets now,
                // so sync rewrites both when the display shows this Mac again.
                guard currentInput == thisInput.rawValue else {
                    targetLevel = nil
                    lastSynced = nil
                    deviceHardware = nil
                    return
                }
                target = latest
            }
            let now = ContinuousClock.now
            let elapsed = Self.seconds(now - lastFrame)
            lastFrame = now
            var next = smoothTarget ? Self.glide(from: deviceLevel ?? target, to: target, over: elapsed) : target
            if inputChecked, let deviceHardware, scale.hardware(at: next) == deviceHardware {
                let targetHardware = scale.hardware(at: target)
                if targetHardware > deviceHardware {
                    next = min(Double(deviceHardware + 1 + scale.dimSteps), target)
                } else if targetHardware < deviceHardware {
                    next = max(Double(deviceHardware - 1 + scale.dimSteps), target)
                }
            }
            // A sync step that takes the hardware to 0 stops at the edge of the dimmed range,
            // so the gamma glide starts at full signal instead of several levels below it.
            if smoothTarget, let deviceHardware, deviceHardware > 0, scale.hardware(at: next) == 0 {
                next = max(next, Double(scale.dimSteps))
            }
            let hardware = scale.hardware(at: next)
            if hardware != deviceHardware {
                if smoothTarget, !inputChecked {
                    guard await readInput(display) else {
                        targetLevel = nil
                        return
                    }
                    didIO = true
                    guard targetLevel != nil else { return }
                    if !smoothTarget { continue }
                    // Forget the sync level and the hardware level, which the other Mac sets now,
                    // so sync rewrites both when the display shows this Mac again.
                    guard currentInput == thisInput.rawValue else {
                        targetLevel = nil
                        lastSynced = nil
                        deviceHardware = nil
                        return
                    }
                    // A newer target may have arrived during the read. The step still moves toward
                    // it, and the next frame aims at the new target, so a moving target never
                    // starves the writes.
                }
                guard await display.write(.luminance, hardware) else {
                    targetLevel = nil
                    fail()
                    return
                }
                didIO = true
                deviceHardware = hardware
                answered()
                if hardware == 0, (targetLevel ?? target) < Double(scale.dimSteps) {
                    lastFrame = ContinuousClock.now
                }
            }
            dimmer.set(scale.gamma(at: next))
            deviceLevel = next
            if !isDragging, smoothTarget || targetLevel == next {
                currentBrightness = scale.fraction(at: next)
            }
            if targetLevel == next {
                targetLevel = nil
            }
            if !didIO, next != target {
                try? await Task.sleep(
                    until: frameStart + .milliseconds(16),
                    tolerance: .milliseconds(2),
                    clock: .continuous
                )
            }
        }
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

    private static func seconds(_ duration: Duration) -> Double {
        Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
    }

    // MARK: - Brightness sync

    /// Registers for the built-in display's brightness notifications, again after each display change,
    /// since the built-in display's ID can change.
    private func observeBuiltInChanges() {
        hasNotifications = BuiltInDisplay.observeChanges { [weak self] in self?.builtInChanged() }
    }

    /// Wakes the sync loop so it reacts at once to a DisplayServices brightness notification.
    private func builtInChanged() {
        wake()
    }

    /// Wakes the sync loop to tick at once, without losing requests that arrive mid-tick.
    func wake() {
        wakeRequested = true
        nap?.cancel()
    }

    /// Cancels the current nap so the loop recomputes its wait without ticking immediately.
    private func reschedule() {
        napIsStale = true
        nap?.cancel()
    }

    /// How long the sync loop waits before its next tick. Notifications cover brightness changes,
    /// the brightness keys included, so the loop wakes only for the 5-second input check and discovery.
    private func napDuration() -> Duration {
        guard hasNotifications else {
            return .milliseconds(ContinuousClock.now < fastPollingUntil ? 50 : 250)
        }
        if !follow || needsInputChoice {
            return .seconds(60)
        }
        if display == nil {
            let untilDiscovery = min(max(nextDiscovery.timeIntervalSinceNow, 0.25), 5.0)
            return .seconds(untilDiscovery)
        }
        if lastSynced == nil, currentInput == thisInput.rawValue, switcher == nil {
            return .milliseconds(250)
        }
        let untilCheck = min(max(nextInputCheck.timeIntervalSinceNow, 0.25), 5.0)
        return .seconds(untilCheck)
    }

    /// Drives `syncTick()` on demand when woken, or after `napDuration()` when idle.
    /// Spaces ticks by at least 33 ms so notification bursts collapse into one tick.
    private func runSyncLoop() async {
        var lastTick: ContinuousClock.Instant?
        while !Task.isCancelled {
            if !wakeRequested {
                napIsStale = false
                let duration = napDuration()
                let nap = Task<Void, Never> {
                    try? await Task.sleep(for: duration, tolerance: duration / 10)
                }
                self.nap = nap
                await nap.value
                self.nap = nil
                if napIsStale, !wakeRequested { continue }
            }
            if let lastTick {
                let nextTick = lastTick + .milliseconds(33)
                if ContinuousClock.now < nextTick {
                    try? await Task.sleep(
                        until: nextTick,
                        tolerance: .milliseconds(5),
                        clock: .continuous
                    )
                    if Task.isCancelled { break }
                }
            }
            lastTick = ContinuousClock.now
            wakeRequested = false
            await syncTick()
        }
    }

    /// Copies the built-in panel's brightness through the curve while the display shows this Mac.
    private func syncTick() async {
        guard follow, !isDragging, !needsInputChoice, switcher == nil, let level = BuiltInDisplay.brightness() else { return }
        if level != lastBuiltIn {
            lastBuiltIn = level
            fastPollingUntil = .now + .seconds(1)
        }
        guard let display = await connectedDisplay(backingOff: true) else { return }
        // An old curve waits for the display's range, which `refresh` reads.
        if curveNeedsConversion {
            await refresh()
            guard !curveNeedsConversion else { return }
        }

        // Notice within about 5 s when the other Mac takes or returns the display.
        if Date.now >= nextInputCheck {
            nextInputCheck = Date.now.addingTimeInterval(5)
            guard await readInput(display) else { return }
        }
        // Forget the last write and the hardware level while the display shows the other Mac,
        // so sync writes both again on return.
        guard currentInput == thisInput.rawValue, switcher == nil else {
            lastSynced = nil
            deviceHardware = nil
            return
        }

        let target = scale.level(fraction: curve.value(at: level))
        // Skip drift of about one hardware level from auto-brightness, but always reach the ends
        // of the range. The dimmed range costs no DDC writes, so it follows every change.
        if let lastSynced {
            let dimmed = min(target, lastSynced) < Double(scale.dimSteps)
            let threshold = dimmed ? 0.05 : 1.5
            if target == lastSynced || (abs(target - lastSynced) < threshold && target > 0 && target < Double(scale.top)) {
                return
            }
        }
        // `drive` confirms the input before each DDC write.
        lastSynced = target
        request(target, smooth: true)
    }

    private func readInput(_ display: DDCDisplay) async -> Bool {
        guard let input = await display.read(.input) else {
            fail()
            return false
        }
        currentInput = input.current
        answered()
        nextInputCheck = Date.now.addingTimeInterval(5)
        return true
    }

    // MARK: - Connection

    /// Returns the display, searching for it if needed. The sync loop passes `backingOff`,
    /// so with no display attached it searches every 5 s instead of on every tick.
    /// A search that finds no display stops the advertisement, since this Mac then shares no display.
    private func connectedDisplay(backingOff: Bool = false) async -> DDCDisplay? {
        if display == nil, !backingOff || Date.now >= nextDiscovery {
            display = await DDCDisplay.findExternal()
            if display == nil {
                nextDiscovery = Date.now.addingTimeInterval(5)
                dimmer.set(1)
            }
            displayIdentity = display?.identity
            advertise()
            updatePeer()
        }
        displayName = display?.name
        return display
    }

    /// How long a display may stay silent before that counts as an error. A display that changes
    /// input can ignore DDC for about ten seconds, on both Macs.
    private static let silenceLimit = Duration.seconds(15)

    /// Notes that the display answered.
    private func answered() {
        silentSince = nil
        status = nil
    }

    /// Handles a DDC call without an answer. Forgetting the hardware level and the last sync value
    /// makes the next tick retry the write.
    ///
    /// After `silenceLimit` without any answer, it also drops the connection, so the next call finds
    /// the display again, and stops the dimming until a write succeeds, so it never stays on a display
    /// that does not answer. The advertisement stays, because a failed DDC call does not mean
    /// the display is gone.
    private func fail() {
        deviceHardware = nil
        lastSynced = nil
        let since = silentSince ?? .now
        silentSince = since
        guard since.duration(to: .now) >= Self.silenceLimit else { return }
        display = nil
        dimmer.set(1)
        status = String(localized: "The display isn't responding. Check that DDC/CI is on.")
    }
}
