import Foundation

/// An audio output device (built-in speakers, AirPods, HDMI, ...).
public struct AudioDevice: Identifiable, Hashable, Sendable, Codable {
    /// Persistent device UID (stable across reboots for most devices).
    public var id: String { uid }
    public let uid: String
    public var name: String
    public var transport: Transport
    public var isDefault: Bool
    /// `nil` when the device has no software volume control.
    public var volume: Float?
    public var isMuted: Bool

    public init(
        uid: String,
        name: String,
        transport: Transport = .unknown,
        isDefault: Bool = false,
        volume: Float? = nil,
        isMuted: Bool = false
    ) {
        self.uid = uid
        self.name = name
        self.transport = transport
        self.isDefault = isDefault
        self.volume = volume
        self.isMuted = isMuted
    }

    public enum Transport: String, Sendable, Codable {
        case builtIn, usb, bluetooth, hdmi, displayPort, airPlay, virtual, aggregate, unknown
    }
}

/// An application that produces (or recently produced) audio.
/// Several OS processes (e.g. browser helpers) are grouped under one app.
public struct AppAudioSession: Identifiable, Hashable, Sendable, Codable {
    public var id: String { bundleID }
    public let bundleID: String
    public var name: String
    public var processIDs: [Int32]
    public var isPlaying: Bool

    public init(bundleID: String, name: String, processIDs: [Int32] = [], isPlaying: Bool = false) {
        self.bundleID = bundleID
        self.name = name
        self.processIDs = processIDs
        self.isPlaying = isPlaying
    }
}

/// User preferences for a single app. Persisted per bundle ID.
public struct AppAudioSettings: Hashable, Sendable, Codable {
    /// Linear slider position, 0...1.
    public var volume: Float
    public var isMuted: Bool
    /// `nil` means "follow the system default output".
    public var outputDeviceUID: String?

    public static let `default` = AppAudioSettings()

    public init(volume: Float = 1, isMuted: Bool = false, outputDeviceUID: String? = nil) {
        self.volume = volume
        self.isMuted = isMuted
        self.outputDeviceUID = outputDeviceUID
    }

    /// Untouched apps are left alone (no tap → zero added latency).
    public var requiresProcessing: Bool {
        volume < 0.999 || isMuted || outputDeviceUID != nil
    }

    /// Gain actually applied to samples. Squared curve feels closer to perceived loudness.
    public var effectiveGain: Float {
        isMuted ? 0 : max(0, min(1, volume * volume))
    }
}

/// Anything whose volume can be changed.
public enum AudioTarget: Hashable, Sendable, Codable {
    case device(uid: String)
    case app(bundleID: String)
}
