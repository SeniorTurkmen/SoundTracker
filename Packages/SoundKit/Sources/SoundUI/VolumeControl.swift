import SwiftUI
import SoundCore

/// Mute button + slider. Shared between macOS menu bar and the future iPad mixer.
public struct VolumeControl: View {
    let volume: Float
    let isMuted: Bool
    let isEnabled: Bool
    let onVolume: (Float) -> Void
    let onMute: (Bool) -> Void

    public init(volume: Float, isMuted: Bool, isEnabled: Bool = true,
                onVolume: @escaping (Float) -> Void, onMute: @escaping (Bool) -> Void) {
        self.volume = volume
        self.isMuted = isMuted
        self.isEnabled = isEnabled
        self.onVolume = onVolume
        self.onMute = onMute
    }

    public var body: some View {
        HStack(spacing: 8) {
            Button { onMute(!isMuted) } label: {
                Image(systemName: Self.symbol(volume: volume, muted: isMuted))
                    .frame(width: 18)
                    .foregroundStyle(isMuted ? .secondary : .primary)
            }
            .buttonStyle(.plain)
            .help(isMuted ? "Sesi aç" : "Sessize al")
            .accessibilityLabel(isMuted ? "Sesi aç" : "Sessize al")

            Slider(value: Binding(get: { Double(volume) }, set: { onVolume(Float($0)) }), in: 0...1)
                .controlSize(.small)
                .opacity(isMuted ? 0.5 : 1)
                .accessibilityValue("%\(Int(volume * 100))")

            Text("\(Int((volume * 100).rounded()))")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 26, alignment: .trailing)
        }
        .disabled(!isEnabled)
    }

    static func symbol(volume: Float, muted: Bool) -> String {
        if muted || volume == 0 { return "speaker.slash.fill" }
        switch volume {
        case ..<0.34: return "speaker.wave.1.fill"
        case ..<0.67: return "speaker.wave.2.fill"
        default: return "speaker.wave.3.fill"
        }
    }
}

public extension AudioDevice.Transport {
    var symbolName: String {
        switch self {
        case .builtIn: "laptopcomputer"
        case .usb: "cable.connector"
        case .bluetooth: "headphones"
        case .hdmi, .displayPort: "tv"
        case .airPlay: "airplayaudio"
        case .virtual, .aggregate: "waveform"
        case .unknown: "hifispeaker"
        }
    }
}
