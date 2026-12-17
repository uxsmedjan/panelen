import CryptoKit
import Foundation
import IOKit

/// MCCS VCP codes used by the app.
enum VCP: UInt8 {
    case luminance = 0x10
    case contrast = 0x12
    case input = 0x60
}

/// DDC/CI over the private IOAVService I2C API on Apple Silicon, the same technique m1ddc uses.
/// All I/O runs on one serial queue, so a request and its reply never interleave with another command.
final class DDCDisplay: @unchecked Sendable {
    let name: String
    /// A short hash of the display's manufacturer and serial number, the same on every Mac
    /// connected to it. Two Macs compare it to tell that they share a display, without
    /// sending the serial number itself over the network.
    let identity: String?
    private let service: CFTypeRef
    private let queue = DispatchQueue(label: "Panelen.ddc", qos: .userInteractive)
    /// Tracks the earliest time the host may send the next DDC/CI message. Only `queue` reads and writes this property.
    private var nextMessageAllowed = DispatchTime.now()

    private static let chipAddress: UInt32 = 0x37
    private static let hostAddress: UInt32 = 0x51

    private init(name: String, identity: String?, service: CFTypeRef) {
        self.name = name
        self.identity = identity
        self.service = service
    }

    /// Returns the first external display that answers a DDC read, or the first candidate if none answers.
    static func findExternal() async -> DDCDisplay? {
        let candidates = externalCandidates()
        for candidate in candidates where await candidate.read(.luminance) != nil {
            return candidate
        }
        return candidates.first
    }

    /// Lists the external AV services. The walk pairs each `DCPAVServiceProxy`
    /// with the framebuffer that precedes it in the service plane.
    private static func externalCandidates() -> [DDCDisplay] {
        guard let create = Symbols.create else { return [] }
        let root = IORegistryGetRootEntry(kIOMainPortDefault)
        defer { IOObjectRelease(root) }
        var iterator = io_iterator_t()
        guard IORegistryEntryCreateIterator(
            root, kIOServicePlane, IOOptionBits(kIORegistryIterateRecursively), &iterator
        ) == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(iterator) }

