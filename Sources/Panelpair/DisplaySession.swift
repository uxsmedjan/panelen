import Foundation
import Observation

/// Owns the I/O, pending target, calibration and connection lifetime of exactly one panel.
@MainActor @Observable
final class DisplaySession {
    let key: PanelKey?
    let name: String
    let peerIdentity: String?
    private(set) var profile: DisplayProfile
    /// Avoid invalidating the slider for every smooth step while the menu is closed.
    private(set) var brightness = 0.0
    @ObservationIgnored var menuIsOpen = false {
        didSet { if menuIsOpen && !dragging { brightness = scale.fraction(at: deviceLevel) } }
    }
    private(set) var ready = false
    private(set) var currentInput: Int?
    private(set) var status: String?
    private(set) var peer: Peer?
    private(set) var switching = false
    private(set) var switchFailed = false
    var shared: Bool { profile.mode == .shared }
    var needsInputChoice: Bool {
        shared && (profile.input == nil || (profile.guessed && peer?.input == profile.input))
    }
    var notice: String? {
        if switchFailed { return String(localized: "Could not confirm the input switch.") }
        return status ?? (needsInputChoice ? String(localized: "Choose this Mac's input under Settings.") : nil)
    }

    @ObservationIgnored var onChange: () -> Void = {}
    @ObservationIgnored private let save: (DisplayProfile) -> Void
    @ObservationIgnored private let io: any DisplayIO
    @ObservationIgnored private var dimmer: GammaDimmer?
    @ObservationIgnored private var curve = BrightnessCurve()
    @ObservationIgnored private var scale = BrightnessScale(maxHardware: 100, supportsDimming: false)
    @ObservationIgnored private var deviceLevel = 0.0
    @ObservationIgnored private var hardware: Int?
    @ObservationIgnored private var worker: Task<Void, Never>?
    @ObservationIgnored private var automatic = false
    @ObservationIgnored private var pendingLevel: Double?
    @ObservationIgnored private var dragging = false
    @ObservationIgnored private var connected = true
    @ObservationIgnored private var nextInputCheck = ContinuousClock.now
    @ObservationIgnored private let switchDelay: Duration

    init(io: any DisplayIO, profile: DisplayProfile, name: String = "", key: PanelKey? = nil, peerIdentity: String? = nil,
         dimmer: GammaDimmer? = nil, switchDelay: Duration = .milliseconds(1500),
         save: @escaping (DisplayProfile) -> Void = { _ in }) {
        self.io = io
        self.profile = profile
        self.key = key
        self.name = name
        self.peerIdentity = peerIdentity
        self.dimmer = profile.mode == .shared ? dimmer : nil
        self.switchDelay = switchDelay
        self.save = save
    }

    private func updateProfile() {
        save(profile)
        onChange()
    }

    private func cancelWork() {
        worker?.cancel()
        worker = nil
        switching = false
        automatic = false
        pendingLevel = nil
    }

    func disconnect() {
        connected = false
        cancelWork()
        dimmer?.restore()
        onChange = {}
    }

    private func start(_ operation: @escaping @MainActor () async -> Void) {
        worker = Task {
            await operation()
            guard !Task.isCancelled else { return }
            self.worker = nil
            self.automatic = false
            self.switching = false
        }
    }

    /// Wait for the current I/O operation without starting the observation loop.
    func settle() async { await worker?.value }

    func refresh() {
        guard connected, worker == nil, !dragging else { return }
        start {
            let reading = await self.io.read(.luminance)
            guard !Task.isCancelled else { return }
            guard let reading, reading.max > 0, (0...reading.max).contains(reading.current) else {
                self.failed()
                return
            }
            self.configureScale(maximum: reading.max, dimming: self.dimmer?.available == true)
            self.hardware = reading.current
            if reading.current > 0 { self.dimmer?.set(1) }
            self.deviceLevel = self.scale.level(hardware: reading.current, gamma: self.dimmer?.factor ?? 1)
            self.brightness = self.scale.fraction(at: self.deviceLevel)
            self.ready = true
            self.status = nil
            if self.shared {
                let input = await self.io.read(.input)
                guard !Task.isCancelled else { return }
                self.acceptInput(input?.current)
                if self.profile.input == nil, let input, InputSource(rawValue: input.current) != nil {
                    self.profile.input = input.current
                    self.profile.guessed = true
                    self.save(self.profile)
                }
            }
            self.onChange()
        }
    }

    private func configureScale(maximum: Int, dimming: Bool) {
        scale = BrightnessScale(maxHardware: maximum, supportsDimming: dimming)
        let stored = BrightnessScale(maxHardware: maximum, supportsDimming: profile.usesDimmingScale)
        let points = profile.points.mapValues { value in
            if stored == scale { return value }
            let level = stored.level(fraction: value)
            return scale.fraction(at: scale.level(hardware: stored.hardware(at: level), gamma: stored.gamma(at: level)))
        }
        curve = BrightnessCurve(storage: points)
    }

    private func failed() {
        ready = false
        hardware = nil
        pendingLevel = nil
        dimmer?.restore()
        status = String(localized: "The display isn't responding. Check that DDC/CI is on.")
        onChange()
    }

    private func acceptInput(_ input: Int?) {
        let changed = currentInput != input
        currentInput = input
        nextInputCheck = .now + .seconds(5)
        if input == nil {
            status = String(localized: "Input unavailable. Automatic sync paused.")
        } else {
            status = nil
        }
        if input == nil || input != profile.input { hardware = nil }
        if changed && automatic { onChange() }
    }

