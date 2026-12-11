import SwiftUI

struct MapSearchBar: View {
    let action: () -> Void
    let onVoiceSearch: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            Button(action: action) {
                Label {
                    Text("Search")
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                } icon: {
                    Image(systemName: "magnifyingglass")
                        .bold()
                        .foregroundStyle(HartaColors.accent)
                }
                .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
                .padding(.leading, 16)
                .padding(.trailing, 4)
                .contentShape(.rect)
            }
            .accessibilityLabel("Search")
            .accessibilityIdentifier("map.search")

            Button(action: onVoiceSearch) {
                Image(systemName: "mic.fill")
                    .foregroundStyle(HartaColors.accent)
                    .frame(width: 44, height: 48)
                    .contentShape(.rect)
            }
            .accessibilityLabel("Voice search")
            .accessibilityIdentifier("map.voiceSearch")
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .capsule)
    }
}
