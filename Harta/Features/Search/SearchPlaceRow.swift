import SwiftUI

struct SearchPlaceRow: View {
    let place: Place
    let store: SavedPlacesStore
    let onSelect: (Place) -> Void

    var body: some View {
        let savedPlace = store.place(withID: place.id)
        let isSaved = savedPlace != nil
        let icon = savedPlace?.icon ?? place.suggestedIcon
        let tintColor = (savedPlace?.tint ?? .teal).color

        HStack(spacing: 12) {
            Button { onSelect(place) } label: {
                HStack(spacing: 12) {
                    if let icon {
                        Image(systemName: icon.symbol)
                            .foregroundStyle(tintColor)
                            .frame(width: 28)
                            .accessibilityHidden(true)
                    }
                    VStack(alignment: .leading, spacing: 0) {
                        PlaceRow(place: place)
                        if isSaved {
                            Text("Saved").font(.caption).foregroundStyle(HartaColors.accent)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("search.place.\(place.id)")
            Button { store.toggle(place) } label: {
                Image(systemName: isSaved ? "bookmark.fill" : "bookmark")
                    .frame(width: 44, height: 44)
            }
            .buttonStyle(.plain)
            .foregroundStyle(HartaColors.accent)
            .disabled(store.isReadOnly)
            .accessibilityLabel(isSaved ? "Unsave \(place.name)" : "Save \(place.name)")
            .accessibilityIdentifier("search.save.\(place.id)")
        }
    }
}
