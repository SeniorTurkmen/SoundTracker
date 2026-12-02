import Foundation
import Network
import Testing
import SoundCore
@testable import SoundRemote

struct RemoteMessageTests {
    @Test func roundTripsThroughJSON() throws {
        let messages: [RemoteMessage] = [
            .hello(clientName: "iPad", protocolVersion: 1),
            .setDeviceVolume(uid: "spk", volume: 0.25),
            .setAppSettings(bundleID: "a.b", settings: AppAudioSettings(volume: 0.4, isMuted: true, outputDeviceUID: "spk")),
            .snapshot(RemoteSnapshot(
                hostName: "Mac",
                devices: [AudioDevice(uid: "spk", name: "Speakers", transport: .builtIn, isDefault: true, volume: 0.5)],
                apps: [RemoteApp(session: AppAudioSession(bundleID: "a.b", name: "A", processIDs: [1], isPlaying: true),
                                 settings: .default)],
                lastError: nil
            )),
            .icon(bundleID: "a.b", png: Data([0x89, 0x50, 0x4E, 0x47])),
            .setTabMuted(bundleID: "com.google.Chrome", tabID: "1-11", muted: true),
            .setTabVolume(bundleID: "com.google.Chrome", tabID: "1-11", volume: 0.4),
            .snapshot(RemoteSnapshot(
                hostName: "Mac",
                devices: [],
                apps: [RemoteApp(session: AppAudioSession(
                    bundleID: "com.google.Chrome", name: "Chrome", processIDs: [2], isPlaying: true,
                    tabs: [BrowserTab(id: "1-11", title: "Lo-fi", host: "youtube.com", isAudible: true, volume: 0.5)]
                ), settings: .default)],
                lastError: nil
            )),
        ]
        for message in messages {
            #expect(try RemoteMessage.decode(message.encoded()) == message)
        }
    }

    @Test func decodesSessionsFromMacsWithoutTabs() throws {
        let json = #"{"bundleID":"a.b","name":"A","processIDs":[1],"isPlaying":true,"isRecording":false}"#
        let session = try JSONDecoder().decode(AppAudioSession.self, from: Data(json.utf8))
        #expect(session.tabs.isEmpty)
    }

    @Test func pairingCodeHasSixDigits() {
        for _ in 0..<50 {
            let code = RemoteProtocol.makePairingCode()
            #expect(code.count == 6 && code.allSatisfy(\.isNumber))
        }
    }
}

struct RemoteSettingsRepositoryTests {
    final class Clock: @unchecked Sendable {
        var now = Date(timeIntervalSince1970: 1000)
    }

    @MainActor @Test func localEditWinsOverStaleSnapshotThenExpires() {
        let clock = Clock()
        let repo = RemoteSettingsRepository(now: { clock.now })
        repo.updateRemote(["a": AppAudioSettings(volume: 0.9)])

        repo.save(AppAudioSettings(volume: 0.2), for: "a")
        repo.updateRemote(["a": AppAudioSettings(volume: 0.5)]) // stale echo from the Mac
        #expect(repo.loadAll()["a"]?.volume == 0.2)

        clock.now += RemoteSettingsRepository.overrideWindow + 0.1
        #expect(repo.loadAll()["a"]?.volume == 0.5)
    }

    @Test func defaultSettingsAreImplicit() {
        let repo = RemoteSettingsRepository()
        repo.updateRemote(["a": .default, "b": AppAudioSettings(isMuted: true)])
        #expect(repo.loadAll().keys.sorted() == ["b"])
    }
}

