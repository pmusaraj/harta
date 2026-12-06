import SwiftUI

struct MapSearchBar: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label {
                Text("Search places")
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            } icon: {
                Image(systemName: "magnifyingglass")
                    .bold()
                    .foregroundStyle(HartaColors.accent)
            }
            .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
            .padding(.horizontal, 16)
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .capsule)
        .accessibilityLabel("Search places")
        .accessibilityIdentifier("map.search")
    }
}
