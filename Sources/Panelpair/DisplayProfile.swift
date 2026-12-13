import Foundation

/// Persistence is scoped to the physical monitor, independently of cable and position.
struct DisplayProfile: Codable, Equatable, Sendable {
    enum Mode: String, Codable { case shared, brightnessOnly }
    var mode: Mode
    var follow = false
    var input: Int?
    var guessed = false
    var discovery = false
    var points = [String: Double]()
    var usesDimmingScale = false
}

@MainActor
struct ProfileStore {
    let defaults: UserDefaults

    func load(_ key: PanelKey) -> DisplayProfile? {
        guard key.usable, let data = defaults.data(forKey: "display." + key.digest) else { return nil }
        return try? JSONDecoder().decode(DisplayProfile.self, from: data)
    }

    func save(_ profile: DisplayProfile, for key: PanelKey) {
        guard key.usable, let data = try? JSONEncoder().encode(profile) else { return }
        defaults.set(data, forKey: "display." + key.digest)
    }

    var legacyAvailable: Bool {
        defaults.object(forKey: "migratedDisplay") == nil &&
            ["thisInput", "curve", "follow", "discovery"].contains { defaults.object(forKey: $0) != nil }
    }

    /// Import only on explicit selection. Keep the legacy settings intact for rollback.
    @discardableResult
    func importLegacy(for key: PanelKey) -> DisplayProfile? {
        guard legacyAvailable, key.usable else { return nil }
        let profile = DisplayProfile(
            mode: .shared, follow: defaults.bool(forKey: "follow"),
            input: defaults.object(forKey: "thisInput") as? Int, guessed: defaults.bool(forKey: "thisInputGuessed"),
            discovery: defaults.bool(forKey: "discovery"),
            points: defaults.dictionary(forKey: "curve") as? [String: Double] ?? [:],
            usesDimmingScale: defaults.bool(forKey: "curveOnDimmingScale")
        )
        save(profile, for: key)
        defaults.set(key.digest, forKey: "migratedDisplay")
        return profile
    }
}
