import AppKit
import Observation
import SoundCore
import SoundRemote

/// Mac side of the iPhone/iPad remote: on/off switch and pairing code, persisted in UserDefaults.
@MainActor
@Observable
final class RemoteControl {
    let server: RemoteServer
    private(set) var isEnabled: Bool
    private(set) var pairingCode: String

    private let defaults: UserDefaults
    private static let enabledKey = "remote.enabled"
    private static let codeKey = "remote.pairingCode"

    init(store: SoundStore, defaults: UserDefaults = .standard) {
        self.defaults = defaults
        server = RemoteServer(
            store: store,
            hostName: Host.current().localizedName ?? "Mac",
            iconProvider: AppIconRenderer.png(forBundleID:)
        )
        isEnabled = defaults.bool(forKey: Self.enabledKey)
        if let code = defaults.string(forKey: Self.codeKey) {
            pairingCode = code
        } else {
            pairingCode = RemoteProtocol.makePairingCode()
            defaults.set(pairingCode, forKey: Self.codeKey)
        }
        if isEnabled { server.start(pairingCode: pairingCode) }
    }

    func setEnabled(_ enabled: Bool) {
        isEnabled = enabled
        defaults.set(enabled, forKey: Self.enabledKey)
        if enabled { server.start(pairingCode: pairingCode) } else { server.stop() }
    }

    /// New code; connected devices are disconnected and must pair again.
    func regenerateCode() {
        pairingCode = RemoteProtocol.makePairingCode()
        defaults.set(pairingCode, forKey: Self.codeKey)
        if isEnabled { server.start(pairingCode: pairingCode) }
    }
}

enum AppIconRenderer {
    @MainActor
    static func png(forBundleID bundleID: String) -> Data? {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return nil }
        let icon = NSWorkspace.shared.icon(forFile: url.path)
        let side = 96
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        icon.draw(in: NSRect(x: 0, y: 0, width: side, height: side))
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .png, properties: [:])
    }
}
