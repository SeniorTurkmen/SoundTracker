import SoundCore
import SoundRemote
import SwiftUI
import UIKit

@MainActor
@Observable
final class MobileModel {
    let engine: RemoteAudioEngine
    let store: SoundStore
    let browser = RemoteBrowser()
    let pairing = PairingStore()
    /// Auto-connect to the last Mac happens only once per launch; after a manual
    /// disconnect the user picks a Mac explicitly.
    var didAutoConnect = false

    init() {
        engine = RemoteAudioEngine(clientName: UIDevice.current.model)
        store = SoundStore(engine: engine, repository: engine.settingsRepository)
    }

    func connect(to host: RemoteBrowser.Host, code: String) {
        pairing.save(code: code, for: host.name)
        engine.connect(to: host.endpoint, hostName: host.name, pairingCode: code)
    }

    func disconnect() {
        engine.disconnect()
    }
}

@main
struct SoundTrackerMobileApp: App {
    @State private var model = MobileModel()

    var body: some Scene {
        WindowGroup {
            RootView(model: model)
        }
    }
}

struct RootView: View {
    let model: MobileModel
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        Group {
            if model.engine.isConnected {
                MixerView(model: model)
            } else {
                ConnectView(model: model)
            }
        }
        .animation(.default, value: model.engine.isConnected)
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active:
                model.browser.start()
                model.engine.start()
            case .background:
                // iOS suspends sockets in the background; reconnect on return.
                model.engine.stop()
                model.browser.stop()
            default:
                break
            }
        }
    }
}