        var candidates: [DDCDisplay] = []
        var framebufferName: String?
        var framebufferIdentity: String?
        while true {
            let entry = IOIteratorNext(iterator)
            if entry == 0 { break }
            defer { IOObjectRelease(entry) }
            if IOObjectConformsTo(entry, "IOMobileFramebuffer") != 0 {
                framebufferName = productName(of: entry)
                framebufferIdentity = identity(of: entry)
                continue
            }
            guard registryName(of: entry) == "DCPAVServiceProxy",
                  property(entry, "Location") as? String == "External",
                  let service = create(kCFAllocatorDefault, entry)?.takeRetainedValue()
            else { continue }
            candidates.append(DDCDisplay(
                name: framebufferName ?? String(localized: "External Display"), identity: framebufferIdentity, service: service
            ))
        }
        return candidates
    }

    /// Reads a VCP feature. Returns nil when the display gives no valid reply or does not support the code.
    func read(_ code: VCP) async -> (current: Int, max: Int)? {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: self.readBlocking(code)) }
        }
    }

    /// Writes a VCP feature. Returns false when the I2C write fails.
    func write(_ code: VCP, _ value: Int) async -> Bool {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: self.writeBlocking(code, value)) }
        }
    }

    // MARK: - Blocking I/O, called only on `queue`

    /// Sends a VCP write and schedules a 50 ms DDC/CI cooldown for the next message.
    /// The display needs 50 ms after a write before it accepts another message; waiting on the next
    /// message lets the write return right after `send` finishes. In measurements, a read sent sooner
    /// failed about every other time and cost a 120 ms retry.
    private func writeBlocking(_ code: VCP, _ value: Int) -> Bool {
        let value = min(max(value, 0), 0xFFFF)
        waitForBus()
        let sent = send([0x84, 0x03, code.rawValue, UInt8(value >> 8), UInt8(value & 0xFF)])
        nextMessageAllowed = .now() + .milliseconds(50)
        return sent
    }

    private func readBlocking(_ code: VCP) -> (current: Int, max: Int)? {
        guard let read = Symbols.read else { return nil }
        for attempt in 0..<4 {
            if attempt > 0 { usleep(50_000) }
            waitForBus()
            guard send([0x82, 0x01, code.rawValue]) else { continue }
            usleep(50_000)
            var reply = [UInt8](repeating: 0, count: 12)
            let status = reply.withUnsafeMutableBytes {
                read(service, Self.chipAddress, Self.hostAddress, $0.baseAddress!, UInt32($0.count))
            }
            nextMessageAllowed = .now() + .milliseconds(10)
            // Reply: source 0x6E, length 0x88, opcode 0x02, result, VCP, type, max hi/lo, current hi/lo, checksum.
            guard status == kIOReturnSuccess,
                  reply[0] == 0x6E, reply[1] == 0x88, reply[2] == 0x02, reply[4] == code.rawValue,
                  reply[0...9].reduce(UInt8(0x50), ^) == reply[10]
            else { continue }
            if reply[3] == 0x01 { return nil }  // Unsupported VCP code.
            guard reply[3] == 0x00 else { continue }
            return (Int(reply[8]) << 8 | Int(reply[9]), Int(reply[6]) << 8 | Int(reply[7]))
        }
        return nil
    }

    /// Sends one DDC/CI message with its checksum twice and sleeps 10 ms only between the first and second send, as m1ddc does.
    /// Callers enforce bus spacing with `waitForBus()`, so this method never sleeps before the first send.
    private func send(_ payload: [UInt8]) -> Bool {
        guard let write = Symbols.write else { return false }
        var packet = payload
        packet.append(payload.reduce(UInt8(0x6E ^ 0x51), ^))
        for attempt in 0..<2 {
            if attempt > 0 { usleep(10_000) }
            let status = packet.withUnsafeMutableBytes {
                write(service, Self.chipAddress, Self.hostAddress, $0.baseAddress!, UInt32($0.count))
            }
            if status != kIOReturnSuccess { return false }
        }
        return true
    }

    /// Sleeps for the time left until `nextMessageAllowed`, or returns at once when that time has passed.
    private func waitForBus() {
        let now = DispatchTime.now()
        guard nextMessageAllowed > now else { return }
        let remainingMicroseconds = (nextMessageAllowed.uptimeNanoseconds - now.uptimeNanoseconds + 999) / 1_000
        usleep(useconds_t(clamping: remainingMicroseconds))
    }

    // MARK: - Registry helpers

    private static func registryName(of entry: io_registry_entry_t) -> String {
        var buffer = [CChar](repeating: 0, count: 128)
        IORegistryEntryGetName(entry, &buffer)
        let bytes = buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
        return String(decoding: bytes, as: UTF8.self)
    }

    private static func property(_ entry: io_registry_entry_t, _ key: String) -> Any? {
        IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
    }

    private static func productAttributes(of entry: io_registry_entry_t) -> [String: Any]? {
        let attributes = property(entry, "DisplayAttributes") as? [String: Any]
        return attributes?["ProductAttributes"] as? [String: Any]
    }

    private static func productName(of entry: io_registry_entry_t) -> String? {
        productAttributes(of: entry)?["ProductName"] as? String
    }

    /// Hashes manufacturer and serial number. The product ID is left out on purpose,
    /// because some displays report a different EDID product ID on each input.
    private static func identity(of entry: io_registry_entry_t) -> String? {
        guard let product = productAttributes(of: entry) else { return nil }
        let maker = (product["ManufacturerID"] ?? product["LegacyManufacturerID"]).map { "\($0)" } ?? ""
        let alphanumeric = (product["AlphanumericSerialNumber"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        guard let serial = alphanumeric ?? product["SerialNumber"].map({ "\($0)" }) else { return nil }
        let digest = SHA256.hash(data: Data("\(maker)|\(serial)".utf8))
        return digest.prefix(8).map { String(format: "%02x", $0) }.joined()
    }
}

/// Private IOKit symbols, resolved at runtime so a missing symbol disables DDC instead of crashing.
private enum Symbols {
    typealias Create = @convention(c) (CFAllocator?, io_service_t) -> Unmanaged<CFTypeRef>?
    typealias I2C = @convention(c) (CFTypeRef, UInt32, UInt32, UnsafeMutableRawPointer, UInt32) -> IOReturn

    nonisolated(unsafe) private static let handle = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY)
    static let create = load("IOAVServiceCreateWithService", as: Create.self)
    static let read = load("IOAVServiceReadI2C", as: I2C.self)
    static let write = load("IOAVServiceWriteI2C", as: I2C.self)

    private static func load<T>(_ name: String, as type: T.Type) -> T? {
        guard let handle, let symbol = dlsym(handle, name) else { return nil }
        return unsafeBitCast(symbol, to: type)
    }
}
