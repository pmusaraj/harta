import SwiftUI

struct NavigationControlsBar: View {
    let model: NavigationModel
    let onEnd: () -> Void

    var body: some View {
        VStack(spacing: 12) {
            if let remaining = model.remaining, !model.arrived {
                Text(remaining).font(.headline)
            }
            Text(model.destination.name).lineLimit(2)
            HStack {
                Button(model.isMuted ? "Unmute" : "Mute",
                       systemImage: model.isMuted ? "speaker.slash" : "speaker.wave.2",
                       action: model.toggleMute)
                    .accessibilityIdentifier("navigation.mute")
                Spacer()
                Button("Recenter", systemImage: "location.fill", action: model.recenter)
                Spacer()
                Button(model.arrived ? "Done" : "End", role: .destructive, action: onEnd)
                    .accessibilityIdentifier("navigation.end")
            }
            .buttonStyle(.bordered)
            HStack {
                Link("© OpenStreetMap", destination: AppConfiguration.osmCredit)
                Link("© OpenMapTiles", destination: AppConfiguration.tilesCredit)
            }
            .font(.caption2)
        }
        .padding()
        .background(.regularMaterial, in: .rect(cornerRadius: 24))
        .padding()
    }
}
