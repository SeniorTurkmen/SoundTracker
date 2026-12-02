import Foundation

/// Platform abstraction over the audio system.
///
/// - macOS: `MacAudioEngine` (Core Audio process taps).
/// - iOS/iPadOS (later): a remote engine that forwards these calls to the Mac.
/// - Tests/previews: `MockAudioEngine`.
@MainActor
public protocol AudioEngine: AnyObject {
    var devices: [AudioDevice] { get }
    var sessions: [AppAudioSession] { get }
    /// Human-readable description of the last failure, if any.
    var lastError: String? { get }
    /// Called on the main actor whenever `devices`, `sessions` or `lastError` change.
    var onChange: (@MainActor () -> Void)? { get set }

    func start()
    func stop()

    func setVolume(_ volume: Float, forDevice uid: String)
    func setMuted(_ muted: Bool, forDevice uid: String)
    func setDefaultOutput(_ uid: String)

    /// Idempotent: the engine diffs against what it already applied.
    /// A remote engine implements this as a no-op; its `SettingsRepository` forwards changes instead.
    func apply(_ settings: AppAudioSettings, toApp bundleID: String)

    /// Mutes or unmutes one browser tab (see `AppAudioSession.tabs`).
    func setMuted(_ muted: Bool, forTab tabID: String, inApp bundleID: String)
    /// Sets one browser tab's volume, 0...1, on top of the browser app's volume.
    func setVolume(_ volume: Float, forTab tabID: String, inApp bundleID: String)
}
