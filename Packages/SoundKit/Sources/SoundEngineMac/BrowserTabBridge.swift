#if os(macOS)
import AppKit
import Darwin
import OSLog
import SoundCore

/// Receives tab state from the SoundTracker browser extension and sends mute and volume
/// commands back.
///
/// ```
/// extension ──native messaging (stdio)──► SoundTrackerTabsHost ──Unix socket──► BrowserTabBridge
/// ```
///
/// Chromium starts one native host per browser profile. Each host connects to the socket,
/// says which browser started it (`hello`), then relays the extension's frames unchanged.
/// Frames are JSON with a 4-byte little-endian length prefix, the native messaging format.
@MainActor
public final class BrowserTabBridge {
    private static let log = Logger(subsystem: "com.soundtracker", category: "tabs")

    /// Tabs per browser bundle ID, merged across profiles.
    public private(set) var tabsByBrowser: [String: [BrowserTab]] = [:]
    public var onChange: (@MainActor () -> Void)?

    public let socketPath: String
    private var listenFD: Int32 = -1
    private var acceptSource: DispatchSourceRead?
    private var connections: [Int: Connection] = [:]
    private var nextConnectionID = 1
    /// Recent volume edits win over tab lists the extension sent before it saw them,
    /// so a dragged slider doesn't jump back.
    private var volumeEdits: [String: (volume: Float, at: Date)] = [:]
    static let editWindow: TimeInterval = 0.6

    private final class Connection {
        let id: Int
        let fd: Int32
        let source: DispatchSourceRead
        var buffer = Data()
        var browserBundleID: String?
        var tabs: [BrowserTab] = []

        init(id: Int, fd: Int32, source: DispatchSourceRead) {
            self.id = id
            self.fd = fd
            self.source = source
        }
    }

    public static var defaultSocketPath: String {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/SoundTracker/tabs.sock").path
    }

    /// Maps a process ID to the bundle ID of the app it belongs to.
    private let resolveApp: @MainActor (pid_t) -> String?

    public init(
        socketPath: String = BrowserTabBridge.defaultSocketPath,
        resolveApp: (@MainActor (pid_t) -> String?)? = nil
    ) {
        self.socketPath = socketPath
        self.resolveApp = resolveApp ?? Self.owningBundleID
    }

    private static func owningBundleID(_ pid: pid_t) -> String? {
        ProcessService.owningApp(of: pid)?.bundleIdentifier
    }

    // MARK: Lifecycle