/// Real server and client over loopback TLS-PSK.
@MainActor
@Suite(.serialized)
struct RemoteLoopbackTests {
    @Test func clientMirrorsMacAndSendsCommands() async throws {
        let macEngine = MockAudioEngine()
        let macStore = SoundStore(engine: macEngine, repository: InMemorySettingsRepository())
        let server = RemoteServer(store: macStore, hostName: "Test Mac") { _ in Data([1, 2, 3]) }
        let port = try await startServer(server, code: "123456")
        defer { server.stop() }

        let client = RemoteAudioEngine(clientName: "Test iPad")
        let clientStore = SoundStore(engine: client, repository: client.settingsRepository)
        client.connect(to: .hostPort(host: "127.0.0.1", port: port), hostName: "Test Mac", pairingCode: "123456")
        defer { client.disconnect() }

        #expect(await waitUntil { clientStore.apps.count == macStore.apps.count && !clientStore.devices.isEmpty })
        #expect(client.connectionState == .connected(host: "Test Mac"))
        #expect(await waitUntil { server.connectedClients == ["Test iPad"] })
        #expect(await waitUntil { client.icons["com.spotify.client"] == Data([1, 2, 3]) })

        // App settings: iPad → Mac
        clientStore.setVolume(0.3, forApp: "com.spotify.client")
        clientStore.route("us.zoom.xos", to: "airpods")
        #expect(await waitUntil { macEngine.applied["com.spotify.client"]?.volume == 0.3 })
        #expect(await waitUntil { macEngine.applied["us.zoom.xos"]?.outputDeviceUID == "airpods" })

        // Device volume: iPad → Mac
        clientStore.setVolume(0.1, forDevice: "airpods")
        #expect(await waitUntil { macStore.devices.first { $0.uid == "airpods" }?.volume == 0.1 })

        // Changes made on the Mac reach the iPad.
        macStore.setMuted(true, forApp: "com.apple.Safari")
        #expect(await waitUntil { clientStore.settings(for: "com.apple.Safari").isMuted })

        // Browser tabs: listed on the iPad, muted from it.
        #expect(clientStore.apps.first { $0.id == "com.google.Chrome" }?.session.tabs.count == 2)
        clientStore.setMuted(true, forTab: "1-11", inApp: "com.google.Chrome")
        #expect(await waitUntil {
            macEngine.sessions.first { $0.bundleID == "com.google.Chrome" }?.tabs.first { $0.id == "1-11" }?.isMuted == true
        })
        clientStore.setVolume(0.35, forTab: "1-12", inApp: "com.google.Chrome")
        #expect(clientStore.apps.first { $0.id == "com.google.Chrome" }?.session.tabs.first { $0.id == "1-12" }?.volume == 0.35)
        #expect(await waitUntil {
            macEngine.sessions.first { $0.bundleID == "com.google.Chrome" }?.tabs.first { $0.id == "1-12" }?.volume == 0.35
        })
    }

    @Test func wrongPairingCodeIsRejected() async throws {
        let macStore = SoundStore(engine: MockAudioEngine(), repository: InMemorySettingsRepository())
        let server = RemoteServer(store: macStore, hostName: "Test Mac")
        let port = try await startServer(server, code: "123456")
        defer { server.stop() }

        let client = RemoteAudioEngine(clientName: "Intruder", connectTimeout: .seconds(5))
        client.connect(to: .hostPort(host: "127.0.0.1", port: port), hostName: "Test Mac", pairingCode: "654321")
        defer { client.disconnect() }

        #expect(await waitUntil {
            if case .failed = client.connectionState { true } else { false }
        })
        #expect(client.connectionState == .failed(host: "Test Mac", .wrongPairingCode))
        #expect(client.sessions.isEmpty)
        #expect(server.connectedClients.isEmpty)
    }

    private func startServer(_ server: RemoteServer, code: String) async throws -> NWEndpoint.Port {
        server.start(pairingCode: code, advertise: false)
        var port: UInt16 = 0
        _ = await waitUntil {
            if case .running(let p) = server.state { port = p; return true }
            return false
        }
        return try #require(NWEndpoint.Port(rawValue: port))
    }

    private func waitUntil(timeout: Duration = .seconds(5), _ condition: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return condition()
    }
}
