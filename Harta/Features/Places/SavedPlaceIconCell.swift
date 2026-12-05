import SwiftUI

struct SavedPlaceIconCell: View {
    let icon: SavedPlaceIcon
    let tintColor: Color
    let isSelected: Bool
    let onSelect: () -> Void

    var body: some View {
        Button(action: onSelect) {
            VStack(spacing: 8) {
                Image(systemName: icon.symbol)
                    .font(.title2)
                    .frame(width: 48, height: 48)
                    .background(tintColor.opacity(0.12), in: .circle)
                    .overlay(alignment: .bottomTrailing) {
                        if isSelected {
                            Image(systemName: "checkmark.circle.fill")
                                .symbolRenderingMode(.palette)
                                .foregroundStyle(SavedPlaceTint.badgeForeground, tintColor)
                                .font(.body)
                        }
                    }
                Text(icon.title).font(.caption).lineLimit(2)
            }
            .frame(maxWidth: .infinity, minHeight: 80)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .foregroundStyle(tintColor)
        .accessibilityLabel(icon.title)
        .accessibilityValue(isSelected ? "Selected" : "Not selected")
        .accessibilityIdentifier("saved.icon.option.\(icon.rawValue)")
    }
}
