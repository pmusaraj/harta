import AVFoundation
import Foundation

/// One instance per utterance: an old cancelled request cannot tear down a new capture.
@MainActor
final class FluidAudioTranscriber: VoiceTranscribing {
    private let engine: SpeechEngine
    private let store: SpeechEngineStore
    private let audioEngine = AVAudioEngine()
    private var stopped: CheckedContinuation<Void, Never>?
    private var isStopped = false
    private var manualStop = false
    private var cancelled = false
    private var tapInstalled = false
    private var activeSessionID: UUID?
    private var isDownloadingModel = false
    private var inferenceTask: Task<String, Error>?
    private var failure: Error?

    init(engine: SpeechEngine, store: SpeechEngineStore) {
        self.engine = engine
        self.store = store
    }

    func transcribe(status: @escaping @MainActor @Sendable (VoiceCaptureStatus) -> Void) async throws -> String {
        if AVAudioApplication.shared.recordPermission == .undetermined {
            status(.requestingPermission)
        } else {
            status(.preparing)
        }
        guard await AVAudioApplication.requestRecordPermission() else {
            throw VoiceCommandError.microphoneDenied
        }
        try checkCancellation()

        if !(await store.backend.isDownloaded(engine)) {
            status(.downloading(0))
            isDownloadingModel = true
            defer { isDownloadingModel = false }
            do {
                try await store.ensureDownloaded(engine) { progress in
                    status(.downloading(progress))
                }
            } catch is CancellationError {
                try checkCancellation()
                throw CancellationError()
            } catch {
                try checkCancellation()
                throw VoiceCommandError.downloadFailed
            }
        }
        try checkCancellation()
        status(.preparing)

        activeSessionID = try await VoiceAudioSessionCoordinator.shared.activate()
        defer { stopCapture() }

        let nativeFormat = audioEngine.inputNode.outputFormat(forBus: 0)
        guard nativeFormat.sampleRate > 0, nativeFormat.channelCount > 0 else {
            throw VoiceCommandError.audioUnavailable
        }

        let converter = try PCMFloatAudioConverter(from: nativeFormat)
        let recorderBuffer = PCMFloatRecorderBuffer()

        audioEngine.inputNode.installTap(onBus: 0, bufferSize: 1024, format: nativeFormat) { [weak self] buffer, _ in
            guard let samples = try? converter.convertToSamples(buffer) else { return }
            if recorderBuffer.append(samples) {
                Task { @MainActor [weak self] in
                    self?.stopRecording(manual: false)
                }
            }
        }
        tapInstalled = true

        try checkCancellation()
        audioEngine.prepare()
        try audioEngine.start()
        status(.listening)

        let watchdogTimer = Task { [weak self] in
            try await Task.sleep(for: .milliseconds(20_500))
            self?.stopRecording(manual: false)
        }
        let interruptions = Task { [weak self] in
            for await notification in NotificationCenter.default.notifications(named: AVAudioSession.interruptionNotification) {
                guard !Task.isCancelled else { return }
                let rawType = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
                guard rawType == AVAudioSession.InterruptionType.began.rawValue else { continue }
                self?.failure = VoiceCommandError.interrupted
                self?.stopRecording(manual: false)
            }
        }
        let routeChanges = Task { [weak self] in
            for await notification in NotificationCenter.default.notifications(named: AVAudioSession.routeChangeNotification) {
                guard !Task.isCancelled else { return }
                let rawReason = notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
                let reason = rawReason.flatMap(AVAudioSession.RouteChangeReason.init(rawValue:)) ?? .unknown
                switch reason {
                case .oldDeviceUnavailable, .newDeviceAvailable, .unknown:
                    self?.failure = VoiceCommandError.interrupted
                    self?.stopRecording(manual: false)
                case .categoryChange, .override, .wakeFromSleep, .routeConfigurationChange, .noSuitableRouteForCategory:
                    continue
                @unknown default:
                    continue
                }
            }
        }
        defer {
            watchdogTimer.cancel()
            interruptions.cancel()
            routeChanges.cancel()
        }

        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if self.isStopped || self.cancelled || Task.isCancelled {
                    continuation.resume()
                } else {
                    self.stopped = continuation
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.cancel()
            }
        }

        watchdogTimer.cancel()
        interruptions.cancel()
        routeChanges.cancel()
        stopCapture()

        try checkCancellation()
        if let failure { throw failure }

        guard let samples = recorderBuffer.finish(manualStop: manualStop) else {
            throw VoiceCommandError.noSpeech
        }

        status(.processing)

        let capturedBackend = store.backend
        let capturedEngine = engine
        let task = Task<String, Error> {
            try await capturedBackend.transcribe(capturedEngine, samples: samples)
        }
        inferenceTask = task
        defer { inferenceTask = nil }

        let inferenceWatchdog = Task { [weak self] in
            try await Task.sleep(for: .seconds(25))
            self?.failure = VoiceCommandError.timedOut
            task.cancel()
        }
        defer { inferenceWatchdog.cancel() }

        let rawText: String
        do {
            rawText = try await withTaskCancellationHandler {
                try await task.value
            } onCancel: {
                task.cancel()
            }
        } catch is CancellationError {
            if let failure { throw failure }
            try checkCancellation()
            throw CancellationError()
        }

        let text = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        try checkCancellation()
        if let failure { throw failure }
        guard !text.isEmpty else { throw VoiceCommandError.noSpeech }
        return text
    }

    func stop() {
        stopRecording(manual: true)
    }

    func cancel() {
        cancelled = true
        if isDownloadingModel {
            store.cancelDownload(engine)
        }
        inferenceTask?.cancel()
        stopRecording(manual: false)
    }

    private func stopRecording(manual: Bool) {
        if manual && !isStopped {
            manualStop = true
        }
        isStopped = true
        stopCapture()
        stopped?.resume()
        stopped = nil
    }

    private func checkCancellation() throws {
        try Task.checkCancellation()
        if cancelled { throw CancellationError() }
    }

    private func stopCapture() {
        audioEngine.stop()
        if tapInstalled {
            audioEngine.inputNode.removeTap(onBus: 0)
            tapInstalled = false
        }
        if let sessionID = activeSessionID {
            activeSessionID = nil
            Task { await VoiceAudioSessionCoordinator.shared.deactivate(id: sessionID) }
        }
    }
}