    public func start() throws {
        guard listenFD < 0 else { return }
        try FileManager.default.createDirectory(
            atPath: (socketPath as NSString).deletingLastPathComponent,
            withIntermediateDirectories: true
        )
        unlink(socketPath) // stale socket from a previous run

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw BridgeError.posix("socket", errno) }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let pathBytes = Array(socketPath.utf8)
        guard pathBytes.count < MemoryLayout.size(ofValue: address.sun_path) else {
            close(fd)
            throw BridgeError.pathTooLong
        }
        withUnsafeMutableBytes(of: &address.sun_path) { raw in
            raw.copyBytes(from: pathBytes)
            raw[pathBytes.count] = 0
        }
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bound == 0 else {
            let code = errno
            close(fd)
            throw BridgeError.posix("bind", code)
        }
        chmod(socketPath, 0o600) // only this user
        guard listen(fd, 8) == 0 else {
            let code = errno
            close(fd)
            throw BridgeError.posix("listen", code)
        }
        listenFD = fd

        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.acceptConnection() }
        }
        source.setCancelHandler { close(fd) }
        source.resume()
        acceptSource = source
    }

    public func stop() {
        for connection in connections.values { connection.source.cancel() }
        connections = [:]
        acceptSource?.cancel()
        acceptSource = nil
        if listenFD >= 0 { unlink(socketPath) }
        listenFD = -1
        publish()
    }

    // MARK: Commands

    /// `tabID` is a `BrowserTab.id` ("<connection>-<chromium tab id>").
    public func setMuted(_ muted: Bool, tabID: String) {
        guard let (connectionID, chromiumTabID) = Self.parse(tabID: tabID),
              let connection = connections[connectionID],
              let index = connection.tabs.firstIndex(where: { $0.id == tabID }) else { return }
        send(.setMuted(tabID: chromiumTabID, muted: muted), to: connection)
        // Optimistic; the extension confirms with a fresh tab list.
        connection.tabs[index].isMuted = muted
        publish()
    }

    /// Volume is linear, 0...1, applied by the extension inside the page.
    public func setVolume(_ volume: Float, tabID: String) {
        guard let (connectionID, chromiumTabID) = Self.parse(tabID: tabID),
              let connection = connections[connectionID],
              let index = connection.tabs.firstIndex(where: { $0.id == tabID }) else { return }
        let volume = min(max(volume, 0), 1)
        send(.setVolume(tabID: chromiumTabID, volume: Double(volume)), to: connection)
        volumeEdits[tabID] = (volume, Date())
        connection.tabs[index].volume = volume
        publish()
    }

    // MARK: Connections

    private func acceptConnection() {
        let fd = accept(listenFD, nil, nil)
        guard fd >= 0 else { return }
        var noSigPipe: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))

        let id = nextConnectionID
        nextConnectionID += 1
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .main)
        let connection = Connection(id: id, fd: fd, source: source)
        connections[id] = connection
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.readAvailable(id) }
        }
        source.setCancelHandler { close(fd) }
        source.resume()
    }

    private func readAvailable(_ id: Int) {
        guard let connection = connections[id] else { return }
        var chunk = [UInt8](repeating: 0, count: 64 * 1024)
        let count = read(connection.fd, &chunk, chunk.count)
        guard count > 0 else {
            drop(connection)
            return
        }
        connection.buffer.append(contentsOf: chunk[0..<count])
        do {
            while let frame = try NativeMessageFrame.next(from: &connection.buffer) {
                handle(frame, from: connection)
            }
        } catch {
            drop(connection)
        }
    }

    private func handle(_ frame: Data, from connection: Connection) {
        guard let message = try? BrowserTabMessage.decode(frame) else { return }
        switch message {
        case .hello(let parentPID):
            connection.browserBundleID = resolveApp(pid_t(parentPID))
                ?? Self.peerPID(connection.fd).flatMap { resolveApp($0) }
            Self.log.info("Native host \(connection.id) connected for \(connection.browserBundleID ?? "unknown browser", privacy: .public)")
            publish()
        case .tabs(let tabs):
            let now = Date()
            volumeEdits = volumeEdits.filter { now.timeIntervalSince($0.value.at) < Self.editWindow }
            connection.tabs = tabs.map { tab in
                let id = "\(connection.id)-\(tab.id)"
                return BrowserTab(
                    id: id,
                    title: tab.title.isEmpty ? tab.url : tab.title,
                    host: Self.displayHost(of: tab.url),
                    isAudible: tab.audible,
                    isMuted: tab.muted,
                    volume: volumeEdits[id]?.volume ?? Float(min(max(tab.volume ?? 1, 0), 1))
                )
            }
            publish()
        case .setMuted, .setVolume:
            break // app → extension only
        }
    }

    private func send(_ message: BrowserTabMessage, to connection: Connection) {
        guard let frame = try? NativeMessageFrame.encode(message.encoded()) else { return }
        let written = frame.withUnsafeBytes { write(connection.fd, $0.baseAddress, $0.count) }
        if written != frame.count { drop(connection) }
    }

    private func drop(_ connection: Connection) {
        guard connections.removeValue(forKey: connection.id) != nil else { return }
        connection.source.cancel()
        publish()
    }

    private func publish() {
        var merged: [String: [BrowserTab]] = [:]
        for connection in connections.values.sorted(by: { $0.id < $1.id }) {
            guard let bundleID = connection.browserBundleID, !connection.tabs.isEmpty else { continue }
            merged[bundleID, default: []].append(contentsOf: connection.tabs)
        }
        guard merged != tabsByBrowser else { return }
        Self.log.debug("Tabs: \(merged.mapValues(\.count), privacy: .public)")
        tabsByBrowser = merged
        onChange?()
    }

    // MARK: Helpers

    nonisolated static func parse(tabID: String) -> (connection: Int, tab: Int)? {
        let parts = tabID.split(separator: "-")
        guard parts.count == 2, let connection = Int(parts[0]), let tab = Int(parts[1]) else { return nil }
        return (connection, tab)
    }

    /// "https://www.youtube.com/watch?v=…" → "youtube.com"
    nonisolated static func displayHost(of url: String) -> String {
        guard let host = URL(string: url)?.host(), !host.isEmpty else { return "" }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    nonisolated private static func peerPID(_ fd: Int32) -> pid_t? {
        var pid: pid_t = 0
        var size = socklen_t(MemoryLayout<pid_t>.size)
        guard getsockopt(fd, SOL_LOCAL, LOCAL_PEERPID, &pid, &size) == 0, pid > 0 else { return nil }
        return pid
    }

    enum BridgeError: Error, CustomStringConvertible {
        case posix(String, Int32)
        case pathTooLong

        var description: String {
            switch self {
            case .posix(let call, let code): "Tab bridge \(call): \(String(cString: strerror(code)))"
            case .pathTooLong: "Tab bridge socket path is too long"
            }
        }
    }
}

