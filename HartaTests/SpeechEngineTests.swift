import Foundation
import Testing
@testable import Harta

actor MockSpeechModelBackend: SpeechModelBackend {
    enum DownloadBehavior: Sendable {
        case succeed(bytes: Int64)
        case fail(any Error)
        case controlled
    }

    private(set) var downloadedEngines: Set<SpeechEngine> = []
    private(set) var deletedEngines: [SpeechEngine] = []
    private var diskBytes: [SpeechEngine: Int64] = [
        .parakeet: 220_000_000,
        .cohere: 505_000_000,
    ]
    private var downloadBehavior: DownloadBehavior = .succeed(bytes: 220_000_000)
    private var transcript = "Cafe Olimpico"

    private var controlledStream: AsyncThrowingStream<Void, Error>.Continuation?
    private var controlledProgress: (@Sendable (Double) -> Void)?
    private var controlledEngine: SpeechEngine?

    func setBehavior(_ behavior: DownloadBehavior) {
        downloadBehavior = behavior
    }

    func setDownloaded(_ engines: Set<SpeechEngine>, bytes: [SpeechEngine: Int64] = [:]) {
        downloadedEngines = engines
        for (engine, size) in bytes {
            diskBytes[engine] = size
        }
    }

    var isWaitingForControlledDownload: Bool {
        controlledStream != nil
    }

    func isDownloaded(_ engine: SpeechEngine) async -> Bool {
        engine == .apple || downloadedEngines.contains(engine)
    }

    func diskUsageBytes(_ engine: SpeechEngine) async -> Int64? {
        guard await isDownloaded(engine), engine.requiresDownload else { return nil }
        return diskBytes[engine]
    }

    func download(_ engine: SpeechEngine, onProgress: @escaping @Sendable (Double) -> Void) async throws {
        guard engine.requiresDownload else { return }
        switch downloadBehavior {
        case .succeed(let bytes):
            onProgress(0.5)
            try Task.checkCancellation()
            downloadedEngines.insert(engine)
            diskBytes[engine] = bytes
            onProgress(1.0)
        case .fail(let error):
            throw error
        case .controlled:
            controlledEngine = engine
            controlledProgress = onProgress
            let (stream, continuation) = AsyncThrowingStream<Void, Error>.makeStream()
            controlledStream = continuation
            try await withTaskCancellationHandler {
                for try await _ in stream {}
                try Task.checkCancellation()
            } onCancel: {
                continuation.finish(throwing: CancellationError())
            }
        }
    }

    func emitControlledProgress(_ progress: Double) {
        controlledProgress?(progress)
    }

    func finishControlledDownload(bytes: Int64) {
        if let engine = controlledEngine {
            downloadedEngines.insert(engine)
            diskBytes[engine] = bytes
        }
        controlledProgress?(1.0)
        controlledStream?.finish()
        controlledStream = nil
        controlledProgress = nil
        controlledEngine = nil
    }

    func cancelControlledDownload() {
        controlledStream?.finish(throwing: CancellationError())
        controlledStream = nil
        controlledProgress = nil
        controlledEngine = nil
    }

    func delete(_ engine: SpeechEngine) async {
        deletedEngines.append(engine)
        downloadedEngines.remove(engine)
    }

    func transcribe(_ engine: SpeechEngine, samples: [Float]) async throws -> String {
        transcript
    }

    func unloadAll() async {}
}

@MainActor
struct SpeechEngineTests {
    private func makeDefaults() -> (UserDefaults, String) {
        let suite = "com.musaraj.harta.tests.speech.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return (defaults, suite)
    }

    @Test(.timeLimit(.minutes(1))) func defaultsToAppleAndPersistsSelectionAcrossReloads() async {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let initialBackend = MockSpeechModelBackend()
        let store = SpeechEngineStore(defaults: defaults, backend: initialBackend)
        #expect(store.selectedEngine == .apple)
        #expect(store.state(for: .apple) == .builtIn)
        #expect(store.state(for: .parakeet) == .notDownloaded)
        #expect(store.state(for: .cohere) == .notDownloaded)

        defaults.set(SpeechEngine.cohere.rawValue, forKey: SpeechEngine.preferenceKey)
        let persistedBackend = MockSpeechModelBackend()
        await persistedBackend.setDownloaded([.cohere], bytes: [.cohere: 505_000_000])
        let reloaded = SpeechEngineStore(defaults: defaults, backend: persistedBackend)
        await reloaded.refreshStates()
        #expect(reloaded.selectedEngine == .cohere)
        #expect(reloaded.state(for: .cohere) == .downloaded(bytes: 505_000_000))
    }

    @Test(.timeLimit(.minutes(1))) func selectingUndownloadedEngineDownloadsReportsProgressAndSelects() async throws {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let backend = MockSpeechModelBackend()
        await backend.setBehavior(.controlled)
        let store = SpeechEngineStore(defaults: defaults, backend: backend)

        store.select(.parakeet)
        while !(await backend.isWaitingForControlledDownload) {
            await Task.yield()
        }
        #expect(store.selectedEngine == .apple)
        #expect(store.state(for: .parakeet) == .downloading(0))

        await backend.emitControlledProgress(0.45)
        while store.state(for: .parakeet) != .downloading(0.45) {
            await Task.yield()
        }

        await backend.finishControlledDownload(bytes: 218_000_000)
        while store.state(for: .parakeet).isDownloading {
            await Task.yield()
        }

        #expect(store.state(for: .parakeet) == .downloaded(bytes: 218_000_000))
        #expect(store.selectedEngine == .parakeet)
        #expect(defaults.string(forKey: SpeechEngine.preferenceKey) == SpeechEngine.parakeet.rawValue)
    }

