import SwiftUI

struct MapStyleLicensesView: View {
    @MainActor private static var cachedLicenses: String?
    @State private var licenses: String? = Self.cachedLicenses

    var body: some View {
        ScrollView {
            if let licenses {
                Text(licenses)
                    .font(.footnote)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
            } else {
                ProgressView()
                    .frame(maxWidth: .infinity)
                    .padding()
            }
        }
        .navigationTitle("Map style licenses")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            guard licenses == nil else { return }
            let loaded = await Task.detached(priority: .utility) {
                ["OpenFreeMapStylesLicense", "PositronLicense", "DarkMatterLicense"]
                    .compactMap { name in
                        Bundle.main.url(forResource: name, withExtension: "txt")
                            .flatMap { try? String(contentsOf: $0, encoding: .utf8) }
                    }
                    .joined(separator: "\n\n")
            }.value
            Self.cachedLicenses = loaded
            licenses = loaded
        }
    }
}
