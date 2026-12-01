import SoundCore
import SoundRemote
import SoundUI
import SwiftUI
import UIKit

struct MixerView: View {
    let model: MobileModel
    @Environment(\.horizontalSizeClass) private var sizeClass

    private var store: SoundStore { model.store }
    private var hostName: String {
        if case .connected(let host) = model.engine.connectionState { host } else { "Mac" }
    }

    var body: some View {
        NavigationStack {
            Group {
                if sizeClass == .regular {
                    console
                } else {
                    list
                }
            }
            .navigationTitle(hostName)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Bağlantıyı kes", systemImage: "xmark.circle") { model.disconnect() }
                }
            }
            .safeAreaInset(edge: .bottom) {
                if let error = store.lastError {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote)
                        .padding(10)
                        .frame(maxWidth: .infinity)
                        .background(.orange.opacity(0.15))
                }
            }
        }
    }

    // MARK: iPhone

    private var list: some View {
        List {
            Section("Çıkış cihazları") {
                ForEach(store.devices) { device in
                    DeviceRow(device: device, store: store)
                }
            }
            Section("Uygulamalar") {
                if store.apps.isEmpty {
                    Text("Ses çalan uygulama yok").foregroundStyle(.secondary)
                }
                ForEach(store.apps) { row in
                    AppRowView(row: row, store: store) { appIcon(row.id) }
                }
            }
        }
    }

    // MARK: iPad

    private var console: some View {
        ScrollView(.horizontal) {
            HStack(alignment: .top, spacing: 12) {
                ForEach(store.devices) { device in
                    ChannelStrip(
                        title: device.name,
                        volume: device.volume ?? 1,
                        isMuted: device.isMuted,
                        isHighlighted: device.isDefault,
                        onVolume: { store.setVolume($0, forDevice: device.uid) },
                        onMute: { store.setMuted($0, forDevice: device.uid) },
                        icon: {
                            Image(systemName: device.transport.symbolName)
                                .font(.title2)
                                .foregroundStyle(.tint)
                        },
                        accessory: {
                            if device.isDefault {
                                Text("Varsayılan").font(.caption2).foregroundStyle(.tint)
                            } else {
                                Button("Varsayılan yap") { store.makeDefault(device.uid) }
                                    .font(.caption2)
                            }
                        }
                    )
                }

                if !store.devices.isEmpty && !store.apps.isEmpty {
                    Divider().padding(.vertical)
                }

                ForEach(store.apps) { row in
                    ChannelStrip(
                        title: row.session.name,
                        volume: row.settings.volume,
                        isMuted: row.settings.isMuted,
                        onVolume: { store.setVolume($0, forApp: row.id) },
                        onMute: { store.setMuted($0, forApp: row.id) },
                        icon: { appIcon(row.id) },
                        accessory: { RouteMenu(row: row, store: store).font(.caption2) }
                    )
                }
            }
            .padding()
            .frame(minHeight: 420)
        }
        .scrollBounceBehavior(.basedOnSize)
    }

    @ViewBuilder
    private func appIcon(_ bundleID: String) -> some View {
        if let data = model.engine.icons[bundleID], let image = UIImage(data: data) {
            Image(uiImage: image).resizable().interpolation(.high)
        } else {
            Image(systemName: "app.fill").resizable().foregroundStyle(.secondary)
        }
    }
}
