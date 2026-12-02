import Foundation
import Network
import Observation
import SoundCore

/// `AudioEngine` for iPhone/iPad: mirrors a Mac's state and forwards commands to it.
///
/// Pair it with its `settingsRepository` when building a `SoundStore`:
/// `SoundStore(engine: engine, repository: engine.settingsRepository)`.
@MainActor
@Observable
public final class RemoteAudioEngine: AudioEngine {
    public enum Failure: Equatable, Sendable {
        case wrongPairingCode
        case unreachable
        case disconnected(String)

        public var message: String {
            switch self {
            case .wrongPairingCode: "Eşleştirme kodu hatalı."
            case .unreachable: "Mac'e ulaşılamadı. Uzaktan kumandanın açık olduğundan ve aynı ağda olduğunuzdan emin ol."
            case .disconnected(let reason): reason
            }
        }
    }

    public enum ConnectionState: Equatable, Sendable {
        case idle
        case connecting(host: String)
        case connected(host: String)
        case failed(host: String, Failure)
    }

    public private(set) var devices: [AudioDevice] = []
    public private(set) var sessions: [AppAudioSession] = []
    public private(set) var lastError: String?
    public private(set) var connectionState: ConnectionState = .idle
    /// PNG data per bundle ID.
    public private(set) var icons: [String: Data] = [:]

    @ObservationIgnored public var onChange: (@MainActor () -> Void)?
    @ObservationIgnored public let settingsRepository: RemoteSettingsRepository

    @ObservationIgnored private let clientName: String
    @ObservationIgnored private let connectTimeout: Duration
    @ObservationIgnored private var channel: RemoteChannel?
    @ObservationIgnored private var target: Target?
    /// Local device edits win over snapshots for a short while (see `RemoteSettingsRepository`).
    @ObservationIgnored private var deviceEdits: [String: Date] = [:]
    /// Same for tab volume sliders, keyed by tab ID.
    @ObservationIgnored private var tabVolumeEdits: [String: (volume: Float, at: Date)] = [:]

    private struct Target {
        let endpoint: NWEndpoint
        let hostName: String
        let pairingCode: String
    }

    public init(clientName: String, connectTimeout: Duration = .seconds(10)) {
        self.clientName = clientName
        self.connectTimeout = connectTimeout
        self.settingsRepository = RemoteSettingsRepository()
        settingsRepository.setOnSave { [weak self] bundleID, settings in
            self?.send(.setAppSettings(bundleID: bundleID, settings: settings))
        }
    }

    public var isConnected: Bool {
        if case .connected = connectionState { return true }
        return false
    }

    // MARK: Connection

    public func connect(to endpoint: NWEndpoint, hostName: String, pairingCode: String) {
        teardown()
        let target = Target(endpoint: endpoint, hostName: hostName, pairingCode: pairingCode)
        self.target = target
        connectionState = .connecting(host: hostName)

        let channel = RemoteChannel(NWConnection(to: endpoint, using: RemoteProtocol.parameters(pairingCode: pairingCode)))
        self.channel = channel
        channel.onReady = { [weak self, weak channel] in
            guard let self, let channel, channel === self.channel else { return }
            self.connectionState = .connected(host: hostName)
            channel.send(.hello(clientName: self.clientName, protocolVersion: RemoteProtocol.version))
        }
        channel.onMessage = { [weak self] message in self?.handle(message) }
        channel.onClose = { [weak self, weak channel] error in
            guard let self, channel === self.channel else { return }
            self.fail(Self.failure(for: error))
        }
        channel.start()

        Task { [weak self, weak channel, connectTimeout] in
            try? await Task.sleep(for: connectTimeout)
            guard let self, let channel, channel === self.channel,
                  case .connecting = self.connectionState else { return }
            self.fail(.unreachable)
        }
    }

    /// Reconnects to the last host (e.g. when the app returns to the foreground).
    public func reconnect() {
        guard let target else { return }
        connect(to: target.endpoint, hostName: target.hostName, pairingCode: target.pairingCode)
    }

    /// User-initiated; forgets the host.
    public func disconnect() {
        teardown()
        target = nil
        connectionState = .idle
    }

    // MARK: AudioEngine

    public func start() {
        switch connectionState {
        case .idle, .failed: reconnect()
        case .connecting, .connected: break
        }
    }

    public func stop() {
        teardown()
        connectionState = .idle
    }

