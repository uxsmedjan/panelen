import AppKit
import SwiftUI

@MainActor
final class StatusMenu: NSObject, NSMenuDelegate {
    private let controller: Controller
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let menu = NSMenu()
    private var open = false
    private var shown: [ObjectIdentifier] = []
    private var updates: [() -> Void] = []

    init(controller: Controller) {
        self.controller = controller
        super.init()
        if let button = statusItem.button {
            button.image = Glyph.menuBar
            button.toolTip = "Panelpair"
        }
        menu.autoenablesItems = false
        menu.delegate = self
        statusItem.menu = menu
        controller.onChange = { [weak self] in self?.refreshOpenMenu() }
        build()
    }

    func shutdown() { controller.shutdown() }

    func menuNeedsUpdate(_ menu: NSMenu) {
        if !open { build() }
    }

    func menuWillOpen(_ menu: NSMenu) {
        open = true
        controller.sessions.forEach { $0.menuIsOpen = true }
        controller.refresh()
        refreshOpenMenu()
    }

    func menuDidClose(_ menu: NSMenu) {
        open = false
        controller.endDrags()
        controller.sessions.forEach { $0.menuIsOpen = false }
    }

    /// Keep hosting views alive while the slider tracks the pointer.
    private func refreshOpenMenu() {
        guard open else { return }
        if shown != controller.sessions.map(ObjectIdentifier.init) {
            build()
        } else {
            updates.forEach { $0() }
        }
    }

    private func build() {
        menu.removeAllItems()
        updates.removeAll()
        let sessions = controller.sessions
        shown = sessions.map(ObjectIdentifier.init)
        let warning = menu.note(String(localized: "Some screens could not be identified. Check DDC/CI and reconnect."))
        updates.append { [weak controller] in warning.isHidden = controller?.incomplete != true }
        if sessions.isEmpty {
            let placeholder = menu.note("")
            updates.append { [weak controller] in
                placeholder.isHidden = controller?.incomplete == true
                placeholder.title = controller?.searching == true
                    ? String(localized: "Looking for displays…") : String(localized: "No External Display Found")
            }
        } else {
            if sessions.count > 1 {
                let all = menu.command(String(localized: "Follow MacBook")) {
                    let enabled = !sessions.allSatisfy(\.profile.follow)
                    sessions.forEach { $0.setFollow(enabled) }
                }
                updates.append {
                    let count = sessions.filter(\.profile.follow).count
                    all.state = count == sessions.count ? .on : count == 0 ? .off : .mixed
                }
            }
            let settings = NSMenu()
            settings.autoenablesItems = false
            for (index, panel) in sessions.enumerated() {
                panel.menuIsOpen = open
                let title = Self.label(panel.name, index: index, count: sessions.count)
                if sessions.count > 1 {
                    menu.addItem(.separator())
                    menu.addItem(.sectionHeader(title: title))
                }
                let notice = menu.note("")
                updates.append {
                    notice.title = panel.notice ?? ""
                    notice.isHidden = panel.notice == nil
                }
                let row = NSHostingView(rootView: BrightnessRow(session: panel, label: title))
                row.frame = NSRect(origin: .zero, size: row.fittingSize)
                row.autoresizingMask = [.width]
                let slider = NSMenuItem()
                slider.view = row
                menu.addItem(slider)
                let options: NSMenu
                if sessions.count == 1 {
                    options = settings
                    options.addItem(.sectionHeader(title: title))
                } else {
                    options = settings.section(title)
                }
                let follow = (sessions.count == 1 ? menu : options).command(String(localized: "Follow MacBook")) {
                    panel.setFollow(!panel.profile.follow)
                }
                updates.append { follow.state = panel.profile.follow ? .on : .off }
                if controller.canShare { addMacs(for: panel) }
                addOptions(to: options, for: panel)
            }
            menu.addItem(.separator())
            let item = NSMenuItem(title: String(localized: "Settings"), action: nil, keyEquivalent: "")
            item.submenu = settings
            menu.addItem(item)
        }
        menu.addItem(.separator())
        menu.command(String(localized: "Quit Panelpair"), key: "q") { NSApp.terminate(nil) }
        updates.forEach { $0() }
    }

    static func label(_ name: String, index: Int, count: Int) -> String {
        if count == 1 { return name }
        let position = count == 2 ? (index == 0 ? String(localized: "Left") : String(localized: "Right")) : "\(index + 1)"
        return "\(position) · \(name)"
    }