    @Test(.timeLimit(.minutes(1))) func cancellingDownloadRestoresNotDownloadedAndCleansCache() async {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let backend = MockSpeechModelBackend()
        await backend.setBehavior(.controlled)
        let store = SpeechEngineStore(defaults: defaults, backend: backend)

        let downloadTask = store.download(.cohere, selectOnComplete: true)
        while !(await backend.isWaitingForControlledDownload) {
            await Task.yield()
        }

        store.cancelDownload(.cohere)
        _ = try? await downloadTask.value

        while !(await backend.deletedEngines.contains(.cohere)) {
            await Task.yield()
        }

        #expect(store.selectedEngine == .apple)
        #expect(store.state(for: .cohere) == .notDownloaded)
        #expect(defaults.string(forKey: SpeechEngine.preferenceKey) == nil)
    }

    @Test(.timeLimit(.minutes(1))) func downloadFailureSetsFailedStateWithoutChangingSelection() async {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        struct TestDownloadError: Error {}
        let backend = MockSpeechModelBackend()
        await backend.setBehavior(.fail(TestDownloadError()))
        let store = SpeechEngineStore(defaults: defaults, backend: backend)

        let task = store.download(.parakeet, selectOnComplete: true)
        do {
            try await task.value
            Issue.record("Expected download failure")
        } catch {}

        #expect(store.selectedEngine == .apple)
        if case .failed = store.state(for: .parakeet) {
            // Expected failure state.
        } else {
            Issue.record("Expected failed state for parakeet")
        }
    }

    @Test(.timeLimit(.minutes(1))) func deletingActiveEngineFallsBackToApple() async {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let backend = MockSpeechModelBackend()
        await backend.setDownloaded([.cohere], bytes: [.cohere: 505_000_000])
        let store = SpeechEngineStore(defaults: defaults, backend: backend)
        await store.refreshStates()
        store.select(.cohere)
        #expect(store.selectedEngine == .cohere)

        await store.delete(.cohere)
        #expect(store.selectedEngine == .apple)
        #expect(store.state(for: .cohere) == .notDownloaded)
        #expect(defaults.string(forKey: SpeechEngine.preferenceKey) == SpeechEngine.apple.rawValue)
        #expect(await backend.deletedEngines == [.cohere])
    }

    @Test(.timeLimit(.minutes(1))) func makesAppropriateTranscriberForSelectedEngine() async {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let backend = MockSpeechModelBackend()
        await backend.setDownloaded([.parakeet, .cohere])
        let store = SpeechEngineStore(defaults: defaults, backend: backend)
        await store.refreshStates()

        #expect(store.makeTranscriber() is AppleSpeechTranscriber)

        store.select(.parakeet)
        #expect(store.makeTranscriber() is FluidAudioTranscriber)

        store.select(.cohere)
        #expect(store.makeTranscriber() is FluidAudioTranscriber)
    }

    @Test func voiceActivityTrackerTimesOutOnPureSilence() {
        var tracker = VoiceActivityTracker()
        let silentChunk = [Float](repeating: 0, count: 1_600) // 100 ms
        var stoppedAtChunk: Int?
        for chunkIndex in 1...100 {
            if tracker.ingest(silentChunk) {
                stoppedAtChunk = chunkIndex
                break
            }
        }
        #expect(stoppedAtChunk == 80) // 8.0 seconds
        #expect(!tracker.hasDetectedSpeech)
        let samples = [Float](repeating: 0, count: 128_000)
        #expect(VoiceActivityTracker.prepareForInference(samples, detectedSpeech: false, manualStop: false) == nil)
    }

    @Test func voiceActivityTrackerIgnoresShortTransientNoiseClick() {
        var tracker = VoiceActivityTracker()
        // 100 ms click (< 150 ms minimum speech threshold)
        let stopped = tracker.ingest([Float](repeating: 0.4, count: 1_600))
        #expect(!stopped)
        #expect(!tracker.hasDetectedSpeech)
    }

    @Test func voiceActivityTrackerStopsAfterSpeechThenTrailingSilence() {
        var tracker = VoiceActivityTracker()
        // 300 ms speech burst (3 x 100 ms)
        let speechChunk = [Float](repeating: 0.25, count: 1_600)
        for _ in 0..<3 {
            let stopped = tracker.ingest(speechChunk)
            #expect(!stopped)
        }
        #expect(tracker.hasDetectedSpeech)

        let silentChunk = [Float](repeating: 0, count: 1_600)
        var silenceChunksBeforeStop = 0
        for _ in 0..<20 {
            silenceChunksBeforeStop += 1
            if tracker.ingest(silentChunk) { break }
        }
        #expect(silenceChunksBeforeStop == 9) // 0.9 seconds trailing silence
    }

    @Test func prepareForInferencePadsShortUtteranceAboveFluidAudioMinimum() {
        let shortSpeech = [Float](repeating: 0.2, count: 4_000) // 0.25 s
        let prepared = VoiceActivityTracker.prepareForInference(shortSpeech, detectedSpeech: true, manualStop: false)
        #expect(prepared != nil)
        #expect((prepared?.count ?? 0) >= VoiceActivityTracker.minimumUtteranceSamples)
    }

    @Test func voiceActivityTrackerAdaptsToRoadNoiseAndDetectsLouderSpeech() {
        var tracker = VoiceActivityTracker()
        let roadNoise = [Float](repeating: 0.02, count: 1_600)
        for _ in 0..<10 {
            let stopped = tracker.ingest(roadNoise)
            #expect(!stopped)
        }
        #expect(!tracker.hasDetectedSpeech)

        let speech = [Float](repeating: 0.10, count: 1_600)
        for _ in 0..<3 {
            _ = tracker.ingest(speech)
        }
        #expect(tracker.hasDetectedSpeech)
    }
}