/// Messages between the extension (relayed by the native host) and the app.
enum BrowserTabMessage: Equatable {
    struct Tab: Codable, Equatable {
        var id: Int
        var title: String
        var url: String
        var audible: Bool
        var muted: Bool
        /// Missing from extension versions before tab volume.
        var volume: Double?
    }

    /// Native host → app, first frame: the PID of the browser that started the host.
    case hello(parentPID: Int32)
    /// Extension → app: every tab that is audible or was muted after being audible.
    case tabs([Tab])
    /// App → extension.
    case setMuted(tabID: Int, muted: Bool)
    /// App → extension.
    case setVolume(tabID: Int, volume: Double)

    private struct Envelope: Codable {
        var type: String
        var ppid: Int32?
        var tabs: [Tab]?
        var tabId: Int?
        var muted: Bool?
        var volume: Double?
    }

    static func decode(_ data: Data) throws -> BrowserTabMessage {
        let envelope = try JSONDecoder().decode(Envelope.self, from: data)
        switch envelope.type {
        case "hello":
            return .hello(parentPID: envelope.ppid ?? 0)
        case "tabs":
            return .tabs(envelope.tabs ?? [])
        case "setMuted":
            guard let id = envelope.tabId, let muted = envelope.muted else { throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "setMuted fields")) }
            return .setMuted(tabID: id, muted: muted)
        case "setVolume":
            guard let id = envelope.tabId, let volume = envelope.volume else { throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "setVolume fields")) }
            return .setVolume(tabID: id, volume: volume)
        default:
            throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "unknown type \(envelope.type)"))
        }
    }

    func encoded() throws -> Data {
        let envelope = switch self {
        case .hello(let pid): Envelope(type: "hello", ppid: pid)
        case .tabs(let tabs): Envelope(type: "tabs", tabs: tabs)
        case .setMuted(let id, let muted): Envelope(type: "setMuted", tabId: id, muted: muted)
        case .setVolume(let id, let volume): Envelope(type: "setVolume", tabId: id, volume: volume)
        }
        return try JSONEncoder().encode(envelope)
    }
}

/// Chromium native messaging framing: UInt32 little-endian length, then UTF-8 JSON.
enum NativeMessageFrame {
    static let maxLength = 1 << 20 // Chromium's limit for host → browser messages

    struct TooLarge: Error {}

    static func encode(_ payload: Data) -> Data {
        var length = UInt32(payload.count).littleEndian
        var frame = Data(bytes: &length, count: 4)
        frame.append(payload)
        return frame
    }

    /// Removes and returns the first complete frame, or `nil` if more bytes are needed.
    static func next(from buffer: inout Data) throws -> Data? {
        guard buffer.count >= 4 else { return nil }
        let start = buffer.startIndex
        let length = Int(buffer[start]) | Int(buffer[start + 1]) << 8
            | Int(buffer[start + 2]) << 16 | Int(buffer[start + 3]) << 24
        guard length <= maxLength else { throw TooLarge() }
        guard buffer.count >= 4 + length else { return nil }
        let frame = Data(buffer[(start + 4)..<(start + 4 + length)])
        buffer = Data(buffer[(start + 4 + length)...])
        return frame
    }
}
#endif
