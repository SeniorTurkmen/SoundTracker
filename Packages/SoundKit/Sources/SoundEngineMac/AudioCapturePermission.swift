#if os(macOS)
import Foundation

/// "System Audio Recording" (kTCCServiceAudioCapture) permission required by process taps.
///
/// There is no public API to query it, so this uses TCC SPI (as Apple's own sample
/// apps and AudioCap do). Acceptable for Developer ID distribution. If the SPI is
/// missing, status is `.unknown` and macOS prompts on first tap start instead.
public enum AudioCapturePermission {
    public enum Status: Sendable { case authorized, denied, unknown }

    private static var service: CFString { "kTCCServiceAudioCapture" as CFString }

    private typealias PreflightFn = @convention(c) (CFString, CFDictionary?) -> Int
    private typealias RequestFn = @convention(c) (CFString, CFDictionary?, @escaping @convention(block) (Bool) -> Void) -> Void

    private nonisolated(unsafe) static let tcc: UnsafeMutableRawPointer? =
        dlopen("/System/Library/PrivateFrameworks/TCC.framework/Versions/A/TCC", RTLD_NOW)

    public static var status: Status {
        guard let tcc, let sym = dlsym(tcc, "TCCAccessPreflight") else { return .unknown }
        let preflight = unsafeBitCast(sym, to: PreflightFn.self)
        switch preflight(service, nil) {
        case 0: return .authorized
        case 1: return .denied
        default: return .unknown
        }
    }

    public static func request() async -> Bool {
        guard let tcc, let sym = dlsym(tcc, "TCCAccessRequest") else { return false }
        let request = unsafeBitCast(sym, to: RequestFn.self)
        return await withCheckedContinuation { continuation in
            request(service, nil) { granted in continuation.resume(returning: granted) }
        }
    }

    public static let settingsURL = URL(
        string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AudioCapture")!
}
#endif
