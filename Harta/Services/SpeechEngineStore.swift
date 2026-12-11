import Foundation
import Observation
import UIKit

@MainActor @Observable
final class SpeechEngineStore {
    static let shared = SpeechEngineStore()

    private(set) var selectedEngine: SpeechEngine
    private(set) var states: [SpeechEngine: SpeechEngineDownloadState]

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored let backend: any SpeechModelBackend
    @ObservationIgnored private var downloadTasks: [SpeechEngine: Task<Void, Error>] = [:]
    @ObservationIgnored private var downloadTokens: [SpeechEngine: UUID] = [:]
    @ObservationIgnored private var selectAfterDownload: Set<SpeechEngine> = []
    @ObservationIgnored private var memoryWarningTask: Task<Void, Never>?

    init(
        defaults: UserDefaults = .standard,
        backend: any SpeechModelBackend = FluidAudioSpeechBackend()
    ) {
        self.defaults = defaults
        self.backend = backend
        self.selectedEngine = defaults.string(forKey: SpeechEngine.preferenceKey)
            .flatMap(SpeechEngine.init(rawValue:)) ?? .apple
        self.states = [
            .apple: .builtIn,
            .parakeet: .notDownloaded,
            .cohere: .notDownloaded,
        ]
        self.memoryWarningTask = Task { [weak self, backend] in
            for await _ in NotificationCenter.default.notifications(named: UIApplication.didReceiveMemoryWarningNotification) {
                guard self != nil else { return }
                await backend.unloadAll()
            }
        }
        Task { [weak self] in
            await self?.refreshStates()
        }
    }

    func refreshStates() async {
        for engine in SpeechEngine.allCases where engine.requiresDownload {
            if state(for: engine).isDownloading { continue }
            let downloaded = await backend.isDownloaded(engine)
            if state(for: engine).isDownloading { continue }
            if downloaded {
                let bytes = await backend.diskUsageBytes(engine)
                if state(for: engine).isDownloading { continue }
                states[engine] = .downloaded(bytes: bytes)
            } else {
                states[engine] = .notDownloaded
            }
        }
    }

    func state(for engine: SpeechEngine) -> SpeechEngineDownloadState {
        states[engine] ?? (engine.requiresDownload ? .notDownloaded : .builtIn)
    }

    func select(_ engine: SpeechEngine) {
        if engine == .apple {
            selectedEngine = .apple
            defaults.set(engine.rawValue, forKey: SpeechEngine.preferenceKey)
            let backend = self.backend
            Task { await backend.unloadAll() }
            return
        }

        if state(for: engine).isReady {
            selectedEngine = engine
            defaults.set(engine.rawValue, forKey: SpeechEngine.preferenceKey)
            return
        }

        if state(for: engine).isDownloading {
            selectAfterDownload.insert(engine)
        } else {
            download(engine, selectOnComplete: true)
        }
    }

    @discardableResult
    func download(_ engine: SpeechEngine, selectOnComplete: Bool = true) -> Task<Void, Error> {
        guard engine.requiresDownload else {
            return Task {}
        }
        if selectOnComplete {
            selectAfterDownload.insert(engine)
        }
        if let existing = downloadTasks[engine] {
            return existing
        }

        let token = UUID()
        downloadTokens[engine] = token
        states[engine] = .downloading(0)

        let backend = self.backend
        let onProgress: @Sendable (Double) -> Void = { [weak self] progress in
            let clamped = min(1, max(0, progress))
            let store = self
            Task { @MainActor in
                guard let store,
                      store.downloadTokens[engine] == token,
                      case .downloading(let current) = store.states[engine] else { return }
                store.states[engine] = .downloading(max(current, clamped))
            }
        }
        let task = Task<Void, Error> { [weak self] in
            do {
                try await backend.download(engine, onProgress: onProgress)
                try Task.checkCancellation()
                let bytes = await backend.diskUsageBytes(engine)
                guard let self, self.downloadTokens[engine] == token else { return }
                self.states[engine] = .downloaded(bytes: bytes)
                self.downloadTasks[engine] = nil
                self.downloadTokens[engine] = nil
                if self.selectAfterDownload.remove(engine) != nil {
                    self.selectedEngine = engine
                    self.defaults.set(engine.rawValue, forKey: SpeechEngine.preferenceKey)
                }
            } catch is CancellationError {
                self?.handleDownloadCancellation(engine, token: token)
                throw CancellationError()
            } catch {
                if Task.isCancelled {
                    self?.handleDownloadCancellation(engine, token: token)
                    throw CancellationError()
                }
                self?.handleDownloadFailure(
                    engine,
                    token: token,
                    message: "Couldn’t download model. Check your connection and try again."
                )
                throw error
            }
        }

        downloadTasks[engine] = task
        return task
    }

    func cancelDownload(_ engine: SpeechEngine) {
        selectAfterDownload.remove(engine)
        let activeTask = downloadTasks[engine]
        downloadTasks[engine] = nil
        downloadTokens[engine] = nil
        let wasDownloading = activeTask != nil || state(for: engine).isDownloading
        activeTask?.cancel()
        if wasDownloading {
            states[engine] = .notDownloaded
            let backend = self.backend
            Task { [weak self] in
                await backend.delete(engine)
                await self?.refreshStates()
            }
        }
    }

    func delete(_ engine: SpeechEngine) async {
        guard engine.requiresDownload else { return }
        selectAfterDownload.remove(engine)
        downloadTasks[engine]?.cancel()
        downloadTasks[engine] = nil
        downloadTokens[engine] = nil
        await backend.delete(engine)
        states[engine] = .notDownloaded
        if selectedEngine == engine {
            selectedEngine = .apple
            defaults.set(SpeechEngine.apple.rawValue, forKey: SpeechEngine.preferenceKey)
        }
    }

    func ensureDownloaded(
        _ engine: SpeechEngine,
        progress: @escaping @MainActor @Sendable (Double) -> Void
    ) async throws {
        guard engine.requiresDownload else { return }
        if await backend.isDownloaded(engine) {
            if !state(for: engine).isReady {
                let bytes = await backend.diskUsageBytes(engine)
                states[engine] = .downloaded(bytes: bytes)
            }
            return
        }

        let task = download(engine, selectOnComplete: false)
        let forwarder = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                if let self, case .downloading(let fraction) = self.state(for: engine) {
                    progress(fraction)
                }
                try await Task.sleep(for: .milliseconds(150))
            }
        }
        defer { forwarder.cancel() }

        try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.cancelDownload(engine)
            }
        }
        progress(1.0)
    }

    func makeTranscriber() -> any VoiceTranscribing {
        switch selectedEngine {
        case .apple:
            AppleSpeechTranscriber()
        case .parakeet, .cohere:
            FluidAudioTranscriber(engine: selectedEngine, store: self)
        }
    }

    private func handleDownloadCancellation(_ engine: SpeechEngine, token: UUID) {
        guard downloadTokens[engine] == token else { return }
        downloadTasks[engine] = nil
        downloadTokens[engine] = nil
        selectAfterDownload.remove(engine)
        states[engine] = .notDownloaded
    }

    private func handleDownloadFailure(_ engine: SpeechEngine, token: UUID, message: String) {
        guard downloadTokens[engine] == token else { return }
        downloadTasks[engine] = nil
        downloadTokens[engine] = nil
        selectAfterDownload.remove(engine)
        states[engine] = .failed(message)
    }
}
