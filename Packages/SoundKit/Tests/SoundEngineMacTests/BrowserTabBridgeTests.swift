import Darwin
import Foundation
import Testing
import SoundCore
@testable import SoundEngineMac

struct NativeMessagingTests {
    @Test func framesSplitAcrossReads() throws {
        let a = NativeMessageFrame.encode(Data("first".utf8))
        let b = NativeMessageFrame.encode(Data("second".utf8))
        var buffer = Data((a + b).prefix(7))
        #expect(try NativeMessageFrame.next(from: &buffer) == nil)
        buffer.append((a + b).dropFirst(7))
        #expect(try NativeMessageFrame.next(from: &buffer) == Data("first".utf8))
        #expect(try NativeMessageFrame.next(from: &buffer) == Data("second".utf8))
        #expect(try NativeMessageFrame.next(from: &buffer) == nil)
        #expect(buffer.isEmpty)
    }

    @Test func rejectsOversizedFrames() {
        var length = UInt32(NativeMessageFrame.maxLength + 1).littleEndian
        var buffer = Data(bytes: &length, count: 4)
        #expect(throws: NativeMessageFrame.TooLarge.self) { try NativeMessageFrame.next(from: &buffer) }
    }

    @Test func decodesExtensionMessages() throws {
        let tabs = #"{"type":"tabs","tabs":[{"id":7,"title":"Song","url":"https://www.youtube.com/watch?v=1","audible":true,"muted":false}]}"#
        #expect(try BrowserTabMessage.decode(Data(tabs.utf8))
            == .tabs([.init(id: 7, title: "Song", url: "https://www.youtube.com/watch?v=1", audible: true, muted: false)]))
        #expect(try BrowserTabMessage.decode(Data(#"{"type":"hello","ppid":42}"#.utf8)) == .hello(parentPID: 42))
        let command = try JSONSerialization.jsonObject(with: BrowserTabMessage.setMuted(tabID: 7, muted: true).encoded()) as? [String: Any]
        #expect(command?["type"] as? String == "setMuted")
        #expect(command?["tabId"] as? Int == 7)
        #expect(command?["muted"] as? Bool == true)

        let withVolume = #"{"type":"tabs","tabs":[{"id":7,"title":"Song","url":"","audible":true,"muted":false,"volume":0.25}]}"#
        #expect(try BrowserTabMessage.decode(Data(withVolume.utf8))
            == .tabs([.init(id: 7, title: "Song", url: "", audible: true, muted: false, volume: 0.25)]))
        let volume = try JSONSerialization.jsonObject(with: BrowserTabMessage.setVolume(tabID: 7, volume: 0.5).encoded()) as? [String: Any]
        #expect(volume?["type"] as? String == "setVolume")
        #expect(volume?["tabId"] as? Int == 7)
        #expect(volume?["volume"] as? Double == 0.5)
    }

    @Test func parsesTabIDsAndHosts() {
        #expect(BrowserTabBridge.parse(tabID: "3-1234")! == (3, 1234))
        #expect(BrowserTabBridge.parse(tabID: "x-1") == nil)
        #expect(BrowserTabBridge.displayHost(of: "https://www.youtube.com/watch?v=1") == "youtube.com")
        #expect(BrowserTabBridge.displayHost(of: "https://meet.google.com/abc") == "meet.google.com")
        #expect(BrowserTabBridge.displayHost(of: "chrome://newtab") == "newtab")
        #expect(BrowserTabBridge.displayHost(of: "") == "")
    }
}

struct NativeHostInstallerTests {
    @Test func writesManifestOnlyForInstalledBrowsers() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Google/Chrome"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Comet"), withIntermediateDirectories: true)

        let written = NativeHostInstaller.install(hostPath: "/Applications/SoundTracker.app/Contents/MacOS/SoundTrackerTabsHost", applicationSupport: root)

        #expect(Set(written.map(\.path)) == [
            root.appendingPathComponent("Google/Chrome/NativeMessagingHosts/com.soundtracker.tabs.json").path,
            root.appendingPathComponent("Comet/NativeMessagingHosts/com.soundtracker.tabs.json").path,
        ])
        let manifest = try JSONSerialization.jsonObject(with: Data(contentsOf: written[0])) as? [String: Any]
        #expect(manifest?["name"] as? String == "com.soundtracker.tabs")
        #expect(manifest?["type"] as? String == "stdio")
        #expect(manifest?["path"] as? String == "/Applications/SoundTracker.app/Contents/MacOS/SoundTrackerTabsHost")
        #expect(manifest?["allowed_origins"] as? [String] == ["chrome-extension://oleejppgeiclondcnjmopdhiaocanfnm/"])
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("Chromium").path))
    }
}

