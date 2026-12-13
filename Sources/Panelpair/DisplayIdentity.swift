import CryptoKit
import Foundation

/// A display's numeric EDID fields. Use them locally, and store only the digest.
struct PanelKey: Equatable, Hashable, Sendable {
    let vendor: UInt32
    let model: UInt32
    let serial: UInt32

    var usable: Bool { vendor != 0 && model != 0 && serial != 0 && serial != UInt32.max }

    var digest: String {
        SHA256.hash(data: Data("\(vendor):\(model):\(serial)".utf8))
            .prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    static func match(_ key: PanelKey?, routes: [PanelKey?], screens: [PanelKey]) -> Int? {
        guard let key, key.usable, routes.filter({ $0 == key }).count == 1 else { return nil }
        let matches = screens.indices.filter { screens[$0] == key }
        return matches.count == 1 ? matches.first : nil
    }
}

/// Read the base block from the actual AV service, independent of IORegistry traversal order.
struct MonitorEDID: Sendable {
    let key: PanelKey
    let name: String?

    init?(_ bytes: [UInt8]) {
        guard bytes.count >= 128, bytes.prefix(8).elementsEqual([0, 255, 255, 255, 255, 255, 255, 0]),
              bytes.prefix(128).reduce(UInt8(0), &+) == 0 else { return nil }
        key = PanelKey(
            vendor: UInt32(bytes[8]) << 8 | UInt32(bytes[9]),
            model: UInt32(bytes[10]) | UInt32(bytes[11]) << 8,
            serial: (12..<16).reduce(UInt32(0)) { $0 | UInt32(bytes[$1]) << (($1 - 12) * 8) }
        )
        var label: String?
        for offset in stride(from: 54, through: 108, by: 18) {
            guard bytes[offset...offset + 3].elementsEqual([0, 0, 0, 0xfc]) else { continue }
            let text = bytes[(offset + 5)..<(offset + 18)].prefix { (32...126).contains($0) }
            let value = String(decoding: text, as: UTF8.self).trimmingCharacters(in: .whitespaces)
            if !value.isEmpty { label = value }
        }
        name = label
    }
}
