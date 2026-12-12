import SwiftUI

struct NavigationScreen: View {
    let model: NavigationModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        MapCanvas(model: model.map, directions: model.directions, userCoordinate: model.coordinate,
                  isShowingPlace: false, onSelect: { _ in }, isNavigating: true,
                  onPan: { model.followsLocation = false })
            .ignoresSafeArea()
            .overlay(alignment: .leading) {
                MapCredits()
                    .padding(.leading, 2)
            }
            .safeAreaInset(edge: .top) {
                NavigationBannerView(model: model)
            }
            .safeAreaInset(edge: .bottom) {
                NavigationControlsBar(model: model, onEnd: end)
            }
            .task { model.startIfNeeded() }
            .onChange(of: model.arrived) { _, arrived in
                if arrived { end() }
            }
            .interactiveDismissDisabled()
    }

    private func end() {
        if NavigationSession.shared.activeNavigation === model {
            NavigationSession.shared.stop()
        } else {
            model.stop()
        }
        dismiss()
    }
}
