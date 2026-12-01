#if os(macOS)
import AudioToolbox
import CoreAudio
import Foundation
import SoundCore

/// Reads and controls hardware output devices.
enum DeviceService {
    /// Prefix of aggregate devices we create; they are hidden from the device list.
    static let aggregateUIDPrefix = "com.soundtracker.aggregate."

    static func outputDevices() -> [(id: AudioObjectID, device: AudioDevice)] {
        let ids = (try? AudioObjectID.system.readArray(.init(kAudioHardwarePropertyDevices),
                                                       of: AudioObjectID.self)) ?? []
        let defaultID = AudioObjectID.defaultOutputDevice
        return ids.compactMap { id in
            guard id.streamCount(scope: kAudioObjectPropertyScopeOutput) > 0,
                  let uid = id.deviceUID,
                  !uid.hasPrefix(aggregateUIDPrefix),
                  !uid.hasPrefix("CADefaultDeviceAggregate")
            else { return nil }
            let device = AudioDevice(
                uid: uid,
                name: id.objectName ?? uid,
                transport: transport(id.transportType),
                isDefault: id == defaultID,
                volume: volume(of: id),
                isMuted: isMuted(id)
            )
            return (id, device)
        }
    }

    // MARK: Volume

    private static let virtualMain = AudioObjectPropertyAddress(
        kAudioHardwareServiceDeviceProperty_VirtualMainVolume, kAudioObjectPropertyScopeOutput)

    private static func scalar(_ element: AudioObjectPropertyElement) -> AudioObjectPropertyAddress {
        .init(kAudioDevicePropertyVolumeScalar, kAudioObjectPropertyScopeOutput, element)
    }

    private static let mute = AudioObjectPropertyAddress(kAudioDevicePropertyMute, kAudioObjectPropertyScopeOutput)

    static func volume(of id: AudioObjectID) -> Float? {
        if id.has(virtualMain) { return try? id.read(virtualMain, initial: Float32(0)) }
        if id.has(scalar(kAudioObjectPropertyElementMain)) {
            return try? id.read(scalar(kAudioObjectPropertyElementMain), initial: Float32(0))
        }
        let channels = [1, 2].map { scalar(AudioObjectPropertyElement($0)) }.filter(id.has)
        let values = channels.compactMap { try? id.read($0, initial: Float32(0)) }
        return values.isEmpty ? nil : values.reduce(0, +) / Float(values.count)
    }

    static func setVolume(_ volume: Float, of id: AudioObjectID) throws {
        let value = Float32(max(0, min(1, volume)))
        if id.isSettable(virtualMain) { return try id.write(virtualMain, value) }
        if id.isSettable(scalar(kAudioObjectPropertyElementMain)) {
            return try id.write(scalar(kAudioObjectPropertyElementMain), value)
        }
        let channels = [1, 2].map { scalar(AudioObjectPropertyElement($0)) }.filter(id.isSettable)
        guard !channels.isEmpty else {
            throw CoreAudioError(kAudioHardwareUnknownPropertyError, "Bu cihazın ses seviyesi değiştirilemiyor")
        }
        for address in channels { try id.write(address, value) }
    }

    static func isMuted(_ id: AudioObjectID) -> Bool {
        guard id.has(mute) else { return false }
        return ((try? id.read(mute, initial: UInt32(0))) ?? 0) != 0
    }

    static func setMuted(_ muted: Bool, of id: AudioObjectID) throws {
        guard id.isSettable(mute) else {
            throw CoreAudioError(kAudioHardwareUnknownPropertyError, "Bu cihaz sessize alınamıyor")
        }
        try id.write(mute, UInt32(muted ? 1 : 0))
    }

    static func setDefaultOutput(_ id: AudioObjectID) throws {
        try AudioObjectID.system.write(.init(kAudioHardwarePropertyDefaultOutputDevice), id)
        // Keep system sounds (alerts) on the same device, like System Settings does.
        try? AudioObjectID.system.write(.init(kAudioHardwarePropertyDefaultSystemOutputDevice), id)
    }

    /// Selectors observed per device to keep the UI in sync with external changes.
    static let observedDeviceSelectors: [AudioObjectPropertySelector] = [
        kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
        kAudioDevicePropertyVolumeScalar,
        kAudioDevicePropertyMute,
    ]

    private static func transport(_ raw: UInt32) -> AudioDevice.Transport {
        switch raw {
        case kAudioDeviceTransportTypeBuiltIn: .builtIn
        case kAudioDeviceTransportTypeUSB: .usb
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE: .bluetooth
        case kAudioDeviceTransportTypeHDMI: .hdmi
        case kAudioDeviceTransportTypeDisplayPort: .displayPort
        case kAudioDeviceTransportTypeAirPlay: .airPlay
        case kAudioDeviceTransportTypeVirtual: .virtual
        case kAudioDeviceTransportTypeAggregate, kAudioDeviceTransportTypeAutoAggregate: .aggregate
        default: .unknown
        }
    }
}
#endif
