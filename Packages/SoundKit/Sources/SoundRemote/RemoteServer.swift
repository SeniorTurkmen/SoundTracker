import Foundation
import Network
import Observation
import SoundCore

/// Runs on the Mac: advertises itself over Bonjour, mirrors `SoundStore` to connected
/// clients and executes their commands through the same store the menu bar UI uses.
@MainActor
@Observable
public final class RemoteServer {
    public enum State: Equatable, Sendable {
        case stopped
        case running(port: UInt16)
        case failed(String)
    }

    public private(set) var state: State = .stopped
    /// Names of clients that completed the handshake.
    public private(set) var connectedClients: [String] = []

    @ObservationIgnored private let store: SoundStore
    @ObservationIgnored private let hostName: String
    @ObservationIgnored private let iconProvider: @MainActor (String) -> Data?
    @ObservationIgnored private var listener: NWListener?
    @ObservationIgnored private var clients: [ObjectIdentifier: Client] = [:]
    @ObservationIgnored private var iconCache: [String: Data?] = [:]
    @ObservationIgnored private var isObservingStore = false
    @ObservationIgnored private var isBroadcastScheduled = false

    @MainActor
    private final class Client {
        let channel: RemoteChannel
        var name: String?
        var sentIcons: Set<String> = []
        init(channel: RemoteChannel) { self.channel = channel }
    }

    public init(store: SoundStore, hostName: String, iconProvider: @escaping @MainActor (String) -> Data? = { _ in nil }) {
        self.store = store
        self.hostName = hostName
        self.iconProvider = iconProvider
    }

    /// - Parameters:
    ///   - port: `.any` in production (Bonjour tells clients the port).
    ///   - advertise: `false` for loopback tests.
    public func start(pairingCode: String, port: NWEndpoint.Port = .any, advertise: Bool = true) {
        stop()
        do {
            let listener = try NWListener(using: RemoteProtocol.parameters(pairingCode: pairingCode), on: port)
            if advertise {
                listener.service = NWListener.Service(name: hostName, type: RemoteProtocol.serviceType)
            }
            listener.stateUpdateHandler = { [weak self] state in
                MainActor.assumeIsolated { self?.handleListener(state) }
            }
            listener.newConnectionHandler = { [weak self] connection in
                MainActor.assumeIsolated { self?.accept(connection) }
            }
            self.listener = listener
            listener.start(queue: .main)
            observeStore()
        } catch {
            state = .failed(error.localizedDescription)
        }
    }

    public func stop() {
        listener?.cancel()
        listener = nil
        for client in clients.values { client.channel.cancel() }
        clients = [:]
        connectedClients = []
        state = .stopped
    }

    // MARK: Listener

    private func handleListener(_ newState: NWListener.State) {
        guard let listener else { return }
        switch newState {
        case .ready:
            state = .running(port: listener.port?.rawValue ?? 0)
        case .waiting(let error), .failed(let error):
            state = .failed(error.localizedDescription)
        default:
            break
        }
    }

    private func accept(_ connection: NWConnection) {
        let channel = RemoteChannel(connection)
        let id = ObjectIdentifier(channel)
        clients[id] = Client(channel: channel)
        channel.onMessage = { [weak self] message in self?.handle(message, from: id) }
        channel.onClose = { [weak self] _ in
            self?.clients[id] = nil
            self?.refreshClientNames()
        }
        channel.start()
    }

    // MARK: Commands

    private func handle(_ message: RemoteMessage, from id: ObjectIdentifier) {
        guard let client = clients[id] else { return }
        switch message {
        case .hello(let name, _):
            client.name = name
            refreshClientNames()
            sendState(to: client, snapshot: makeSnapshot())
        case .setDeviceVolume(let uid, let volume):
            store.setVolume(volume, forDevice: uid)
        case .setDeviceMuted(let uid, let muted):
            store.setMuted(muted, forDevice: uid)
        case .setDefaultOutput(let uid):
            store.makeDefault(uid)
        case .setAppSettings(let bundleID, let settings):
            store.setSettings(settings, for: bundleID)
        case .setTabMuted(let bundleID, let tabID, let muted):
            store.setMuted(muted, forTab: tabID, inApp: bundleID)
        case .setTabVolume(let bundleID, let tabID, let volume):
            store.setVolume(volume, forTab: tabID, inApp: bundleID)
        case .snapshot, .icon:
            break // server → client only
        }
    }

    // MARK: Broadcasting

    private func observeStore() {
        guard !isObservingStore else { return }
        isObservingStore = true
        withObservationTracking {
            _ = store.devices
            _ = store.apps
            _ = store.lastError
        } onChange: { [weak self] in
            Task { @MainActor in self?.storeDidChange() }
        }
    }

    private func storeDidChange() {
        isObservingStore = false
        guard listener != nil else { return }
        observeStore()
        scheduleBroadcast()
    }

    /// Coalesces bursts (e.g. a slider drag) into one snapshot per ~30 ms.
    private func scheduleBroadcast() {
        guard !isBroadcastScheduled else { return }
        isBroadcastScheduled = true
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(30))
            guard let self else { return }
            self.isBroadcastScheduled = false
            let snapshot = self.makeSnapshot()
            for client in self.clients.values where client.name != nil {
                self.sendState(to: client, snapshot: snapshot)
            }
        }
    }

    private func makeSnapshot() -> RemoteSnapshot {
        RemoteSnapshot(
            hostName: hostName,
            devices: store.devices,
            apps: store.apps.map { RemoteApp(session: $0.session, settings: $0.settings) },
            lastError: store.lastError
        )
    }

    private func sendState(to client: Client, snapshot: RemoteSnapshot) {
        client.channel.send(.snapshot(snapshot))
        for app in snapshot.apps {
            let bundleID = app.session.bundleID
            guard client.sentIcons.insert(bundleID).inserted else { continue }
            if let png = icon(for: bundleID) {
                client.channel.send(.icon(bundleID: bundleID, png: png))
            }
        }
    }

    private func icon(for bundleID: String) -> Data? {
        if let cached = iconCache[bundleID] { return cached }
        let png = iconProvider(bundleID)
        iconCache[bundleID] = png
        return png
    }

    private func refreshClientNames() {
        connectedClients = clients.values.compactMap(\.name).sorted()
    }
}
