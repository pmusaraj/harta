import SwiftUI

struct NavigationBannerView: View {
    let model: NavigationModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let distance = model.turnDistance, !model.arrived {
                Text(distance)
                    .font(.title)
                    .bold()
                    .monospacedDigit()
                    .foregroundStyle(.white)
            }
            HStack(spacing: 16) {
                if !model.isPreparing {
                    Image(systemName: model.maneuverSymbol)
                        .font(.largeTitle)
                        .foregroundStyle(.white)
                        .accessibilityHidden(true)
                }
                Text(model.instruction)
                    .font(.title2)
                    .bold()
                    .foregroundStyle(.white)
                    .accessibilityIdentifier("navigation.instruction")
            }
            if model.arrived {
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.destination.name)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.92))
                    if !model.destination.address.isEmpty {
                        Text(model.destination.address)
                            .font(.footnote)
                            .foregroundStyle(.white.opacity(0.8))
                    }
                    Text("Ending shortly")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.7))
                }
            }
            if model.rerouting {
                Label("Finding a new route…", systemImage: "arrow.triangle.turn.up.right.diamond")
                    .foregroundStyle(.white.opacity(0.88))
            } else if model.offRoute {
                Text("Off route — waiting for an updated route")
                    .foregroundStyle(.white.opacity(0.88))
            }
            if let message = model.gpsMessage ?? model.errorMessage {
                Text(message)
                    .font(.callout)
                    .foregroundStyle(.white.opacity(0.88))
                Button("Retry", action: model.start)
                    .buttonStyle(.bordered)
                    .tint(.white)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .background(HartaColors.navigationBannerBackground, in: .rect(cornerRadius: 24))
        .overlay {
            RoundedRectangle(cornerRadius: 24)
                .stroke(HartaColors.navigationBannerBorder, lineWidth: 1.2)
        }
        .shadow(color: .black.opacity(0.18), radius: 12, y: 4)
        .padding()
    }
}
