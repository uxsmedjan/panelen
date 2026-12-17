import CoreGraphics
import Foundation

/// Reads and observes the built-in panel's brightness through the private DisplayServices framework.
enum BuiltInDisplay {
    private typealias GetBrightness = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
    private typealias RegisterNotifications = @convention(c) (
        CGDirectDisplayID, UnsafeRawPointer?, CFNotificationCallback?
    ) -> Int32
    private typealias UnregisterNotifications = @convention(c) (CGDirectDisplayID, UnsafeRawPointer?) -> Int32

    private static let symbols: (
        getBrightness: GetBrightness?,
        register: RegisterNotifications?,
        unregister: UnregisterNotifications?
    ) = {
        guard let handle = dlopen(
            "/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_LAZY
        ) else { return (nil, nil, nil) }
        func load<T>(_ name: String, as _: T.Type) -> T? {
            dlsym(handle, name).map { unsafeBitCast($0, to: T.self) }
        }
        return (
            load("DisplayServicesGetBrightness", as: GetBrightness.self),
            load("DisplayServicesRegisterForBrightnessChangeNotifications", as: RegisterNotifications.self),
            load("DisplayServicesUnregisterForBrightnessChangeNotifications", as: UnregisterNotifications.self)
        )
    }()

    @MainActor private static var onChange: (@MainActor () -> Void)?
    @MainActor private static var observedDisplay: CGDirectDisplayID?

    /// Brightness from 0 to 1, or nil when the lid is closed or the private API is unavailable.
    static func brightness() -> Double? {
        guard let getBrightness = symbols.getBrightness, let id = activeBuiltInID() else { return nil }
        var value: Float = 0
        guard getBrightness(id, &value) == 0, (0...1).contains(value) else { return nil }
        return Double(value)
    }

    /// Registers a handler for built-in brightness changes so sync reacts at once.
    /// Returns true when registration succeeded; otherwise polling stays as the fallback.
    @MainActor
    @discardableResult
    static func observeChanges(_ handler: @escaping @MainActor () -> Void) -> Bool {
        guard let register = symbols.register, let unregister = symbols.unregister else { return false }
        let observer = UnsafeRawPointer(bitPattern: 1)
        if let previous = observedDisplay {
            _ = unregister(previous, observer)
            observedDisplay = nil
        }
        onChange = handler
        guard let id = activeBuiltInID() else { return false }
        let callback: CFNotificationCallback = { _, _, _, _, _ in
            Task { @MainActor in
                BuiltInDisplay.onChange?()
            }
        }
        guard register(id, observer, callback) == 0 else { return false }
        observedDisplay = id
        return true
    }

    private static func activeBuiltInID() -> CGDirectDisplayID? {
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else { return nil }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetActiveDisplayList(count, &ids, &count) == .success else { return nil }
        return ids.prefix(Int(count)).first { CGDisplayIsBuiltin($0) != 0 }
    }
}
