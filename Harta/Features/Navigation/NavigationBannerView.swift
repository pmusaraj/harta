import SwiftUI

struct NavigationBannerView: View {
    let model: NavigationModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let distance = model.turnDistance, !model.arrived {
                Text(distance).font(.title).bold().monospacedDigit()
            }
            HStack(spacing: 16) {
                if !model.isPreparing {
                    Image(systemName: model.maneuverSymbol)
                        .font(.largeTitle)
                        .foregroundStyle(.teal)
                        .accessibilityHidden(true)
                }
                Text(model.instruction).font(.title2).bold()
                    .accessibilityIdentifier("navigation.instruction")
            }
            if model.rerouting {
                Label("Finding a new route…", systemImage: "arrow.triangle.turn.up.right.diamond")
            } else if model.offRoute {
                Text("Off route — waiting for an updated route")
            }
            if let message = model.gpsMessage ?? model.errorMessage {
                Text(message).font(.callout)
                Button("Retry", action: model.start).buttonStyle(.bordered)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .background(.regularMaterial, in: .rect(cornerRadius: 24))
        .padding()
    }
}
