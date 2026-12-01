#if os(macOS)
import AppKit
import CoreAudio
import Darwin
import Foundation

/// A Core Audio process object resolved to the user-facing app that owns it.
struct AudioProcess: Hashable {
    let objectID: AudioObjectID
    let pid: pid_t
    let isRunningOutput: Bool
    /// Capturing (e.g. the microphone side of a call).
    let isRunningInput: Bool
    /// Bundle ID of the owning *regular* app (helpers are mapped to their parent app).
    let appBundleID: String
    let appName: String
}

enum ProcessService {
    static func processObjectIDs() -> [AudioObjectID] {
        (try? AudioObjectID.system.readArray(.init(kAudioHardwarePropertyProcessObjectList),
                                             of: AudioObjectID.self)) ?? []
    }

    static func audioProcesses(excludingPID ownPID: pid_t = getpid()) -> [AudioProcess] {
        processObjectIDs().compactMap { objectID in
            guard let pid = try? objectID.read(.init(kAudioProcessPropertyPID), initial: pid_t(-1)),
                  pid > 0, pid != ownPID,
                  let app = owningApp(of: pid),
                  let bundleID = app.bundleIdentifier,
                  app.processIdentifier != ownPID
            else { return nil }
            let state = runState(of: objectID)
            return AudioProcess(
                objectID: objectID,
                pid: pid,
                isRunningOutput: state.output,
                isRunningInput: state.input,
                appBundleID: bundleID,
                appName: app.localizedName ?? bundleID
            )
        }
    }

    static func runState(of objectID: AudioObjectID) -> (output: Bool, input: Bool) {
        let output = (try? objectID.read(.init(kAudioProcessPropertyIsRunningOutput), initial: UInt32(0))) ?? 0
        let input = (try? objectID.read(.init(kAudioProcessPropertyIsRunningInput), initial: UInt32(0))) ?? 0
        return (output != 0, input != 0)
    }

    /// Cheap fingerprint of every process object's run state, used by the polling fallback.
    static func runStateSignature() -> [AudioObjectID: UInt8] {
        var signature: [AudioObjectID: UInt8] = [:]
        for objectID in processObjectIDs() {
            let state = runState(of: objectID)
            signature[objectID] = (state.output ? 1 : 0) | (state.input ? 2 : 0)
        }
        return signature
    }

    /// Maps a (possibly helper / XPC) process to the regular app the user sees.
    /// Order: the process itself → its "responsible" process → its parent chain.
    static func owningApp(of pid: pid_t) -> NSRunningApplication? {
        var candidates: [pid_t] = [pid]
        if let responsible = responsiblePID(for: pid), responsible > 1 { candidates.append(responsible) }
        var current = pid
        for _ in 0..<6 {
            guard let parent = parentPID(of: current), parent > 1 else { break }
            candidates.append(parent)
            current = parent
        }
        for candidate in candidates {
            if let app = NSRunningApplication(processIdentifier: candidate),
               app.activationPolicy == .regular,
               app.bundleIdentifier != nil {
                return app
            }
        }
        return nil
    }

    static func parentPID(of pid: pid_t) -> pid_t? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, u_int(mib.count), &info, &size, nil, 0) == 0, size > 0 else { return nil }
        return info.kp_eproc.e_ppid
    }

    // `responsibility_get_pid_responsible_for_pid` is private libsystem SPI. It is what maps
    // WebKit/Chromium XPC helpers back to Safari/Chrome. Fine for Developer ID distribution.
    private typealias ResponsibleFn = @convention(c) (pid_t) -> pid_t
    private static let responsibleFn: ResponsibleFn? = {
        guard let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), // RTLD_DEFAULT
                              "responsibility_get_pid_responsible_for_pid") else { return nil }
        return unsafeBitCast(sym, to: ResponsibleFn.self)
    }()

    static func responsiblePID(for pid: pid_t) -> pid_t? {
        guard let fn = responsibleFn else { return nil }
        let result = fn(pid)
        return result > 0 ? result : nil
    }
}
#endif