/// A native host stand-in talking to a real bridge over a temporary socket.
@MainActor
struct BrowserTabBridgeTests {
    @Test func receivesTabsAndSendsMuteCommands() async throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("st-\(UUID().uuidString.prefix(8)).sock").path
        let bridge = BrowserTabBridge(socketPath: path) { $0 == 4242 ? "com.google.Chrome" : nil }
        try bridge.start()
        defer { bridge.stop() }

        let fd = try connect(to: path)
        defer { close(fd) }
        try write(fd, #"{"type":"hello","ppid":4242}"#)
        try write(fd, #"{"type":"tabs","tabs":[{"id":11,"title":"Lo-fi","url":"https://www.youtube.com/","audible":true,"muted":false}]}"#)

        #expect(await waitUntil { bridge.tabsByBrowser["com.google.Chrome"]?.count == 1 })
        let tab = try #require(bridge.tabsByBrowser["com.google.Chrome"]?.first)
        #expect(tab.title == "Lo-fi")
        #expect(tab.host == "youtube.com")
        #expect(tab.isAudible && !tab.isMuted)

        bridge.setMuted(true, tabID: tab.id)
        #expect(bridge.tabsByBrowser["com.google.Chrome"]?.first?.isMuted == true)
        let command = try await Task.detached { try readFrame(fd) }.value
        #expect(try BrowserTabMessage.decode(command) == .setMuted(tabID: 11, muted: true))

        close(fd)
        #expect(await waitUntil { bridge.tabsByBrowser.isEmpty })
    }

    @Test func sendsVolumeCommandsAndIgnoresStaleEchoes() async throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("st-\(UUID().uuidString.prefix(8)).sock").path
        let bridge = BrowserTabBridge(socketPath: path) { _ in "ai.perplexity.comet" }
        try bridge.start()
        defer { bridge.stop() }

        let fd = try connect(to: path)
        defer { close(fd) }
        try write(fd, #"{"type":"hello","ppid":1}"#)
        // An extension without volume support: tabs default to full volume.
        try write(fd, #"{"type":"tabs","tabs":[{"id":5,"title":"Radio","url":"https://radio.example/","audible":true,"muted":false}]}"#)
        #expect(await waitUntil { bridge.tabsByBrowser["ai.perplexity.comet"]?.first?.volume == 1 })
        let tab = try #require(bridge.tabsByBrowser["ai.perplexity.comet"]?.first)

        bridge.setVolume(0.3, tabID: tab.id)
        #expect(bridge.tabsByBrowser["ai.perplexity.comet"]?.first?.volume == 0.3)
        let command = try await Task.detached { try readFrame(fd) }.value
        guard case .setVolume(let tabID, let volume) = try BrowserTabMessage.decode(command) else {
            Issue.record("expected setVolume")
            return
        }
        #expect(tabID == 5)
        #expect(abs(volume - 0.3) < 0.0001)

        // A tab list sent before the extension saw the command doesn't move the slider back.
        try write(fd, #"{"type":"tabs","tabs":[{"id":5,"title":"Radio 2","url":"https://radio.example/","audible":true,"muted":false,"volume":1}]}"#)
        #expect(await waitUntil { bridge.tabsByBrowser["ai.perplexity.comet"]?.first?.title == "Radio 2" })
        #expect(bridge.tabsByBrowser["ai.perplexity.comet"]?.first?.volume == 0.3)

        // After the edit window the extension's value wins.
        try await Task.sleep(for: .seconds(BrowserTabBridge.editWindow + 0.1))
        try write(fd, #"{"type":"tabs","tabs":[{"id":5,"title":"Radio","url":"https://radio.example/","audible":true,"muted":false,"volume":0.7}]}"#)
        #expect(await waitUntil { bridge.tabsByBrowser["ai.perplexity.comet"]?.first?.volume == 0.7 })
    }

    private func connect(to path: String) throws -> Int32 {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        withUnsafeMutableBytes(of: &address.sun_path) { raw in
            raw.copyBytes(from: bytes)
            raw[bytes.count] = 0
        }
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard result == 0 else { throw POSIXError(.ECONNREFUSED) }
        return fd
    }

    private func write(_ fd: Int32, _ json: String) throws {
        let frame = NativeMessageFrame.encode(Data(json.utf8))
        let n = frame.withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) }
        guard n == frame.count else { throw POSIXError(.EIO) }
    }

    private func waitUntil(_ condition: @MainActor () -> Bool) async -> Bool {
        for _ in 0..<200 {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return condition()
    }
}

private func readFrame(_ fd: Int32) throws -> Data {
    var buffer = Data()
    var chunk = [UInt8](repeating: 0, count: 4096)
    while true {
        if let frame = try NativeMessageFrame.next(from: &buffer) { return frame }
        let n = read(fd, &chunk, chunk.count)
        guard n > 0 else { throw POSIXError(.EIO) }
        buffer.append(contentsOf: chunk[0..<n])
    }
}
