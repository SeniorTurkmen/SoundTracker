#if os(macOS)
import CoreAudio
import Foundation
import Synchronization

/// Captures the audio of a set of processes, mutes the original, and re-plays it
/// with a gain onto a chosen output device.
///
///     app processes ──► process tap (mutedWhenTapped)
///                           │
///                           ▼
///              private aggregate device [output device + tap]
///                           │  IOProc: out = tap × gain
///                           ▼
///                     output device
///
/// If this object is destroyed (or the app crashes) the tap goes away and macOS
/// automatically restores the app's original audio path.
final class AppAudioTap: @unchecked Sendable {
    let processObjectIDs: Set<AudioObjectID>
    let outputDeviceUID: String

    private var tapID = AudioObjectID.unknown
    private var aggregateID = AudioObjectID.unknown
    private var ioProcID: AudioDeviceIOProcID?
    private let render: RenderState

    init(bundleID: String, processObjectIDs: Set<AudioObjectID>, outputDeviceUID: String, gain: Float) throws {
        self.processObjectIDs = processObjectIDs
        self.outputDeviceUID = outputDeviceUID
        guard let outputDevice = AudioObjectID.device(forUID: outputDeviceUID) else {
            throw CoreAudioError(kAudioHardwareBadDeviceError, "Çıkış cihazı bulunamadı (\(outputDeviceUID))")
        }
        // Aggregate input streams are ordered: sub-device inputs first, then taps.
        // Skip the output device's own inputs (e.g. a headset microphone).
        render = RenderState(
            gain: gain,
            inputBufferOffset: outputDevice.streamCount(scope: kAudioObjectPropertyScopeInput)
        )

        do {
            try createTap(bundleID: bundleID)
            try createAggregate(bundleID: bundleID)
            try startIO()
        } catch {
            invalidate()
            throw error
        }
    }

    deinit { invalidate() }

    func setGain(_ gain: Float) { render.setGain(gain) }

    // MARK: Setup

    private func createTap(bundleID: String) throws {
        let description = CATapDescription(stereoMixdownOfProcesses: processObjectIDs.sorted())
        description.uuid = UUID()
        description.name = "SoundTracker – \(bundleID)"
        description.isPrivate = true
        description.isExclusive = false
        description.muteBehavior = .mutedWhenTapped
        var id = AudioObjectID.unknown
        try check(AudioHardwareCreateProcessTap(description, &id), "Process tap oluşturma")
        tapID = id
    }

    private func createAggregate(bundleID: String) throws {
        let tapUID = try tapID.readString(.init(kAudioTapPropertyUID))
        let description: [String: Any] = [
            kAudioAggregateDeviceNameKey: "SoundTracker \(bundleID)",
            kAudioAggregateDeviceUIDKey: DeviceService.aggregateUIDPrefix + UUID().uuidString,
            kAudioAggregateDeviceMainSubDeviceKey: outputDeviceUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [
                [kAudioSubDeviceUIDKey: outputDeviceUID],
            ],
            kAudioAggregateDeviceTapListKey: [
                [
                    kAudioSubTapUIDKey: tapUID,
                    kAudioSubTapDriftCompensationKey: true,
                ],
            ],
        ]
        var id = AudioObjectID.unknown
        try check(AudioHardwareCreateAggregateDevice(description as CFDictionary, &id), "Aggregate cihaz oluşturma")
        aggregateID = id
    }

    private func startIO() throws {
        var procID: AudioDeviceIOProcID?
        // nil queue → called directly on the real-time HAL I/O thread.
        try check(AudioDeviceCreateIOProcIDWithBlock(&procID, aggregateID, nil, render.makeIOBlock()),
                  "IOProc oluşturma")
        ioProcID = procID
        try check(AudioDeviceStart(aggregateID, procID), "Ses akışını başlatma")
    }

    private func invalidate() {
        if aggregateID != .unknown, let ioProcID {
            AudioDeviceStop(aggregateID, ioProcID)
            AudioDeviceDestroyIOProcID(aggregateID, ioProcID)
        }
        ioProcID = nil
        if aggregateID != .unknown {
            AudioHardwareDestroyAggregateDevice(aggregateID)
            aggregateID = .unknown
        }
        if tapID != .unknown {
            AudioHardwareDestroyProcessTap(tapID)
            tapID = .unknown
        }
    }
}

/// State touched by the real-time thread. Kept separate so the IO block captures
/// nothing actor-isolated.
private final class RenderState: @unchecked Sendable {
    private let targetGainBits: Atomic<UInt32>
    /// Only accessed from the I/O thread.
    private var currentGain: Float
    private let inputBufferOffset: Int

    init(gain: Float, inputBufferOffset: Int) {
        targetGainBits = Atomic(gain.bitPattern)
        currentGain = gain
        self.inputBufferOffset = inputBufferOffset
    }

    func setGain(_ gain: Float) {
        targetGainBits.store(gain.bitPattern, ordering: .relaxed)
    }

    func makeIOBlock() -> AudioDeviceIOBlock {
        { [self] _, inputData, _, outputData, _ in
            let target = Float(bitPattern: targetGainBits.load(ordering: .relaxed))
            AudioMixer.render(
                input: inputData,
                inputBufferOffset: inputBufferOffset,
                output: outputData,
                startGain: currentGain,
                endGain: target
            )
            currentGain = target
        }
    }
}
#endif
