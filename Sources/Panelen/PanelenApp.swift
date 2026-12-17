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
}

/// `Panelen --probe` prints what the app sees, without starting the UI.
enum Probe {
    static func run() -> Never {
        Task {
            guard let display = await DDCDisplay.findExternal() else {
                print("no external display with an AV service")
                exit(1)
            }
            print("display: \(display.name)")
            print("identity: \(display.identity ?? "unavailable")")
            for (label, code) in [("luminance", VCP.luminance), ("contrast", .contrast), ("input", .input)] {
                if let value = await display.read(code) {
                    print("\(label): \(value.current) / max \(value.max)")
                } else {
                    print("\(label): no valid reply")
                }
            }
            print("built-in brightness: \(BuiltInDisplay.brightness().map { String($0) } ?? "unavailable")")
            exit(0)
        }
        dispatchMain()
    }
}
