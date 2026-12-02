#if os(macOS)
import Foundation

/// Registers the SoundTracker native messaging host with Chromium-based browsers.
///
/// Each browser looks for `<name>.json` in `NativeMessagingHosts` inside its user data
/// directory. The manifest holds the host's absolute path, so it is rewritten on every
/// launch in case the app moved. Browsers that were never run (no data directory) are skipped.
public enum NativeHostInstaller {
    public static let hostName = "com.soundtracker.tabs"
    /// Derived from the public key in the extension's manifest.json, so it stays the same
    /// when the extension is loaded unpacked.
    public static let extensionID = "oleejppgeiclondcnjmopdhiaocanfnm"

    /// User data directories relative to `~/Library/Application Support`.
    public static let browserDataDirectories = [
        "Google/Chrome",
        "Google/Chrome Beta",
        "Google/Chrome Canary",
        "Chromium",
        "Comet", // Perplexity
        "Microsoft Edge",
        "BraveSoftware/Brave-Browser",
        "Vivaldi",
        "Arc/User Data",
        "com.operasoftware.Opera",
    ]

    /// - Returns: the manifest files written.
    @discardableResult
    public static func install(
        hostPath: String,
        applicationSupport: URL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support")
    ) -> [URL] {
        guard let manifest = try? manifestData(hostPath: hostPath) else { return [] }
        let fileManager = FileManager.default
        var written: [URL] = []
        for relative in browserDataDirectories {
            let dataDirectory = applicationSupport.appendingPathComponent(relative)
            guard fileManager.fileExists(atPath: dataDirectory.path) else { continue }
            let hostsDirectory = dataDirectory.appendingPathComponent("NativeMessagingHosts")
            let file = hostsDirectory.appendingPathComponent("\(hostName).json")
            if (try? Data(contentsOf: file)) == manifest {
                written.append(file)
                continue
            }
            do {
                try fileManager.createDirectory(at: hostsDirectory, withIntermediateDirectories: true)
                try manifest.write(to: file, options: .atomic)
                written.append(file)
            } catch {
                NSLog("SoundTracker: could not register native host for \(relative): \(error)")
            }
        }
        return written
    }

    static func manifestData(hostPath: String) throws -> Data {
        let manifest: [String: Any] = [
            "name": hostName,
            "description": "SoundTracker browser tab bridge",
            "path": hostPath,
            "type": "stdio",
            "allowed_origins": ["chrome-extension://\(extensionID)/"],
        ]
        return try JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    }
}
#endif
