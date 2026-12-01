#if os(macOS)
import CoreAudio
import Foundation

public struct CoreAudioError: Error, CustomStringConvertible, Sendable {
    public let status: OSStatus
    public let operation: String

    public init(_ status: OSStatus, _ operation: String) {
        self.status = status
        self.operation = operation
    }

    public var description: String {
        "\(operation) başarısız (OSStatus \(status) \(fourCC))"
    }

    private var fourCC: String {
        let bytes = withUnsafeBytes(of: UInt32(bitPattern: status).bigEndian) { Array($0) }
        guard bytes.allSatisfy({ $0 >= 32 && $0 < 127 }) else { return "" }
        return "'" + String(decoding: bytes, as: UTF8.self) + "'"
    }
}

@inline(__always)
func check(_ status: OSStatus, _ operation: @autoclosure () -> String) throws {
    guard status == noErr else { throw CoreAudioError(status, operation()) }
}

extension AudioObjectPropertyAddress {
    init(_ selector: AudioObjectPropertySelector,
         _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
         _ element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain) {
        self.init(mSelector: selector, mScope: scope, mElement: element)
    }
}

extension AudioObjectID {
    static let system = AudioObjectID(kAudioObjectSystemObject)
    static let unknown = AudioObjectID(kAudioObjectUnknown)

    func has(_ address: AudioObjectPropertyAddress) -> Bool {
        var address = address
        return AudioObjectHasProperty(self, &address)
    }

    func isSettable(_ address: AudioObjectPropertyAddress) -> Bool {
        var address = address
        var settable: DarwinBoolean = false
        guard AudioObjectIsPropertySettable(self, &address, &settable) == noErr else { return false }
        return settable.boolValue
    }

    /// Reads a fixed-size (POD) property.
    func read<T: BitwiseCopyable>(_ address: AudioObjectPropertyAddress, initial: T) throws -> T {
        var address = address
        var value = initial
        var size = UInt32(MemoryLayout<T>.size)
        try check(AudioObjectGetPropertyData(self, &address, 0, nil, &size, &value),
                  "read \(address.mSelector) on \(self)")
        return value
    }

    func readArray<T: BitwiseCopyable>(_ address: AudioObjectPropertyAddress, of _: T.Type) throws -> [T] {
        var address = address
        var size: UInt32 = 0
        try check(AudioObjectGetPropertyDataSize(self, &address, 0, nil, &size),
                  "size \(address.mSelector) on \(self)")
        let count = Int(size) / MemoryLayout<T>.stride
        guard count > 0 else { return [] }
        return try [T](unsafeUninitializedCapacity: count) { buffer, initialized in
            var ioSize = size
            try check(AudioObjectGetPropertyData(self, &address, 0, nil, &ioSize, buffer.baseAddress!),
                      "read array \(address.mSelector) on \(self)")
            initialized = Int(ioSize) / MemoryLayout<T>.stride
        }
    }

    /// Reads a CFString property (Core Audio returns it retained).
    func readString(_ address: AudioObjectPropertyAddress) throws -> String {
        var address = address
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        try check(AudioObjectGetPropertyData(self, &address, 0, nil, &size, &value),
                  "read string \(address.mSelector) on \(self)")
        return (value?.takeRetainedValue() as String?) ?? ""
    }

    func write<T: BitwiseCopyable>(_ address: AudioObjectPropertyAddress, _ value: T) throws {
        var address = address
        var value = value
        try check(AudioObjectSetPropertyData(self, &address, 0, nil, UInt32(MemoryLayout<T>.size), &value),
                  "write \(address.mSelector) on \(self)")
    }
}

// MARK: - Device helpers

extension AudioObjectID {
    var deviceUID: String? { try? readString(.init(kAudioDevicePropertyDeviceUID)) }
    var objectName: String? { try? readString(.init(kAudioObjectPropertyName)) }

    func streamCount(scope: AudioObjectPropertyScope) -> Int {
        (try? readArray(.init(kAudioDevicePropertyStreams, scope), of: AudioStreamID.self).count) ?? 0
    }

    var transportType: UInt32 {
        (try? read(.init(kAudioDevicePropertyTransportType), initial: UInt32(0))) ?? 0
    }

    static func device(forUID uid: String) -> AudioObjectID? {
        var address = AudioObjectPropertyAddress(kAudioHardwarePropertyTranslateUIDToDevice)
        var cfUID = uid as CFString
        var deviceID = AudioObjectID.unknown
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = withUnsafeMutablePointer(to: &cfUID) { uidPtr in
            AudioObjectGetPropertyData(.system, &address,
                                       UInt32(MemoryLayout<CFString>.size), uidPtr,
                                       &size, &deviceID)
        }
        guard status == noErr, deviceID != .unknown else { return nil }
        return deviceID
    }

    static var defaultOutputDevice: AudioObjectID? {
        let id = try? AudioObjectID.system.read(.init(kAudioHardwarePropertyDefaultOutputDevice),
                                               initial: AudioObjectID.unknown)
        return id == .unknown ? nil : id
    }
}
#endif
