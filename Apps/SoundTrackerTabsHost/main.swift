// SoundTracker native messaging host.
//
// A Chromium browser starts this process for the SoundTracker Tabs extension and talks to
// it over stdin/stdout: each message is UTF-8 JSON behind a 4-byte little-endian length.
// The host relays those frames, unchanged, to the SoundTracker app over a Unix socket and
// relays the app's frames back. The first frame it sends the app says which process
// started it, so the app can attach the tabs to the right browser.
//
// The host outlives the app: when SoundTracker isn't running it keeps the latest tab list
// and retries the socket every couple of seconds.

import Darwin
import Foundation

let socketPath = ProcessInfo.processInfo.environment["SOUNDTRACKER_TABS_SOCKET"]
    ?? FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/SoundTracker/tabs.sock").path
let maxFrameLength = 1 << 20

final class Relay: @unchecked Sendable {
    private let lock = NSLock()
    private var socketFD: Int32 = -1
    /// Last frame from the extension; replayed when the app (re)connects.
    private var lastExtensionFrame: Data?

    // MARK: Extension → app

    func fromExtension(_ frame: Data) {
        lock.lock()
        defer { lock.unlock() }
        lastExtensionFrame = frame
        if socketFD >= 0, !writeAll(socketFD, frame) { closeSocketLocked() }
    }

    // MARK: App connection

    func runSocketLoop() -> Never {
        while true {
            if let fd = connectToApp() {
                lock.lock()
                socketFD = fd
                var ok = writeAll(fd, encodeFrame(helloPayload()))
                if ok, let frame = lastExtensionFrame { ok = writeAll(fd, frame) }
                if !ok { closeSocketLocked() }
                lock.unlock()
                if ok { pumpAppToExtension(fd) }
                lock.lock()
                if socketFD == fd { closeSocketLocked() }
                lock.unlock()
            }
            sleep(2)
        }
    }

    private func pumpAppToExtension(_ fd: Int32) {
        while let frame = readFrame(fd) {
            stdoutLock.lock()
            let ok = writeAll(STDOUT_FILENO, frame)
            stdoutLock.unlock()
            if !ok { exit(0) } // browser went away
        }
    }

    private func closeSocketLocked() {
        if socketFD >= 0 { close(socketFD) }
        socketFD = -1
    }

    private func helloPayload() -> Data {
        Data(#"{"type":"hello","ppid":\#(getppid())}"#.utf8)
    }
}

let stdoutLock = NSLock()

func connectToApp() -> Int32? {
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { return nil }
    var noSigPipe: Int32 = 1
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
    var address = sockaddr_un()
    address.sun_family = sa_family_t(AF_UNIX)
    let path = Array(socketPath.utf8)
    guard path.count < MemoryLayout.size(ofValue: address.sun_path) else {
        close(fd)
        return nil
    }
    withUnsafeMutableBytes(of: &address.sun_path) { raw in
        raw.copyBytes(from: path)
        raw[path.count] = 0
    }
    let result = withUnsafePointer(to: &address) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
        }
    }
    guard result == 0 else {
        close(fd)
        return nil
    }
    return fd
}

// MARK: Framing

func encodeFrame(_ payload: Data) -> Data {
    var length = UInt32(payload.count).littleEndian
    var frame = Data(bytes: &length, count: 4)
    frame.append(payload)
    return frame
}

/// Reads one whole frame (length prefix included), or `nil` on EOF / error.
func readFrame(_ fd: Int32) -> Data? {
    guard let header = readExactly(fd, 4) else { return nil }
    let length = Int(header[0]) | Int(header[1]) << 8 | Int(header[2]) << 16 | Int(header[3]) << 24
    guard length <= maxFrameLength else { return nil }
    guard let payload = readExactly(fd, length) else { return nil }
    return header + payload
}

func readExactly(_ fd: Int32, _ count: Int) -> Data? {
    var data = Data(count: count)
    var offset = 0
    while offset < count {
        let n = data.withUnsafeMutableBytes { read(fd, $0.baseAddress! + offset, count - offset) }
        if n > 0 {
            offset += n
        } else if n < 0 && errno == EINTR {
            continue
        } else {
            return nil
        }
    }
    return data
}

func writeAll(_ fd: Int32, _ data: Data) -> Bool {
    data.withUnsafeBytes { raw in
        var offset = 0
        while offset < raw.count {
            let n = write(fd, raw.baseAddress! + offset, raw.count - offset)
            if n > 0 {
                offset += n
            } else if n < 0 && errno == EINTR {
                continue
            } else {
                return false
            }
        }
        return true
    }
}

// MARK: Main

signal(SIGPIPE, SIG_IGN)
let relay = Relay()
Thread.detachNewThread { relay.runSocketLoop() }

// stdin closes when the browser disconnects the port or quits.
while let frame = readFrame(STDIN_FILENO) {
    relay.fromExtension(frame)
}
exit(0)
