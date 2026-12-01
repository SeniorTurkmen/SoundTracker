import Foundation
import SoundCore

/// Settings live on the Mac. This repository mirrors the last snapshot and forwards edits.
///
/// While a slider is being dragged, snapshots that were produced before the latest local
/// edit arrive with stale values. Local edits therefore win for `overrideWindow` seconds,
/// which keeps the slider from jumping back.
public final class RemoteSettingsRepository: SettingsRepository, @unchecked Sendable {
    public static let overrideWindow: TimeInterval = 0.6

    private let lock = NSLock()
    private let now: @Sendable () -> Date
    private var remote: [String: AppAudioSettings] = [:]
    private var local: [String: (settings: AppAudioSettings, at: Date)] = [:]
    private var onSave: (@MainActor (String, AppAudioSettings) -> Void)?

    public init(now: @escaping @Sendable () -> Date = { Date() }) {
        self.now = now
    }

    public func loadAll() -> [String: AppAudioSettings] {
        lock.withLock {
            let time = now()
            local = local.filter { time.timeIntervalSince($0.value.at) < Self.overrideWindow }
            var merged = remote
            for (bundleID, entry) in local {
                merged[bundleID] = entry.settings == .default ? nil : entry.settings
            }
            return merged
        }
    }

    /// Called by `SoundStore`, which is main-actor isolated.
    public func save(_ settings: AppAudioSettings, for bundleID: String) {
        let callback = lock.withLock {
            local[bundleID] = (settings, now())
            return onSave
        }
        guard let callback else { return }
        MainActor.assumeIsolated { callback(bundleID, settings) }
    }

    func setOnSave(_ callback: @escaping @MainActor (String, AppAudioSettings) -> Void) {
        lock.withLock { onSave = callback }
    }

    func updateRemote(_ settings: [String: AppAudioSettings]) {
        lock.withLock { remote = settings.filter { $0.value != .default } }
    }

    func clear() {
        lock.withLock {
            remote = [:]
            local = [:]
        }
    }
}
