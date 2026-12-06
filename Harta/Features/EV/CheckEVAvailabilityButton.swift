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
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .capsule)
        .disabled(isChecking)
        .accessibilityIdentifier("map.checkEVAvailability")
    }
}
