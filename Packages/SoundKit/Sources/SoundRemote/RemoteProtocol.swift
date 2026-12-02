import CryptoKit
import Foundation
import Network
import Security
import SoundCore

/// One app as seen by a remote client.
public struct RemoteApp: Codable, Hashable, Sendable {
    public var session: AppAudioSession
    public var settings: AppAudioSettings

    public init(session: AppAudioSession, settings: AppAudioSettings) {
        self.session = session
        self.settings = settings
    }
}

/// Full Mac state. Small enough (a few KB) to resend on every change.
public struct RemoteSnapshot: Codable, Hashable, Sendable {
    public var hostName: String
    public var devices: [AudioDevice]
    public var apps: [RemoteApp]
    public var lastError: String?

    public init(hostName: String, devices: [AudioDevice], apps: [RemoteApp], lastError: String?) {
        self.hostName = hostName
        self.devices = devices
        self.apps = apps
        self.lastError = lastError
    }
}

/// Wire format: one JSON object per frame (see `MessageFramer`).
public enum RemoteMessage: Codable, Hashable, Sendable {
    // Client → Mac
    case hello(clientName: String, protocolVersion: Int)
    case setDeviceVolume(uid: String, volume: Float)
    case setDeviceMuted(uid: String, muted: Bool)
    case setDefaultOutput(uid: String)
    case setAppSettings(bundleID: String, settings: AppAudioSettings)
    case setTabMuted(bundleID: String, tabID: String, muted: Bool)
    case setTabVolume(bundleID: String, tabID: String, volume: Float)

    // Mac → client
    case snapshot(RemoteSnapshot)
    /// Sent once per app per connection.
    case icon(bundleID: String, png: Data)

    public func encoded() throws -> Data {
        try JSONEncoder().encode(self)
    }

    public static func decode(_ data: Data) throws -> RemoteMessage {
        try JSONDecoder().decode(RemoteMessage.self, from: data)
    }
}

public enum RemoteProtocol {
    public static let serviceType = "_soundtracker._tcp"
    public static let version = 1
    static let pskIdentity = "SoundTracker"

    public static func makePairingCode() -> String {
        String(format: "%06d", Int.random(in: 0...999_999))
    }

    /// TLS with a pre-shared key derived from the pairing code: both sides must know the
    /// code or the handshake fails, and all traffic is encrypted. Same approach as Apple's
    /// "Building a custom peer-to-peer protocol" (TicTacToe) sample.
    public static func parameters(pairingCode: String) -> NWParameters {
        let tls = NWProtocolTLS.Options()
        let key = SymmetricKey(data: Data(pairingCode.utf8))
        let psk = HMAC<SHA256>.authenticationCode(for: Data(pskIdentity.utf8), using: key)
        let options = tls.securityProtocolOptions
        sec_protocol_options_add_pre_shared_key(
            options,
            dispatchData(Data(psk)) as __DispatchData,
            dispatchData(Data(pskIdentity.utf8)) as __DispatchData
        )
        sec_protocol_options_append_tls_ciphersuite(
            options,
            tls_ciphersuite_t(rawValue: UInt16(TLS_PSK_WITH_AES_128_GCM_SHA256))!
        )
        // PSK cipher suites are TLS 1.2 only in Network.framework.
        sec_protocol_options_set_min_tls_protocol_version(options, .TLSv12)
        sec_protocol_options_set_max_tls_protocol_version(options, .TLSv12)

        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 5

        let parameters = NWParameters(tls: tls, tcp: tcp)
        parameters.includePeerToPeer = true

        let framer = NWProtocolFramer.Options(definition: MessageFramer.definition)
        parameters.defaultProtocolStack.applicationProtocols.insert(framer, at: 0)
        return parameters
    }

    private static func dispatchData(_ data: Data) -> DispatchData {
        data.withUnsafeBytes { DispatchData(bytes: $0) }
    }
}
