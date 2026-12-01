import SoundCore
import SoundEngineMac
import SwiftUI

@MainActor
final class AppModel {
    let store: SoundStore
    let remote: RemoteControl

    init() {
        store = SoundStore(engine: MacAudioEngine(), repository: UserDefaultsSettingsRepository())
        store.start()
        remote = RemoteControl(store: store)
    }
}

@main
struct SoundTrackerApp: App {
    @State private var model = AppModel()

    var body: some Scene {
        MenuBarExtra {
            MenuContentView(store: model.store, remote: model.remote)
        } label: {
            Image(systemName: "slider.vertical.3")
                .accessibilityLabel("SoundTracker")
        }
        .menuBarExtraStyle(.window)
    }
}
