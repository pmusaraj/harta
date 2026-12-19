import SwiftUI

struct NavigationControlsBar: View {
    let model: NavigationModel
    let onEnd: () -> Void

    var body: some View {
        let hasEstimate = model.remaining != nil && !model.arrived

        VStack(spacing: 12) {
            if model.arrived {
                Button(action: onEnd) {
                    Label("Done", systemImage: "checkmark")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.capsule)
                .controlSize(.large)
                .tint(HartaColors.accent)
                .accessibilityIdentifier("navigation.end")
            } else {
                VStack(spacing: 2) {
                    if let remaining = model.remaining {
                        Text(remaining)
                            .font(.headline)
                            .monospacedDigit()
                    }
                    Text(model.destination.name)
                        .font(hasEstimate ? .subheadline : .headline)
                        .foregroundStyle(hasEstimate ? .secondary : .primary)
                        .lineLimit(2)
                        .multilineTextAlignment(.center)
                }

                HStack(spacing: 8) {
                    Button(action: model.toggleMute) {
                        Label(
                            model.isMuted ? "Unmute" : "Mute",
                            systemImage: model.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill"
                        )
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .frame(maxWidth: .infinity)
                    }
                    .accessibilityIdentifier("navigation.mute")

                    Button(action: model.recenter) {
                        Label("Recenter", systemImage: "location.fill")
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                            .frame(maxWidth: .infinity)
                    }

                    Button(role: .destructive, action: onEnd) {
                        Label("End", systemImage: "xmark")
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                            .frame(maxWidth: .infinity)
                    }
                    .tint(.red)
                    .accessibilityIdentifier("navigation.end")
                }
                .font(.subheadline.weight(.semibold))
                .labelStyle(.titleAndIcon)
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .controlSize(.regular)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 14)
        .glassEffect(.regular, in: .rect(cornerRadius: 24))
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
    }
}
