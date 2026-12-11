import Foundation

enum SpeechEngine: String, CaseIterable, Identifiable, Sendable {
    case apple
    case parakeet
    case cohere

    static let preferenceKey = "speechEngine"

    var id: String { rawValue }

    var requiresDownload: Bool { self != .apple }

    var title: String {
        switch self {
        case .apple: "Apple Speech"
        case .parakeet: "Parakeet"
        case .cohere: "Cohere Transcribe 2 Nano"
        }
    }

    var detail: String {
        switch self {
        case .apple: "Built-in on-device speech recognition. No extra download."
        case .parakeet: "Fast on-device model · 25 European languages · ~220 MB"
        case .cohere: "Multilingual on-device model · 14 languages with auto-detect · ~505 MB"
        }
    }

    var approximateDownloadSize: String? {
        switch self {
        case .apple: nil
        case .parakeet: "~220 MB"
        case .cohere: "~505 MB"
        }
    }
}

enum SpeechEngineDownloadState: Equatable, Sendable {
    case builtIn
    case notDownloaded
    case downloading(Double)
    case downloaded(bytes: Int64?)
    case failed(String)

    var isReady: Bool {
        switch self {
        case .builtIn, .downloaded: true
        case .notDownloaded, .downloading, .failed: false
        }
    }

    var isDownloading: Bool {
        if case .downloading = self { return true }
        return false
    }
}
