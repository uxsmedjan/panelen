import AppKit
import SwiftUI

/// The menu bar extra. The HIG asks for a menu, not a popover, when a menu bar extra is clicked,
/// so this is a native menu in the style of the system's Sound and Display menus, kept to the
/// essentials: the brightness slider, Follow, the Macs, one Settings submenu and Quit.
/// The other Mac appears only while it is found on the local network with the same display.
@MainActor
final class StatusMenu: NSObject, NSMenuDelegate {
    private let controller: Controller
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let menu = NSMenu()

    private let noticeItem = NSMenuItem()
    private let noDisplayItem = NSMenuItem(
        title: String(localized: "No External Display Found"), action: nil, keyEquivalent: ""
    )
    private let sliderItem = NSMenuItem()
    private let followItem = NSMenuItem(title: String(localized: "Follow MacBook"), action: nil, keyEquivalent: "")
    private let macSeparator = NSMenuItem.separator()
    private let thisMacItem = NSMenuItem()
    private let otherMacItem = NSMenuItem()

    private let settingsItem = NSMenuItem(title: String(localized: "Settings"), action: nil, keyEquivalent: "")
    private let settingsMenu = NSMenu()
    private let settingsHeader = NSMenuItem.sectionHeader(title: "")
    private let inputHeader = NSMenuItem.sectionHeader(title: String(localized: "This Mac's Input"))
    private var inputItems: [NSMenuItem] = []
    private let resetCurveItem = NSMenuItem(
        title: String(localized: "Reset Brightness Curve"), action: nil, keyEquivalent: ""
    )
    private let discoveryItem = NSMenuItem(
        title: String(localized: "Find Other Macs on This Network"), action: nil, keyEquivalent: ""
    )

    init(controller: Controller) {
        self.controller = controller
        super.init()
        if let button = statusItem.button {
            button.image = Glyph.menuBar
            button.toolTip = "Panelen"
        }
        buildMenu()
        menu.delegate = self
        statusItem.menu = menu
    }

    // MARK: - NSMenuDelegate

    func menuNeedsUpdate(_ menu: NSMenu) {
        update()
    }

    func menuWillOpen(_ menu: NSMenu) {
        guard menu === self.menu else { return }
        controller.isMenuOpen = true
        // Show cached state at once, then the display's current values once DDC answers.
        Task {
            await controller.refresh()
            // The refresh may have found the display, so sync need not wait out its nap.
            controller.wake()
            update()
        }
    }

    /// Ends a slider drag whose end the slider never reported, so sync cannot stay paused.
    func menuDidClose(_ menu: NSMenu) {
        guard menu === self.menu else { return }
        controller.endBrightnessDrag()
        controller.isMenuOpen = false
    }

    // MARK: - Building

    private func buildMenu() {
        menu.autoenablesItems = false
        settingsMenu.autoenablesItems = false

        noticeItem.isEnabled = false
        noticeItem.image = NSImage(
            systemSymbolName: "exclamationmark.triangle", accessibilityDescription: String(localized: "Warning")
        )
        noDisplayItem.isEnabled = false

        // The menu widens to its longest item. A width-resizable view lets the menu stretch the
        // row to that width, so the slider sits centered with equal margins on both sides.
        let row = NSHostingView(rootView: BrightnessRow(controller: controller))
        row.frame = NSRect(origin: .zero, size: row.fittingSize)
        row.autoresizingMask = [.width]
        sliderItem.view = row

        followItem.target = self
        followItem.action = #selector(toggleFollow)

        // Connected devices may carry icons, the same for every item in the group.
        for (item, action) in [(thisMacItem, #selector(showThisMac)), (otherMacItem, #selector(showOtherMac))] {
            item.image = NSImage(systemSymbolName: "laptopcomputer", accessibilityDescription: nil)
            item.target = self
            item.action = action
        }

        inputItems = InputSource.allCases.map { source in
            let item = NSMenuItem(title: source.label, action: #selector(chooseInput), keyEquivalent: "")
            item.tag = source.rawValue
            item.target = self
            return item
        }
        resetCurveItem.target = self
        resetCurveItem.action = #selector(resetCurve)
        discoveryItem.target = self
        discoveryItem.action = #selector(toggleDiscovery)
        discoveryItem.toolTip = String(localized: "Shows the other Mac when it runs Panelen on the same network. This Mac's name is shared with devices on the network.")
        settingsMenu.items = [settingsHeader, inputHeader] + inputItems
            + [.separator(), discoveryItem, resetCurveItem]
        settingsItem.submenu = settingsMenu

        let quitItem = NSMenuItem(title: String(localized: "Quit Panelen"), action: #selector(quit), keyEquivalent: "q")
        quitItem.target = self

        menu.items = [
            noticeItem, noDisplayItem, sliderItem, followItem,
            macSeparator, thisMacItem, otherMacItem,
            .separator(), settingsItem, quitItem,
        ]
    }

    /// Copies the controller's state into the menu. Safe while the menu is open.
    private func update() {
        let hasDisplay = controller.displayName != nil
        let peer = controller.peer

        noticeItem.title = controller.notice ?? ""
        noticeItem.isHidden = controller.notice == nil
        noDisplayItem.isHidden = hasDisplay
        for item in [sliderItem, followItem, macSeparator, thisMacItem] {
            item.isHidden = !hasDisplay
        }
        followItem.state = controller.follow ? .on : .off

        thisMacItem.title = controller.thisName
        thisMacItem.toolTip = controller.thisInput.label
        thisMacItem.state = controller.shownSide == .thisMac ? .on : .off
        // A guessed input that another Mac claims would switch to that Mac instead.
        thisMacItem.isEnabled = !controller.needsInputChoice
        otherMacItem.isHidden = !hasDisplay || peer == nil
        otherMacItem.title = peer?.name ?? ""
        otherMacItem.toolTip = peer.flatMap { InputSource(rawValue: $0.input)?.label }
        otherMacItem.state = controller.shownSide == .otherMac ? .on : .off

        settingsHeader.title = controller.displayName ?? "Panelen"
        for item in inputItems { item.state = item.tag == controller.thisInput.rawValue ? .on : .off }
        discoveryItem.state = controller.discoveryEnabled ? .on : .off
        resetCurveItem.isEnabled = controller.hasLearnedCurve
    }

    // MARK: - Actions

    @objc private func toggleFollow() {
        controller.follow.toggle()
    }

    @objc private func showThisMac() {
        controller.show(.thisMac)
    }

    @objc private func showOtherMac() {
        controller.show(.otherMac)
    }

    @objc private func chooseInput(_ item: NSMenuItem) {
        if let source = InputSource(rawValue: item.tag) { controller.chooseThisInput(source) }
    }

    @objc private func toggleDiscovery() {
        controller.discoveryEnabled.toggle()
    }

    @objc private func resetCurve() {
        controller.resetCurve()
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }
}

/// The brightness row inside the menu: the standard system slider with sun icons,
/// so it takes on the system's Liquid Glass appearance while dragged.
struct BrightnessRow: View {
    var controller: Controller

    var body: some View {
        Slider(
            value: Binding(get: { controller.brightness }, set: { controller.dragBrightness(to: $0) }),
            in: 0...1
        ) {
            Text("Brightness")
        } minimumValueLabel: {
            Image(systemName: "sun.min")
        } maximumValueLabel: {
            Image(systemName: "sun.max")
        } onEditingChanged: { editing in
            if !editing { controller.endBrightnessDrag() }
        }
        .labelsHidden()
        .help("Brightness \(Int((controller.brightness * 100).rounded()))%")
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .frame(minWidth: 240, maxWidth: .infinity)
    }
}
