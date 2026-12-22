import FluidAudio
import Foundation

protocol SpeechModelBackend: Sendable {
    func isDownloaded(_ engine: SpeechEngine) async -> Bool
    func diskUsageBytes(_ engine: SpeechEngine) async -> Int64?
    func download(_ engine: SpeechEngine, onProgress: @escaping @Sendable (Double) -> Void) async throws
    func delete(_ engine: SpeechEngine) async
    func transcribe(_ engine: SpeechEngine, samples: [Float]) async throws -> String
    func unloadAll() async
}

actor FluidAudioSpeechBackend: SpeechModelBackend {
    nonisolated static let cohereNanoBaseRequiredModels: Set<String> =
        ModelNames.CohereTranscribe.requiredModelsNanoWithWordTimestamps.subtracting([
            ModelNames.CohereTranscribe.alignmentHeadCompiledFile,
            ModelNames.CohereTranscribe.alignmentTokenizer,
        ])

    private static let cohereObsoleteFiles: [String] = [
        ModelNames.CohereTranscribe.encoderCompiledFile,
        ModelNames.CohereTranscribe.encoderV2CompiledFile,
        ModelNames.CohereTranscribe.decoderCacheExternalCompiledFile,
        ModelNames.CohereTranscribe.decoderCacheExternalV2CompiledFile,
        ModelNames.CohereTranscribe.decoderCacheExternalV3CompiledFile,
        ModelNames.CohereTranscribe.decoderCacheExternalV4CompiledFile,
        ModelNames.CohereTranscribe.decoderCacheExternalV5CompiledFile,
        ModelNames.CohereTranscribe.alignmentHeadCompiledFile,
        ModelNames.CohereTranscribe.alignmentTokenizer,
    ]

    private let parakeetVersion: AsrModelVersion = .redux
    private let cohereRepo: Repo = .cohereTranscribe2NanoCoreml
    private let cohereModel: CohereAsrConfig.Model = .transcribe2Nano

    private var parakeetManager: AsrManager?
    private var cohereModels: CoherePipeline.LoadedModels?
    private var idleUnloadTask: Task<Void, Never>?

    func isDownloaded(_ engine: SpeechEngine) async -> Bool {
        switch engine {
        case .apple:
            return true
        case .parakeet:
            return AsrModels.modelsExist(
                at: AsrModels.defaultCacheDirectory(for: parakeetVersion),
                version: parakeetVersion
            )
        case .cohere:
            let repoDir = MLModelConfigurationUtils.defaultModelsDirectory(for: cohereRepo)
            return Self.isCohereCacheComplete(at: repoDir)
        }
    }

    func diskUsageBytes(_ engine: SpeechEngine) async -> Int64? {
        guard await isDownloaded(engine) else { return nil }
        let directory: URL
        switch engine {
        case .apple:
            return nil
        case .parakeet:
            directory = AsrModels.defaultCacheDirectory(for: parakeetVersion)
        case .cohere:
            directory = MLModelConfigurationUtils.defaultModelsDirectory(for: cohereRepo)
        }
        return Self.directorySizeBytes(at: directory)
    }

    func download(_ engine: SpeechEngine, onProgress: @escaping @Sendable (Double) -> Void) async throws {
        switch engine {
        case .apple:
            return
        case .parakeet:
            try await ModelHub.download(
                .parakeetRedux,
                to: MLModelConfigurationUtils.defaultModelsDirectory(),
                progressHandler: { progress in
                    let scaled = min(0.90, max(0, progress.fractionCompleted * 0.90))
                    onProgress(scaled)
                }
            )
            try Task.checkCancellation()
            _ = try await AsrModels.download(to: nil, force: false, version: parakeetVersion)
            excludeFromBackup(at: AsrModels.defaultCacheDirectory(for: parakeetVersion))
            onProgress(1.0)
        case .cohere:
            Self.removeObsoleteCohereFiles(at: MLModelConfigurationUtils.defaultModelsDirectory(for: cohereRepo))
            try await ModelHub.download(
                cohereRepo,
                to: MLModelConfigurationUtils.defaultModelsDirectory(),
                variant: "base",
                progressHandler: { progress in
                    let scaled = min(0.98, max(0, progress.fractionCompleted * 0.98))
                    onProgress(scaled)
                }
            )
            try Task.checkCancellation()
            guard await isDownloaded(.cohere) else {
                throw VoiceCommandError.downloadFailed
            }
            excludeFromBackup(at: MLModelConfigurationUtils.defaultModelsDirectory(for: cohereRepo))
            onProgress(1.0)
        }
    }

    func delete(_ engine: SpeechEngine) async {
        switch engine {
        case .apple:
            return
        case .parakeet:
            if let parakeetManager {
                await parakeetManager.cleanup()
                self.parakeetManager = nil
            }
            ModelHub.clearCache(for: .parakeetRedux, directory: MLModelConfigurationUtils.defaultModelsDirectory())
        case .cohere:
            cohereModels = nil
            ModelHub.clearCache(for: cohereRepo, directory: MLModelConfigurationUtils.defaultModelsDirectory())
        }
    }

    func transcribe(_ engine: SpeechEngine, samples: [Float]) async throws -> String {
        idleUnloadTask?.cancel()
        idleUnloadTask = nil
        defer { scheduleIdleUnload() }

        switch engine {
        case .apple:
            throw VoiceCommandError.unavailableLanguage
        case .parakeet:
            cohereModels = nil
            let manager: AsrManager
            if let existing = parakeetManager {
                manager = existing
            } else {
                let models = try await AsrModels.loadFromCache(version: parakeetVersion)
                let loaded = AsrManager(config: .default)
                try await loaded.loadModels(models)
                parakeetManager = loaded
                manager = loaded
            }
            var decoderState = try TdtDecoderState(decoderLayers: await manager.decoderLayerCount)
            let result = try await manager.transcribe(samples, decoderState: &decoderState)
            return result.text
        case .cohere:
            if let parakeetManager {
                await parakeetManager.cleanup()
                self.parakeetManager = nil
            }
            let models: CoherePipeline.LoadedModels
            if let existing = cohereModels {
                models = existing
            } else {
                let repoDir = MLModelConfigurationUtils.defaultModelsDirectory(for: cohereRepo)
                let loaded = try await CoherePipeline.loadModels(
                    encoderDir: repoDir,
                    decoderDir: repoDir,
                    vocabDir: repoDir,
                    model: cohereModel,
                    decoderVariant: .v5Int8,
                    wordTimestamps: false
                )
                cohereModels = loaded
                models = loaded
            }
            let pipeline = CoherePipeline()
            let result = try await pipeline.transcribe(
                audio: samples,
                models: models,
                language: nil,
                transcriptMode: .clean
            )
            return result.text
        }
    }

    func unloadAll() async {
        idleUnloadTask?.cancel()
        idleUnloadTask = nil
        if let parakeetManager {
            await parakeetManager.cleanup()
            self.parakeetManager = nil
        }
        cohereModels = nil
    }

    private func scheduleIdleUnload() {
        idleUnloadTask?.cancel()
        idleUnloadTask = Task { [weak self] in
            do {
                try await Task.sleep(for: .seconds(120))
            } catch {
                return
            }
            await self?.unloadAll()
        }
    }

    private func excludeFromBackup(at url: URL) {
        var mutableURL = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? mutableURL.setResourceValues(values)
    }

    nonisolated static func removeObsoleteCohereFiles(at repoDir: URL) {
        let fm = FileManager.default
        for name in cohereObsoleteFiles {
            let entryURL = repoDir.appendingPathComponent(name)
            guard fm.fileExists(atPath: entryURL.path) else { continue }
            try? fm.removeItem(at: entryURL)
        }
    }

    nonisolated static func isCohereCacheComplete(at repoDir: URL) -> Bool {
        let fm = FileManager.default
        for name in Self.cohereNanoBaseRequiredModels {
            let entryURL = repoDir.appendingPathComponent(name)
            var isDirectory: ObjCBool = false
            guard fm.fileExists(atPath: entryURL.path, isDirectory: &isDirectory) else {
                return false
            }
            if name.hasSuffix(".mlmodelc") {
                guard isDirectory.boolValue,
                      let contents = try? fm.contentsOfDirectory(atPath: entryURL.path),
                      !contents.isEmpty else {
                    return false
                }
            } else if isDirectory.boolValue {
                return false
            }
        }
        if let enumerator = fm.enumerator(at: repoDir, includingPropertiesForKeys: nil) {
            for case let itemURL as URL in enumerator {
                let fileName = itemURL.lastPathComponent
                if fileName.hasSuffix(".partial") || fileName.hasSuffix(".partial.etag") {
                    return false
                }
            }
        }
        return true
    }

    private static func directorySizeBytes(at directory: URL) -> Int64? {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: directory,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey]
        ) else {
            return nil
        }
        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            guard let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  values.isRegularFile == true,
                  let size = values.fileSize else {
                continue
            }
            total += Int64(size)
        }
        return total > 0 ? total : nil
    }
}
