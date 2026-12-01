import Foundation

public protocol SettingsRepository: Sendable {
    func loadAll() -> [String: AppAudioSettings]
    func save(_ settings: AppAudioSettings, for bundleID: String)
}

/// Stores per-app settings as one JSON blob in `UserDefaults`.
public final class UserDefaultsSettingsRepository: SettingsRepository, @unchecked Sendable {
    private let defaults: UserDefaults
    private let key: String
    private let lock = NSLock()

    public init(defaults: UserDefaults = .standard, key: String = "appAudioSettings.v1") {
        self.defaults = defaults
        self.key = key
    }

    public func loadAll() -> [String: AppAudioSettings] {
        lock.withLock { read() }
    }

    public func save(_ settings: AppAudioSettings, for bundleID: String) {
        lock.withLock {
            var all = read()
            // Keep the store small: default settings are implicit.
            all[bundleID] = settings == .default ? nil : settings
            if let data = try? JSONEncoder().encode(all) {
                defaults.set(data, forKey: key)
            }
        }
    }

    private func read() -> [String: AppAudioSettings] {
        guard let data = defaults.data(forKey: key),
              let decoded = try? JSONDecoder().decode([String: AppAudioSettings].self, from: data)
        else { return [:] }
        return decoded
    }
}

public final class InMemorySettingsRepository: SettingsRepository, @unchecked Sendable {
    private var storage: [String: AppAudioSettings]
    private let lock = NSLock()

    public init(_ initial: [String: AppAudioSettings] = [:]) { storage = initial }

    public func loadAll() -> [String: AppAudioSettings] { lock.withLock { storage } }

    public func save(_ settings: AppAudioSettings, for bundleID: String) {
        lock.withLock { storage[bundleID] = settings == .default ? nil : settings }
    }
}