    public func setVolume(_ volume: Float, forDevice uid: String) {
        editDevice(uid) { $0.volume = volume }
        send(.setDeviceVolume(uid: uid, volume: volume))
    }

    public func setMuted(_ muted: Bool, forDevice uid: String) {
        editDevice(uid) { $0.isMuted = muted }
        send(.setDeviceMuted(uid: uid, muted: muted))
    }

    public func setDefaultOutput(_ uid: String) {
        for index in devices.indices { devices[index].isDefault = devices[index].uid == uid }
        onChange?()
        send(.setDefaultOutput(uid: uid))
    }

    /// Settings travel through `settingsRepository`, so nothing to do here.
    public func apply(_ settings: AppAudioSettings, toApp bundleID: String) {}

    public func setMuted(_ muted: Bool, forTab tabID: String, inApp bundleID: String) {
        if let s = sessions.firstIndex(where: { $0.bundleID == bundleID }),
           let t = sessions[s].tabs.firstIndex(where: { $0.id == tabID }) {
            sessions[s].tabs[t].isMuted = muted
            onChange?()
        }
        send(.setTabMuted(bundleID: bundleID, tabID: tabID, muted: muted))
    }

    public func setVolume(_ volume: Float, forTab tabID: String, inApp bundleID: String) {
        if let s = sessions.firstIndex(where: { $0.bundleID == bundleID }),
           let t = sessions[s].tabs.firstIndex(where: { $0.id == tabID }) {
            sessions[s].tabs[t].volume = volume
            onChange?()
        }
        tabVolumeEdits[tabID] = (volume, Date())
        send(.setTabVolume(bundleID: bundleID, tabID: tabID, volume: volume))
    }

    // MARK: Private

    private func send(_ message: RemoteMessage) {
        channel?.send(message)
    }

    private func handle(_ message: RemoteMessage) {
        switch message {
        case .snapshot(let snapshot):
            apply(snapshot)
        case .icon(let bundleID, let png):
            icons[bundleID] = png
        default:
            break // client → server only
        }
    }

    private func apply(_ snapshot: RemoteSnapshot) {
        let now = Date()
        deviceEdits = deviceEdits.filter { now.timeIntervalSince($0.value) < RemoteSettingsRepository.overrideWindow }
        let local = Dictionary(devices.map { ($0.uid, $0) }, uniquingKeysWith: { first, _ in first })
        devices = snapshot.devices.map { incoming in
            guard deviceEdits[incoming.uid] != nil, let mine = local[incoming.uid] else { return incoming }
            var merged = incoming
            merged.volume = mine.volume
            merged.isMuted = mine.isMuted
            return merged
        }
        tabVolumeEdits = tabVolumeEdits.filter { now.timeIntervalSince($0.value.at) < RemoteSettingsRepository.overrideWindow }
        sessions = snapshot.apps.map { app in
            var session = app.session
            for index in session.tabs.indices {
                if let edit = tabVolumeEdits[session.tabs[index].id] { session.tabs[index].volume = edit.volume }
            }
            return session
        }
        lastError = snapshot.lastError
        settingsRepository.updateRemote(Dictionary(
            snapshot.apps.map { ($0.session.bundleID, $0.settings) },
            uniquingKeysWith: { first, _ in first }
        ))
        onChange?()
    }

    private func editDevice(_ uid: String, _ mutate: (inout AudioDevice) -> Void) {
        guard let index = devices.firstIndex(where: { $0.uid == uid }) else { return }
        mutate(&devices[index])
        deviceEdits[uid] = Date()
        onChange?()
    }

    private func fail(_ failure: Failure) {
        let host = target?.hostName ?? ""
        teardown()
        connectionState = .failed(host: host, failure)
    }

    private func teardown() {
        channel?.cancel()
        channel = nil
        devices = []
        sessions = []
        lastError = nil
        icons = [:]
        deviceEdits = [:]
        tabVolumeEdits = [:]
        settingsRepository.clear()
        onChange?()
    }

    static func failure(for error: NWError?) -> Failure {
        switch error {
        case .tls?:
            return .wrongPairingCode
        case .posix(let code)? where code == .ECONNREFUSED || code == .EHOSTUNREACH || code == .ENETUNREACH:
            return .unreachable
        case let error?:
            return .disconnected("Bağlantı koptu: \(error.localizedDescription)")
        case nil:
            return .disconnected("Mac bağlantıyı kapattı.")
        }
    }
}