    private func addMacs(for panel: DisplaySession) {
        menu.addItem(.separator())
        let mine = menu.command(controller.thisName) {
            if let input = panel.profile.input { panel.show(input) }
        }
        let other = menu.command("") {
            if let input = panel.peer?.input { panel.show(input) }
        }
        for item in [mine, other] {
            item.image = NSImage(systemSymbolName: "laptopcomputer", accessibilityDescription: nil)
        }
        updates.append {
            mine.isEnabled = !panel.needsInputChoice && !panel.switching && panel.ready
            mine.state = panel.currentInput != nil && panel.currentInput == panel.profile.input ? .on : .off
            mine.toolTip = panel.profile.input.flatMap { InputSource(rawValue: $0)?.label }
            other.isHidden = panel.peer == nil
            other.title = panel.peer?.name ?? ""
            other.toolTip = panel.peer.flatMap { InputSource(rawValue: $0.input)?.label }
            other.isEnabled = !panel.switching && panel.ready
            other.state = panel.currentInput != nil && panel.currentInput == panel.peer?.input ? .on : .off
        }
    }

    private func addOptions(to menu: NSMenu, for panel: DisplaySession) {
        if controller.canImport {
            menu.command(String(localized: "Import Previous Settings for This Display")) { [weak controller] in
                controller?.importPreviousSettings()
            }
        }
        let mode = menu.command(String(localized: "Brightness Only")) { [weak controller] in
            controller?.setMode(panel.shared ? .brightnessOnly : .shared, for: panel)
        }
        mode.state = panel.shared ? .off : .on
        mode.toolTip = String(localized: "Use for a dedicated display. Changes to this setting turn off Follow MacBook.")
        if panel.shared {
            menu.addItem(.separator())
            menu.addItem(.sectionHeader(title: String(localized: "This Mac's Input")))
            for source in InputSource.allCases {
                let item = menu.command(source.label) { panel.chooseInput(source) }
                updates.append { item.state = source.rawValue == panel.profile.input ? .on : .off }
            }
            menu.addItem(.separator())
            if controller.canShare {
                let discovery = menu.command(String(localized: "Find Other Macs on This Network")) {
                    panel.setDiscovery(!panel.profile.discovery)
                }
                discovery.toolTip = String(localized: "Shows the other Mac when it runs Panelpair on the same network. This Mac's name is shared with devices on the network.")
                discovery.isEnabled = panel.peerIdentity != nil
                updates.append { discovery.state = panel.profile.discovery ? .on : .off }
            }
        }
        let reset = menu.command(String(localized: "Reset Brightness Curve")) { panel.resetCurve() }
        updates.append { reset.isEnabled = !panel.profile.points.isEmpty }
    }
}

private final class CommandItem: NSMenuItem {
    private let handler: () -> Void
    init(_ text: String, key: String, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: text, action: #selector(run), keyEquivalent: key)
        target = self
    }
    required init(coder: NSCoder) { fatalError("Programmatic menu") }
    @objc private func run() { handler() }
}

private extension NSMenu {
    @discardableResult
    func command(_ title: String, key: String = "", _ handler: @escaping () -> Void) -> NSMenuItem {
        let item = CommandItem(title, key: key, handler: handler)
        addItem(item)
        return item
    }

    func note(_ title: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        addItem(item)
        return item
    }

    func section(_ title: String) -> NSMenu {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        let child = NSMenu(title: title)
        child.autoenablesItems = false
        item.submenu = child
        addItem(item)
        return child
    }
}

struct BrightnessRow: View {
    var session: DisplaySession
    let label: String

    var body: some View {
        HStack(spacing: 8) {
            Slider(
                value: Binding(get: { session.brightness }, set: { session.drag(to: $0) }),
                in: 0...1
            ) {
                Text("Brightness")
            } minimumValueLabel: {
                Image(systemName: "sun.min")
            } maximumValueLabel: {
                Image(systemName: "sun.max")
            } onEditingChanged: { editing in
                if !editing { session.endDrag(at: BuiltInDisplay.brightness()) }
            }
            .labelsHidden()
            .accessibilityLabel(Text("Brightness") + Text(verbatim: " · " + label))
            .disabled(!session.ready || session.switching)
            Text(session.ready ? session.brightness.formatted(.percent.precision(.fractionLength(0))) : "—")
                .monospacedDigit().foregroundStyle(.secondary).frame(width: 46, alignment: .trailing)
                .accessibilityHidden(true)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .frame(minWidth: 260, maxWidth: .infinity)
    }
}
