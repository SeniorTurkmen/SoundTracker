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
    @AppStorage private var isExpanded: Bool

    public init(row: SoundStore.AppRow, store: SoundStore, @ViewBuilder icon: () -> Icon) {
        self.row = row
        self.store = store
        self.icon = icon()
        _isExpanded = AppStorage(wrappedValue: false, SourcesDisclosure.storageKey(row.session.bundleID))
    }

    /// An app with more than one sound source (browser tabs) folds them away.
    private var isCollapsible: Bool { row.session.tabs.count > 1 }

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
                if isCollapsible {
                    SourcesDisclosure(count: row.session.tabs.count, isExpanded: $isExpanded)
                }
                routeMenu
            }
            VolumeControl(
                volume: row.settings.volume,
                isMuted: row.settings.isMuted,
                onVolume: { store.setVolume($0, forApp: row.session.bundleID) },
                onMute: { store.setMuted($0, forApp: row.session.bundleID) }
            )
            .padding(.leading, 24)
            if !row.session.tabs.isEmpty && (!isCollapsible || isExpanded) {
                BrowserTabList(
                    tabs: row.session.tabs,
                    onMute: { store.setMuted($1, forTab: $0.id, inApp: row.session.bundleID) },
                    onVolume: { store.setVolume($1, forTab: $0.id, inApp: row.session.bundleID) }
                )
                .padding(.leading, 24)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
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

/// Shows or hides an app's sound sources (its browser tabs): "3 sekme ⌄".
/// The choice is remembered per app.
public struct SourcesDisclosure: View {
    let count: Int
    @Binding var isExpanded: Bool

    public init(count: Int, isExpanded: Binding<Bool>) {
        self.count = count
        _isExpanded = isExpanded
    }

    public static func storageKey(_ bundleID: String) -> String {
        "sourcesExpanded." + bundleID
    }

    public var body: some View {
        Button {
            withAnimation(.snappy(duration: 0.2)) { isExpanded.toggle() }
        } label: {
            HStack(spacing: 3) {
                Text("\(count) sekme")
                Image(systemName: "chevron.down")
                    .rotationEffect(.degrees(isExpanded ? 0 : -90))
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(.quaternary.opacity(0.6), in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(count) sekme")
        .accessibilityValue(isExpanded ? "Açık" : "Kapalı")
        .accessibilityHint(isExpanded ? "Sekmeleri gizler" : "Sekmeleri gösterir")
        #if os(macOS)
        .help(isExpanded ? "Sekmeleri gizle" : "Sekmeleri göster")
        #endif
    }
}

/// Browser tabs that play audio, each with a mute button and a volume slider.
public struct BrowserTabList: View {
    let tabs: [BrowserTab]
    let onMute: (BrowserTab, Bool) -> Void
    let onVolume: (BrowserTab, Float) -> Void

    public init(
        tabs: [BrowserTab],
        onMute: @escaping (BrowserTab, Bool) -> Void,
        onVolume: @escaping (BrowserTab, Float) -> Void
    ) {
        self.tabs = tabs
        self.onMute = onMute
        self.onVolume = onVolume
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(tabs) { tab in
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 4) {
                        Text(tab.title).lineLimit(1)
                        if !tab.host.isEmpty {
                            Text("· \(tab.host)").foregroundStyle(.secondary).lineLimit(1).layoutPriority(-1)
                        }
                    }
                    .font(.caption)
                    .opacity(tab.isMuted ? 0.6 : 1)
                    #if os(macOS)
                    .help(tab.host.isEmpty ? tab.title : "\(tab.title)\n\(tab.host)")
                    #endif

                    VolumeControl(
                        volume: tab.volume,
                        isMuted: tab.isMuted,
                        onVolume: { onVolume(tab, $0) },
                        onMute: { onMute(tab, $0) }
                    )
                }
                .accessibilityElement(children: .contain)
                .accessibilityLabel(tab.title)
            }
        }
    }
}
