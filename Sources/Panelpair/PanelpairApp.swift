import AppKit

@main
enum Main {
    static func main() {
        if CommandLine.arguments.contains("--probe") {
            Probe.run()
        }
        MainActor.assumeIsolated {
            let app = NSApplication.shared
            app.setActivationPolicy(.accessory)
            let delegate = AppDelegate()
            app.delegate = delegate
            withExtendedLifetime(delegate) { app.run() }
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusMenu: StatusMenu?

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusMenu = StatusMenu(controller: Controller())
    }

    func applicationWillTerminate(_ notification: Notification) {
        statusMenu?.shutdown()
    }
}

/// `Panelpair --probe` prints what the app sees, without starting the UI.
enum Probe {
    static func run() -> Never {
        Task {
            let inventory = await DDCDisplay.scan()
            print("screens: \(inventory.screenCount), services: \(inventory.serviceCount), matched: \(inventory.panels.count)")
            var missingBrightness = false
            for (i, display) in inventory.panels.enumerated() {
                print("display \(i + 1): \(display.name)")
                print("peer identity: \(display.identity == nil ? "unavailable" : "available")")
                for (label, code) in [("luminance", VCP.luminance), ("contrast", .contrast), ("input", .input)] {
                    if let value = await display.read(code), code != .luminance || (value.max > 0 && value.current <= value.max) {
                        print("\(label): \(value.current) / max \(value.max)")
                    } else {
                        if code == .luminance { missingBrightness = true }
                        print("\(label): no valid reply")
                    }
                }
            }
            print("built-in brightness: \(BuiltInDisplay.brightness().map { String($0) } ?? "unavailable")")
            exit(inventory.panels.isEmpty ? 1 : (inventory.incomplete || missingBrightness) ? 2 : 0)
        }
        dispatchMain()
    }
}
