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
    /// Browser tabs that play (or played) audio. Empty for non-browsers and for
    /// browsers without the SoundTracker extension.
    public var tabs: [BrowserTab]

    public init(
        bundleID: String,
        name: String,
        processIDs: [Int32] = [],
        isPlaying: Bool = false,
        tabs: [BrowserTab] = []
    ) {
        self.bundleID = bundleID
        self.name = name
        self.processIDs = processIDs
        self.isPlaying = isPlaying
        self.tabs = tabs
    }

    private enum CodingKeys: String, CodingKey {
        case bundleID, name, processIDs, isPlaying, tabs
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        bundleID = try c.decode(String.self, forKey: .bundleID)
        name = try c.decode(String.self, forKey: .name)
        processIDs = try c.decode([Int32].self, forKey: .processIDs)
        isPlaying = try c.decode(Bool.self, forKey: .isPlaying)
        // Older Macs don't send tabs.
        tabs = try c.decodeIfPresent([BrowserTab].self, forKey: .tabs) ?? []
    }
}

/// A tab of a Chromium-based browser, reported by the SoundTracker browser extension.
///
/// Core Audio can't tell tabs apart (all of a browser's audio leaves through one
/// audio service process), so tabs are controlled through the browser itself.
public struct BrowserTab: Identifiable, Hashable, Sendable, Codable {
    /// Opaque and unique per Mac session (one browser profile = one extension connection).
    public let id: String
    public var title: String
    /// Site shown under the title, e.g. "youtube.com".
    public var host: String
    /// The tab is producing sound right now (stays `true` while muted).
    public var isAudible: Bool
    public var isMuted: Bool
    /// Linear, 0...1, applied inside the page on top of the browser's own volume.
    public var volume: Float

    public init(id: String, title: String, host: String = "", isAudible: Bool = false, isMuted: Bool = false, volume: Float = 1) {
        self.id = id
        self.title = title
        self.host = host
        self.isAudible = isAudible
        self.isMuted = isMuted
        self.volume = volume
    }

    private enum CodingKeys: String, CodingKey {
        case id, title, host, isAudible, isMuted, volume
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = try c.decode(String.self, forKey: .title)
        host = try c.decode(String.self, forKey: .host)
        isAudible = try c.decode(Bool.self, forKey: .isAudible)
        isMuted = try c.decode(Bool.self, forKey: .isMuted)
        // Older Macs don't send tab volume.
        volume = try c.decodeIfPresent(Float.self, forKey: .volume) ?? 1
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
