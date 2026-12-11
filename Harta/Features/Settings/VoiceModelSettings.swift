import SwiftUI

struct VoiceModelSettings: View {
    @Bindable var store: SpeechEngineStore

    private static let sizeFormatter: ByteCountFormatter = {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        formatter.allowedUnits = [.useMB, .useGB]
        return formatter
    }()

    var body: some View {
        Section {
            ForEach(SpeechEngine.allCases) { engine in
                let state = store.state(for: engine)
                let isSelected = store.selectedEngine == engine

                HStack(spacing: 12) {
                    Button {
                        store.select(engine)
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(engine.title).font(.headline)
                            Text(engine.detail)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                            statusDetail(for: state)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 4)
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("settings.voice.\(engine.rawValue)")
                    .accessibilityValue(isSelected ? "Selected" : accessibilityValue(for: state))
                    .accessibilityAddTraits(isSelected ? .isSelected : [])

                    trailingControl(for: engine, state: state, isSelected: isSelected)
                }
            }
        } header: {
            Text("Voice search")
        } footer: {
            Text("Applies to voice search on iPhone and CarPlay. Optional models are downloaded once and run on-device.")
        }
        .task {
            await store.refreshStates()
        }
    }

    @ViewBuilder
    private func statusDetail(for state: SpeechEngineDownloadState) -> some View {
        switch state {
        case .builtIn, .notDownloaded:
            EmptyView()
        case .downloading(let progress):
            HStack(spacing: 8) {
                ProgressView(value: progress)
                    .tint(HartaColors.accent)
                Text("\(Int(progress * 100))%")
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            .padding(.top, 2)
        case .downloaded(let bytes):
            Text(formattedDownloadedLabel(bytes))
                .font(.caption)
                .foregroundStyle(.secondary)
        case .failed(let message):
            Text(message)
                .font(.caption)
                .foregroundStyle(.red)
        }
    }

    @ViewBuilder
    private func trailingControl(
        for engine: SpeechEngine,
        state: SpeechEngineDownloadState,
        isSelected: Bool
    ) -> some View {
        switch state {
        case .builtIn:
            selectionIndicator(isSelected: isSelected)
        case .notDownloaded, .failed:
            Button {
                store.download(engine, selectOnComplete: true)
            } label: {
                Image(systemName: "arrow.down.circle")
                    .font(.title3)
                    .frame(minWidth: 44, minHeight: 44)
            }
            .buttonStyle(.borderless)
            .tint(HartaColors.accent)
            .accessibilityLabel("Download \(engine.title)")
            .accessibilityIdentifier("settings.voice.\(engine.rawValue).download")
        case .downloading:
            Button {
                store.cancelDownload(engine)
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.title3)
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 44, minHeight: 44)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Cancel \(engine.title) download")
            .accessibilityIdentifier("settings.voice.\(engine.rawValue).cancel")
        case .downloaded:
            HStack(spacing: 4) {
                Button(role: .destructive) {
                    Task { await store.delete(engine) }
                } label: {
                    Image(systemName: "trash")
                        .font(.body)
                        .frame(minWidth: 44, minHeight: 44)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Delete \(engine.title) model")
                .accessibilityIdentifier("settings.voice.\(engine.rawValue).delete")
                selectionIndicator(isSelected: isSelected)
            }
        }
    }

    private func selectionIndicator(isSelected: Bool) -> some View {
        Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
            .foregroundStyle(isSelected ? HartaColors.accent : Color.secondary)
            .font(.title3)
            .accessibilityHidden(true)
    }

    private func formattedDownloadedLabel(_ bytes: Int64?) -> String {
        guard let bytes else { return "Downloaded" }
        return "Downloaded · \(Self.sizeFormatter.string(fromByteCount: bytes))"
    }

    private func accessibilityValue(for state: SpeechEngineDownloadState) -> String {
        switch state {
        case .builtIn, .downloaded:
            "Not selected"
        case .notDownloaded:
            "Not downloaded"
        case .downloading(let progress):
            "Downloading \(Int(progress * 100))%"
        case .failed:
            "Download failed"
        }
    }
}