    func setPeer(_ found: Peer?) {
        guard peer != found else { return }
        peer = found
        if needsInputChoice && automatic { cancelWork() }
        onChange()
    }

    func chooseInput(_ input: InputSource) {
        guard connected, shared else { return }
        cancelWork()
        profile.input = input.rawValue
        profile.guessed = false
        switchFailed = false
        nextInputCheck = .now
        updateProfile()
    }

    func setDiscovery(_ enabled: Bool) {
        guard connected, shared else { return }
        profile.discovery = enabled
        updateProfile()
    }

    func show(_ input: Int) {
        guard connected, shared, InputSource(rawValue: input) != nil else { return }
        cancelWork()
        switchFailed = false
        switching = true
        hardware = nil
        start {
            for _ in 0..<3 {
                guard !Task.isCancelled else { return }
                _ = await self.io.write(.input, input)
                for _ in 0..<10 {
                    do { try await Task.sleep(for: self.switchDelay) } catch { return }
                    let actual = await self.io.read(.input)
                    guard !Task.isCancelled else { return }
                    self.acceptInput(actual?.current)
                    if actual?.current == input {
                        self.switching = false
                        self.onChange()
                        return
                    }
                    if actual != nil { break }
                }
                if self.currentInput == nil { break }
            }
            self.switching = false
            self.switchFailed = true
            self.onChange()
        }
        onChange()
    }

    func setFollow(_ enabled: Bool) {
        guard connected, profile.follow != enabled else { return }
        if automatic { cancelWork() }
        profile.follow = enabled
        updateProfile()
    }

    func resetCurve() {
        guard connected else { return }
        if automatic { cancelWork() }
        curve = BrightnessCurve()
        profile.points = [:]
        updateProfile()
    }

    func drag(to fraction: Double) {
        guard connected, ready, !switching, fraction.isFinite else { return }
        if !dragging { cancelWork() }
        dragging = true
        brightness = min(max(fraction, 0), 1)
        pendingLevel = scale.level(fraction: brightness)
        if worker == nil { start { await self.drive() } }
    }

    func endDrag(at source: Double?) {
        guard connected, dragging else { return }
        dragging = false
        guard profile.follow, let source, source.isFinite else { return }
        curve.learn(level: source, value: brightness)
        profile.points = curve.storage
        profile.usesDimmingScale = scale.supportsDimming
        updateProfile()
    }

    /// The coordinator samples the built-in panel once for the whole group.
    func sync(_ source: Double) {
        guard connected, ready, profile.follow, !dragging, !switching, !needsInputChoice, source.isFinite else { return }
        let target = scale.level(fraction: curve.value(at: source))
        if automatic {
            pendingLevel = target
            return
        }
        guard worker == nil else { return }
        let checkDue = shared && ContinuousClock.now >= nextInputCheck
        if shared && currentInput != profile.input && !checkDue { return }
        let dimmed = min(target, deviceLevel) < Double(scale.dimSteps)
        let unchanged = target == deviceLevel ||
            (abs(deviceLevel - target) < (dimmed ? 0.05 : 1.5) && target > 0 && target < Double(scale.top))
        guard !unchanged || checkDue || hardware == nil else { return }
        pendingLevel = target
        automatic = true
        start { await self.drive() }
    }

    /// One writer per panel. A newer target replaces the previous one during a glide.
    private func drive() async {
        var lastFrame = ContinuousClock.now
        while var goal = pendingLevel, !Task.isCancelled {
            let start = ContinuousClock.now
            // A shared display must confirm this Mac owns it before every automatic bus write.
            if automatic && shared && (hardware != scale.hardware(at: goal) || start >= nextInputCheck) {
                let input = await io.read(.input)
                guard !Task.isCancelled, profile.follow, let latest = pendingLevel else { return }
                acceptInput(input?.current)
                guard let input, input.current == profile.input else {
                    pendingLevel = nil
                    onChange()
                    return
                }
                goal = latest
            }
            let now = ContinuousClock.now
            let elapsed = (now - lastFrame).components
            let seconds = Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18
            lastFrame = now
            var next = automatic ? Controller.glide(from: deviceLevel, to: goal, over: seconds) : goal
            let desired = scale.hardware(at: goal)
            if automatic, let hardware, hardware != desired, scale.hardware(at: next) == hardware {
                let oneStep = Double(hardware + scale.dimSteps + (desired > hardware ? 1 : -1))
                next = desired > hardware ? min(oneStep, goal) : max(oneStep, goal)
            }
            if automatic, let hardware, hardware > 0, scale.hardware(at: next) == 0 {
                next = max(next, Double(scale.dimSteps))
            }
            let value = scale.hardware(at: next)
            let writing = value != hardware
            if writing {
                let sent = await io.write(.luminance, value)
                guard !Task.isCancelled else { return }
                guard sent else { failed(); return }
                hardware = value
            }
            if let dimmer, !dimmer.set(scale.gamma(at: next)) {
                dimmer.restore()
                self.dimmer = nil
                configureScale(maximum: scale.maxHardware, dimming: false)
                deviceLevel = Double(value)
                brightness = scale.fraction(at: deviceLevel)
                pendingLevel = nil
                onChange()
                return
            }
            deviceLevel = next
            if menuIsOpen && !dragging && (automatic || pendingLevel == next) {
                brightness = scale.fraction(at: next)
            }
            if pendingLevel == next { pendingLevel = nil }
            if pendingLevel != nil && (!writing || !shared) {
                try? await Task.sleep(until: start + .milliseconds(16), clock: .continuous)
            }
        }
    }
}
