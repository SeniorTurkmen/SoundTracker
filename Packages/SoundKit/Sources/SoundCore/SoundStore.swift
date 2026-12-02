import Foundation
import Observation

/// UI-facing state. Owns user settings and pushes them into the engine.
@MainActor
@Observable
public final class SoundStore {
    public struct AppRow: Identifiable, Hashable, Sendable {
        public var id: String { session.id }
        public var session: AppAudioSession
        public var settings: AppAudioSettings
        /// The routed device no longer exists; audio falls back to the system default.
        public var isRouteUnavailable: Bool
    }

    public private(set) var devices: [AudioDevice] = []
    public private(set) var apps: [AppRow] = []
    public private(set) var lastError: String?

    @ObservationIgnored private let engine: AudioEngine
    @ObservationIgnored private let repository: SettingsRepository
    @ObservationIgnored private var settings: [String: AppAudioSettings]

    public init(engine: AudioEngine, repository: SettingsRepository) {
        self.engine = engine
        self.repository = repository
        self.settings = repository.loadAll()
        engine.onChange = { [weak self] in self?.sync() }
        sync()
    }

    public func start() { engine.start() }
    public func stop() { engine.stop() }

    public var defaultDevice: AudioDevice? { devices.first(where: \.isDefault) }

    public func settings(for bundleID: String) -> AppAudioSettings {
        settings[bundleID] ?? .default
    }

    // MARK: Device actions

    public func setVolume(_ volume: Float, forDevice uid: String) {
        engine.setVolume(volume, forDevice: uid)
    }

    public func setMuted(_ muted: Bool, forDevice uid: String) {
        engine.setMuted(muted, forDevice: uid)
    }

    public func makeDefault(_ uid: String) {
        engine.setDefaultOutput(uid)
    }

    // MARK: App actions

    public func setVolume(_ volume: Float, forApp bundleID: String) {
        update(bundleID) { $0.volume = max(0, min(1, volume)) }
    }

    public func setMuted(_ muted: Bool, forApp bundleID: String) {
        update(bundleID) { $0.isMuted = muted }
    }

    /// `nil` → follow system default output.
    public func route(_ bundleID: String, to deviceUID: String?) {
        update(bundleID) { $0.outputDeviceUID = deviceUID }
    }

    public func reset(_ bundleID: String) {
        update(bundleID) { $0 = .default }
    }

    public func setSettings(_ value: AppAudioSettings, for bundleID: String) {
        update(bundleID) { $0 = value }
    }

    // MARK: Browser tab actions

    public func setMuted(_ muted: Bool, forTab tabID: String, inApp bundleID: String) {
        engine.setMuted(muted, forTab: tabID, inApp: bundleID)
    }

    public func setVolume(_ volume: Float, forTab tabID: String, inApp bundleID: String) {
        engine.setVolume(min(max(volume, 0), 1), forTab: tabID, inApp: bundleID)
    }

    // MARK: Private

    private func update(_ bundleID: String, _ mutate: (inout AppAudioSettings) -> Void) {
        var value = settings(for: bundleID)
        mutate(&value)
        settings[bundleID] = value == .default ? nil : value
        repository.save(value, for: bundleID)
        engine.apply(value, toApp: bundleID)
        rebuildRows()
    }

    private func sync() {
        // The repository may be fed externally (remote engine mirrors the Mac's settings).
        settings = repository.loadAll()
        devices = engine.devices
        lastError = engine.lastError
        // Re-apply saved settings for every visible app; engine.apply is idempotent,
        // so this also covers apps that were just launched.
        for session in engine.sessions {
            engine.apply(settings(for: session.bundleID), toApp: session.bundleID)
        }
        rebuildRows()
    }

    private func rebuildRows() {
        let deviceUIDs = Set(devices.map(\.uid))
        let rows = engine.sessions.map { session in
            let s = settings(for: session.bundleID)
            return AppRow(
                session: session,
                settings: s,
                isRouteUnavailable: s.outputDeviceUID.map { !deviceUIDs.contains($0) } ?? false
            )
        }
        apps = rows.sorted {
            if $0.session.isPlaying != $1.session.isPlaying { return $0.session.isPlaying }
            return $0.session.name.localizedCaseInsensitiveCompare($1.session.name) == .orderedAscending
        }
    }
}
