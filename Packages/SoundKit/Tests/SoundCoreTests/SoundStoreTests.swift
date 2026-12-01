import Foundation
import Testing
@testable import SoundCore

@MainActor
struct SoundStoreTests {
    @Test func appliesSavedSettingsToVisibleAppsOnInit() {
        let repo = InMemorySettingsRepository(["com.spotify.client": AppAudioSettings(volume: 0.3)])
        let engine = MockAudioEngine()
        _ = SoundStore(engine: engine, repository: repo)
        #expect(engine.applied["com.spotify.client"]?.volume == 0.3)
        #expect(engine.applied["us.zoom.xos"] == .default)
    }

    @Test func routingPersistsAndReachesEngine() {
        let repo = InMemorySettingsRepository()
        let engine = MockAudioEngine()
        let store = SoundStore(engine: engine, repository: repo)

        store.route("us.zoom.xos", to: "airpods")

        #expect(engine.applied["us.zoom.xos"]?.outputDeviceUID == "airpods")
        #expect(repo.loadAll()["us.zoom.xos"]?.outputDeviceUID == "airpods")
        #expect(store.apps.first(where: { $0.id == "us.zoom.xos" })?.settings.outputDeviceUID == "airpods")
    }

    @Test func resetRemovesStoredSettings() {
        let repo = InMemorySettingsRepository()
        let store = SoundStore(engine: MockAudioEngine(), repository: repo)
        store.setVolume(0.2, forApp: "com.spotify.client")
        store.reset("com.spotify.client")
        #expect(repo.loadAll().isEmpty)
    }

    @Test func volumeIsClamped() {
        let store = SoundStore(engine: MockAudioEngine(), repository: InMemorySettingsRepository())
        store.setVolume(3, forApp: "com.spotify.client")
        #expect(store.settings(for: "com.spotify.client").volume == 1)
    }

    @Test func flagsUnavailableRoute() {
        let repo = InMemorySettingsRepository(["com.spotify.client": AppAudioSettings(outputDeviceUID: "gone")])
        let store = SoundStore(engine: MockAudioEngine(), repository: repo)
        #expect(store.apps.first(where: { $0.id == "com.spotify.client" })?.isRouteUnavailable == true)
    }

    @Test func playingAppsSortFirst() {
        let store = SoundStore(engine: MockAudioEngine(), repository: InMemorySettingsRepository())
        #expect(store.apps.last?.session.bundleID == "com.apple.Safari")
    }

    @Test func picksUpEngineChanges() {
        let engine = MockAudioEngine()
        let store = SoundStore(engine: engine, repository: InMemorySettingsRepository())
        engine.setDefaultOutput("airpods")
        #expect(store.defaultDevice?.uid == "airpods")
    }
}

struct AppAudioSettingsTests {
    @Test func defaultNeedsNoProcessing() {
        #expect(!AppAudioSettings.default.requiresProcessing)
        #expect(AppAudioSettings(volume: 0.5).requiresProcessing)
        #expect(AppAudioSettings(isMuted: true).requiresProcessing)
        #expect(AppAudioSettings(outputDeviceUID: "x").requiresProcessing)
    }

    @Test func gainCurve() {
        #expect(AppAudioSettings(volume: 0.5).effectiveGain == 0.25)
        #expect(AppAudioSettings(volume: 1, isMuted: true).effectiveGain == 0)
    }

    @Test func userDefaultsRoundTrip() throws {
        let suite = "SoundCoreTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let repo = UserDefaultsSettingsRepository(defaults: defaults)
        let value = AppAudioSettings(volume: 0.4, isMuted: true, outputDeviceUID: "dev")
        repo.save(value, for: "a.b")
        #expect(UserDefaultsSettingsRepository(defaults: defaults).loadAll()["a.b"] == value)
    }
}
