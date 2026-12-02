import AppKit
import SoundEngineMac

/// Setup for per-tab control in Chromium-based browsers (Chrome, Comet, Edge, Brave, …).
@MainActor
enum BrowserExtension {
    /// Where the unpacked extension is copied, so users load it from a stable path
    /// instead of from inside the app bundle.
    static var folder: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/SoundTracker/Browser Extension")
    }

    /// Registers the native host with every installed browser and refreshes the extension copy.
    static func install() {
        let hostPath = Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/SoundTrackerTabsHost").path
        if FileManager.default.isExecutableFile(atPath: hostPath) {
            NativeHostInstaller.install(hostPath: hostPath)
        }
        copyExtension()
    }

    static func revealInFinder() {
        copyExtension()
        NSWorkspace.shared.activateFileViewerSelecting([folder])
    }

    private static func copyExtension() {
        guard let source = Bundle.main.url(forResource: "Chromium", withExtension: nil) else { return }
        let fileManager = FileManager.default
        do {
            try fileManager.createDirectory(at: folder.deletingLastPathComponent(), withIntermediateDirectories: true)
            if fileManager.fileExists(atPath: folder.path) {
                try fileManager.removeItem(at: folder)
            }
            try fileManager.copyItem(at: source, to: folder)
        } catch {
            NSLog("SoundTracker: could not copy browser extension: \(error)")
        }
    }
}
