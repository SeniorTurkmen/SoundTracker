import SoundCore
import SwiftUI

/// Mixing-console style vertical strip (iPad / wide layouts).
public struct ChannelStrip<Icon: View, Accessory: View>: View {
    let title: String
    let volume: Float
    let isMuted: Bool
    let isHighlighted: Bool
    let onVolume: (Float) -> Void
    let onMute: (Bool) -> Void
    let icon: Icon
    let accessory: Accessory

    public init(
        title: String,
        volume: Float,
        isMuted: Bool,
        isHighlighted: Bool = false,
        onVolume: @escaping (Float) -> Void,
        onMute: @escaping (Bool) -> Void,
        @ViewBuilder icon: () -> Icon,
        @ViewBuilder accessory: () -> Accessory
    ) {
        self.title = title
        self.volume = volume
        self.isMuted = isMuted
        self.isHighlighted = isHighlighted
        self.onVolume = onVolume
        self.onMute = onMute
        self.icon = icon()
        self.accessory = accessory()
    }

    public var body: some View {
        VStack(spacing: 10) {
            icon.frame(width: 36, height: 36)
            Text(title)
                .font(.caption.weight(.medium))
                .lineLimit(2)
                .multilineTextAlignment(.center)
                .frame(height: 32)
            accessory.frame(height: 20)

            VerticalFader(value: volume, isDimmed: isMuted, onChange: onVolume)
                .accessibilityLabel(title)

            Text("\(Int((volume * 100).rounded()))")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)

            Button { onMute(!isMuted) } label: {
                Image(systemName: VolumeControl.symbol(volume: volume, muted: isMuted))
                    .frame(width: 44, height: 32)
            }
            .buttonStyle(.bordered)
            .tint(isMuted ? .red : nil)
            .accessibilityLabel(isMuted ? "Sesi aç" : "Sessize al")
        }
        .padding(12)
        .frame(width: 110)
        .frame(maxHeight: .infinity)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 14))
        .overlay {
            if isHighlighted {
                RoundedRectangle(cornerRadius: 14).strokeBorder(.tint, lineWidth: 2)
            }
        }
    }
}

/// Touch-friendly vertical slider. Drag anywhere on the track to set the level.
public struct VerticalFader: View {
    let value: Float
    let isDimmed: Bool
    let onChange: (Float) -> Void

    public init(value: Float, isDimmed: Bool = false, onChange: @escaping (Float) -> Void) {
        self.value = value
        self.isDimmed = isDimmed
        self.onChange = onChange
    }

    public var body: some View {
        GeometryReader { geo in
            let height = max(geo.size.height, 1)
            ZStack(alignment: .bottom) {
                Capsule().fill(.quaternary)
                Capsule()
                    .fill(.tint.opacity(isDimmed ? 0.35 : 1))
                    .frame(height: max(8, height * CGFloat(value)))
            }
            .frame(width: 28)
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0).onChanged { drag in
                    let level = 1 - drag.location.y / height
                    onChange(Float(min(1, max(0, level))))
                }
            )
        }
        .frame(minHeight: 120)
        .accessibilityElement()
        .accessibilityValue("%\(Int((value * 100).rounded()))")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: onChange(min(1, value + 0.05))
            case .decrement: onChange(max(0, value - 0.05))
            @unknown default: break
            }
        }
    }
}
