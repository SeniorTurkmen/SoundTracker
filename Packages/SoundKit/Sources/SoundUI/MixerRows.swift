import SwiftUI
import SoundCore

public struct DeviceRow: View {
    let device: AudioDevice
    let store: SoundStore

    public init(device: AudioDevice, store: SoundStore) {
        self.device = device
        self.store = store
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button { store.makeDefault(device.uid) } label: {
                HStack(spacing: 6) {
                    Image(systemName: device.transport.symbolName).frame(width: 18)
                    Text(device.name).lineLimit(1)
                    Spacer()
                    if device.isDefault {
                        Image(systemName: "checkmark").foregroundStyle(.tint)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(device.isDefault ? "Varsayılan çıkış" : "Varsayılan çıkış yap")

            if let volume = device.volume {
                VolumeControl(
                    volume: volume,
                    isMuted: device.isMuted,
                    onVolume: { store.setVolume($0, forDevice: device.uid) },
                    onMute: { store.setMuted($0, forDevice: device.uid) }
                )
                .padding(.leading, 24)
            }
        }
    }
}

public struct AppRowView<Icon: View>: View {
    let row: SoundStore.AppRow
    let store: SoundStore
    let icon: Icon

    public init(row: SoundStore.AppRow, store: SoundStore, @ViewBuilder icon: () -> Icon) {
        self.row = row
        self.store = store
        self.icon = icon()
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                icon.frame(width: 18, height: 18)
                Text(row.session.name).lineLimit(1)
                if row.session.isPlaying {
                    Image(systemName: "waveform")
                        .font(.caption2)
                        .foregroundStyle(.tint)
                        .symbolEffect(.variableColor.iterative, options: .repeating)
                        .accessibilityLabel("Çalıyor")
                }
                Spacer()
                routeMenu
            }
            VolumeControl(
                volume: row.settings.volume,
                isMuted: row.settings.isMuted,
                onVolume: { store.setVolume($0, forApp: row.session.bundleID) },
                onMute: { store.setMuted($0, forApp: row.session.bundleID) }
            )
            .padding(.leading, 24)
        }
        .contextMenu {
            Button("Varsayılana sıfırla") { store.reset(row.session.bundleID) }
        }
    }

    private var routeMenu: some View {
        RouteMenu(row: row, store: store)
    }
}

/// Output-device picker for one app. Used by the row (macOS, iPhone) and the channel strip (iPad).
public struct RouteMenu: View {
    let row: SoundStore.AppRow
    let store: SoundStore

    public init(row: SoundStore.AppRow, store: SoundStore) {
        self.row = row
        self.store = store
    }

    public var body: some View {
        Menu {
            Picker("Çıkış", selection: Binding(
                get: { row.settings.outputDeviceUID },
                set: { store.route(row.session.bundleID, to: $0) }
            )) {
                Text("Sistem varsayılanı").tag(String?.none)
                Divider()
                ForEach(store.devices) { device in
                    Label(device.name, systemImage: device.transport.symbolName).tag(Optional(device.uid))
                }
            }
            .pickerStyle(.inline)
        } label: {
            HStack(spacing: 3) {
                if row.isRouteUnavailable {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                }
                Text(routeTitle).lineLimit(1)
            }
            .font(.caption)
        }
        #if os(macOS)
        .menuStyle(.borderlessButton)
        #endif
        .fixedSize()
        .help(row.isRouteUnavailable ? "Seçilen cihaz bağlı değil, sistem varsayılanı kullanılıyor" : "Çıkış cihazı")
    }

    private var routeTitle: String {
        guard let uid = row.settings.outputDeviceUID else { return "Varsayılan" }
        return store.devices.first(where: { $0.uid == uid })?.name ?? "Bağlı değil"
    }
}
