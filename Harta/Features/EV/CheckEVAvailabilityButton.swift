import SwiftUI

/// Floating on-demand control for checking live EV charger availability in the visible map area.
struct CheckEVAvailabilityButton: View {
    let isChecking: Bool
    let hasResults: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if isChecking {
                    ProgressView()
                        .controlSize(.small)
                    Text("Checking…")
                } else {
                    Image(systemName: "bolt.car.fill")
                        .foregroundStyle(HartaColors.evAvailable)
                    Text(hasResults ? "Refresh availability" : "Check availability")
                }
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.primary)
            .padding(.horizontal, 14)
            .frame(minHeight: 44)
            .background(.regularMaterial, in: .capsule)
        }
        .buttonStyle(.plain)
        .shadow(color: .black.opacity(0.08), radius: 10, y: 3)
        .disabled(isChecking)
        .accessibilityIdentifier("map.checkEVAvailability")
    }
}
