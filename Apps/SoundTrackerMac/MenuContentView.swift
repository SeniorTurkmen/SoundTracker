import AppKit
import ServiceManagement
import SoundCore
import SoundEngineMac
import SoundRemote
import SoundUI
import SwiftUI

struct MenuContentView: View {
    let store: SoundStore
    let remote: RemoteControl
    @State private var permission = AudioCapturePermission.status
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header

            if permission == .denied {
                permissionBanner
            }

            section("Çıkış Cihazları") {
                ForEach(store.devices) { device in
                    DeviceRow(device: device, store: store)
                }
            }

            Divider()

            section("Uygulamalar") {
                if store.apps.isEmpty {
                    Text("Ses çalan bir uygulama yok.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(store.apps) { row in
                        AppRowView(row: row, store: store) {
                            AppIcon(bundleID: row.session.bundleID)
                        }
                    }
                }
            }

            if let error = store.lastError {
                Label(error, systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .lineLimit(3)
                    .textSelection(.enabled)
            }

            Divider()
            remoteSection

            Divider()
            footer
        }
        .padding(14)
        .frame(width: 340)
        .onAppear { permission = AudioCapturePermission.status }
    }

    private var header: some View {
        HStack {
            Text("SoundTracker").font(.headline)
            Spacer()
            if let device = store.defaultDevice {
                Text(device.name)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
    }

    private var permissionBanner: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("Sistem sesi kaydı izni gerekli", systemImage: "lock.fill")
                .font(.callout.weight(.semibold))
            Text("Uygulama bazlı ses ve yönlendirme için Gizlilik ve Güvenlik > Ses Kaydı bölümünden izin ver.")
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack {
                Button("İzin iste") {
                    Task {
                        _ = await AudioCapturePermission.request()
                        permission = AudioCapturePermission.status
                    }
                }
                Button("Ayarları aç") { NSWorkspace.shared.open(AudioCapturePermission.settingsURL) }
            }
            .controlSize(.small)
        }
        .padding(8)
        .background(.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
    }

    private var remoteSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle(isOn: Binding(get: { remote.isEnabled }, set: { remote.setEnabled($0) })) {
                Label("iPhone / iPad'den kontrol", systemImage: "iphone.and.arrow.forward")
            }
            .toggleStyle(.switch)
            .controlSize(.small)

            if remote.isEnabled {
                HStack(alignment: .firstTextBaseline) {
                    Text("Eşleştirme kodu").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Text(remote.pairingCode.chunked)
                        .font(.system(.title3, design: .monospaced).weight(.semibold))
                        .textSelection(.enabled)
                    Button { remote.regenerateCode() } label: { Image(systemName: "arrow.clockwise") }
                        .buttonStyle(.plain)
                        .help("Yeni kod oluştur (bağlı cihazların bağlantısı kesilir)")
                }
                remoteStatus.font(.caption)
            }
        }
    }

    @ViewBuilder
    private var remoteStatus: some View {
        switch remote.server.state {
        case .running:
            let clients = remote.server.connectedClients
            if clients.isEmpty {
                Text("Bağlantı bekleniyor…").foregroundStyle(.secondary)
            } else {
                Label(clients.joined(separator: ", "), systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                    .lineLimit(1)
            }
        case .failed(let message):
            Label(message, systemImage: "exclamationmark.triangle").foregroundStyle(.orange).lineLimit(2)
        case .stopped:
            EmptyView()
        }
    }

    private var footer: some View {
        HStack {
            Toggle("Girişte başlat", isOn: Binding(
                get: { launchAtLogin },
                set: { setLaunchAtLogin($0) }
            ))
            .toggleStyle(.checkbox)
            .font(.callout)
            Spacer()
            Button { BrowserExtension.revealInFinder() } label: {
                Image(systemName: "puzzlepiece.extension")
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .help("Tarayıcı sekmelerini kontrol etmek için eklenti klasörünü göster (Chrome, Comet ve diğer Chromium tarayıcılar)")
            Button("Çık") {
                store.stop()
                NSApp.terminate(nil)
            }
            .keyboardShortcut("q")
        }
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .textCase(.uppercase)
            content()
        }
    }

    private func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            NSLog("SoundTracker launch-at-login error: \(error)")
        }
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }
}

private struct AppIcon: View {
    let bundleID: String

    var body: some View {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                .resizable()
        } else {
            Image(systemName: "app")
        }
    }
}

private extension String {
    /// "123456" → "123 456"
    var chunked: String {
        count == 6 ? "\(prefix(3)) \(suffix(3))" : self
    }
}
