import AVFoundation
import Foundation
import os

struct VoiceActivityTracker: Sendable {
    static let sampleRate: Double = 16_000
    static let maxDurationSeconds: Double = 20.0
    static let noSpeechTimeoutSeconds: Double = 8.0
    static let trailingSilenceSeconds: Double = 0.9
    static let minimumSpeechSeconds: Double = 0.15
    static let minimumUtteranceSamples: Int = 8_000

    private(set) var totalSamples: Int = 0
    private(set) var speechSamples: Int = 0
    private(set) var hasDetectedSpeech: Bool = false
    private(set) var lastSpeechSample: Int?
    private(set) var noiseFloor: Float = 0.01
    private(set) var calibrationFrames: Int = 0

    static func rms(of samples: [Float]) -> Float {
        guard !samples.isEmpty else { return 0 }
        var sum: Float = 0
        for sample in samples {
            sum += sample * sample
        }
        return sqrt(sum / Float(samples.count))
    }

    var elapsedSeconds: Double {
        Double(totalSamples) / Self.sampleRate
    }

    var shouldStop: Bool {
        let elapsed = elapsedSeconds
        if elapsed >= Self.maxDurationSeconds { return true }
        if !hasDetectedSpeech && elapsed >= Self.noSpeechTimeoutSeconds { return true }
        if hasDetectedSpeech, let lastSpeechSample {
            let trailing = Double(totalSamples - lastSpeechSample) / Self.sampleRate
            if trailing >= Self.trailingSilenceSeconds { return true }
        }
        return false
    }

    mutating func ingest(_ samples: [Float]) -> Bool {
        guard !samples.isEmpty else { return shouldStop }
        totalSamples += samples.count
        let level = Self.rms(of: samples)
        let threshold = min(0.12, max(0.015, noiseFloor * 2.8))

        if level >= threshold {
            speechSamples += samples.count
            if Double(speechSamples) / Self.sampleRate >= Self.minimumSpeechSeconds {
                hasDetectedSpeech = true
                lastSpeechSample = totalSamples
            }
        } else {
            let inCalibrationWindow = totalSamples <= 4_000
            if inCalibrationWindow { calibrationFrames += 1 }
            let alpha: Float = inCalibrationWindow ? 0.35 : 0.1
            let updated = noiseFloor * (1 - alpha) + level * alpha
            noiseFloor = min(0.06, max(0.004, updated))
        }

        return shouldStop
    }

    static func prepareForInference(_ samples: [Float], detectedSpeech: Bool, manualStop: Bool) -> [Float]? {
        guard detectedSpeech || manualStop else { return nil }
        guard samples.count >= 2_400 else { return nil }

        let maxSamples = Int(maxDurationSeconds * sampleRate)
        var prepared = samples

        let trailingPad = min(2_400, max(0, maxSamples - prepared.count))
        if trailingPad > 0 {
            prepared.append(contentsOf: repeatElement(0, count: trailingPad))
        }

        if prepared.count < minimumUtteranceSamples {
            prepared.append(contentsOf: repeatElement(0, count: minimumUtteranceSamples - prepared.count))
        }

        return prepared
    }
}

final class PCMFloatAudioConverter: @unchecked Sendable {
    private let converter: AVAudioConverter
    private let format: AVAudioFormat
    private let lock = NSLock()

    init(from input: AVAudioFormat) throws {
        guard let output = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: VoiceActivityTracker.sampleRate,
            channels: 1,
            interleaved: false
        ), let converter = AVAudioConverter(from: input, to: output) else {
            throw VoiceCommandError.audioUnavailable
        }
        self.format = output
        self.converter = converter
    }

    func convertToSamples(_ input: AVAudioPCMBuffer) throws -> [Float] {
        guard input.frameLength > 0 else { return [] }
        lock.lock()
        defer { lock.unlock() }

        let capacity = AVAudioFrameCount(
            ceil(Double(input.frameLength) * format.sampleRate / input.format.sampleRate)
        ) + 32
        guard let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else {
            throw VoiceCommandError.audioUnavailable
        }
        let source = SpeechAudioInput(buffer: input)
        var error: NSError?
        let result = converter.convert(to: output, error: &error) { _, status in
            source.take(status: status)
        }
        if let error { throw error }
        guard result != .error else { throw VoiceCommandError.audioUnavailable }
        let frameCount = Int(output.frameLength)
        guard frameCount > 0, let channelData = output.floatChannelData?[0] else { return [] }
        return Array(UnsafeBufferPointer(start: channelData, count: frameCount))
    }
}

final class PCMFloatRecorderBuffer: Sendable {
    private struct State {
        var samples: [Float] = []
        var tracker = VoiceActivityTracker()
        var capped = false
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    func append(_ chunk: [Float]) -> Bool {
        let maxSamples = Int(VoiceActivityTracker.maxDurationSeconds * VoiceActivityTracker.sampleRate)
        return lock.withLock { state in
            let remaining = maxSamples - state.samples.count
            if remaining <= 0 {
                state.capped = true
                return true
            }
            let slice = chunk.count > remaining ? Array(chunk.prefix(remaining)) : chunk
            state.samples.append(contentsOf: slice)
            let vadStop = state.tracker.ingest(slice)
            if state.samples.count >= maxSamples {
                state.capped = true
            }
            return vadStop || state.capped
        }
    }

    func finish(manualStop: Bool) -> [Float]? {
        let (samples, detectedSpeech) = lock.withLock { state in
            (state.samples, state.tracker.hasDetectedSpeech)
        }
        return VoiceActivityTracker.prepareForInference(samples, detectedSpeech: detectedSpeech, manualStop: manualStop)
    }
}
