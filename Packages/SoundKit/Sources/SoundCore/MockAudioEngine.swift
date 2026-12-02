import Foundation

/// In-memory engine for tests and SwiftUI previews.
@MainActor
public final class MockAudioEngine: AudioEngine {
    public var devices: [AudioDevice] { didSet { onChange?() } }
    public var sessions: [AppAudioSession] { didSet { onChange?() } }
    public var lastError: String?
    public var onChange: (@MainActor () -> Void)?

    public private(set) var applied: [String: AppAudioSettings] = [:]
    public private(set) var applyCallCount = 0
    public private(set) var isRunning = false

    public init(devices: [AudioDevice] = MockAudioEngine.sampleDevices,
                sessions: [AppAudioSession] = MockAudioEngine.sampleSessions) {
        self.devices = devices
        self.sessions = sessions
    }

    public func start() { isRunning = true }
    public func stop() { isRunning = false }

    public func setVolume(_ volume: Float, forDevice uid: String) {
        mutateDevice(uid) { $0.volume = volume }
    }

    public func setMuted(_ muted: Bool, forDevice uid: String) {
        mutateDevice(uid) { $0.isMuted = muted }
    }

    public func setDefaultOutput(_ uid: String) {
        devices = devices.map { var d = $0; d.isDefault = (d.uid == uid); return d }
    }

    public func apply(_ settings: AppAudioSettings, toApp bundleID: String) {
        applyCallCount += 1
        applied[bundleID] = settings
    }

    public func setMuted(_ muted: Bool, forTab tabID: String, inApp bundleID: String) {
        guard let s = sessions.firstIndex(where: { $0.bundleID == bundleID }),
              let t = sessions[s].tabs.firstIndex(where: { $0.id == tabID }) else { return }
        sessions[s].tabs[t].isMuted = muted
    }

    public func setVolume(_ volume: Float, forTab tabID: String, inApp bundleID: String) {
        guard let s = sessions.firstIndex(where: { $0.bundleID == bundleID }),
              let t = sessions[s].tabs.firstIndex(where: { $0.id == tabID }) else { return }
        sessions[s].tabs[t].volume = volume
    }

    private func mutateDevice(_ uid: String, _ body: (inout AudioDevice) -> Void) {
        guard let i = devices.firstIndex(where: { $0.uid == uid }) else { return }
        body(&devices[i])
    }

    public static let sampleDevices: [AudioDevice] = [
        AudioDevice(uid: "BuiltInSpeakerDevice", name: "MacBook Pro Hoparlörleri",
                    transport: .builtIn, isDefault: true, volume: 0.6),
        AudioDevice(uid: "airpods", name: "AirPods Pro", transport: .bluetooth, volume: 0.4),
    ]

    public static let sampleSessions: [AppAudioSession] = [
        AppAudioSession(bundleID: "com.spotify.client", name: "Spotify", processIDs: [101], isPlaying: true),
        AppAudioSession(bundleID: "us.zoom.xos", name: "zoom.us", processIDs: [202], isPlaying: true),
        AppAudioSession(bundleID: "com.google.Chrome", name: "Google Chrome", processIDs: [303], isPlaying: true, tabs: [
            BrowserTab(id: "1-11", title: "Lo-fi beats to relax to", host: "youtube.com", isAudible: true, volume: 0.6),
            BrowserTab(id: "1-12", title: "Weekly sync", host: "meet.google.com", isAudible: true, isMuted: true),
        ]),
        AppAudioSession(bundleID: "com.apple.Safari", name: "Safari", processIDs: [404], isPlaying: false),
    ]
}
