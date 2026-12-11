import Foundation

enum AppConfiguration {
    static let routingEndpoint = url("https://api.stadiamaps.com/route/v1")
    static let routingCredit = url("https://stadiamaps.com/")
    static let searchEndpoint = url("https://api.stadiamaps.com/geocoding/v2")
    static let osmCredit = url("https://www.openstreetmap.org/copyright")
    static let tilesCredit = url("https://openmaptiles.org/")
    static let mapsCredit = url("https://openfreemap.org/")
    static let mapLibreCredit = url("https://github.com/maplibre/maplibre-native/blob/main/LICENSE.md")
    static let searchCredit = url("https://stadiamaps.com/attribution/")
    static let tomTomSearchEndpoint = url("https://api.tomtom.com/search/2")
    static let tomTomCredit = url("https://www.tomtom.com/")
    static let fluidAudioCredit = url("https://github.com/FluidInference/FluidAudio")
    static let parakeetCredit = url("https://huggingface.co/FluidInference/parakeet-redux-coreml")
    static let cohereTranscribeCredit = url("https://huggingface.co/CohereLabs/cohere-transcribe-2.0-nano")
    static let clientID = "com.musaraj.harta"

    static var userAgent: String {
        let version = (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return "Harta-iOS/\(version.flatMap { $0.isEmpty ? nil : $0 } ?? "0.1")"
    }

    static var stadiaAPIKey: String {
        apiKey(forInfoDictionaryKey: "StadiaMapsAPIKey")
    }

    static var tomTomAPIKey: String {
        apiKey(forInfoDictionaryKey: "TomTomAPIKey")
    }

    private static func apiKey(forInfoDictionaryKey key: String) -> String {
        let value = (Bundle.main.object(forInfoDictionaryKey: key) as? String ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return value.hasPrefix("$(") ? "" : value
    }

    static func authenticate(_ request: inout URLRequest, apiKey: String = stadiaAPIKey) throws {
        guard !apiKey.isEmpty else { throw StadiaServiceError.missingKey }
        request.setValue("Stadia-Auth \(apiKey)", forHTTPHeaderField: "Authorization")
    }

    static func url(_ value: String) -> URL {
        guard let url = URL(string: value) else {
            preconditionFailure("Invalid built-in URL: \(value)")
        }
        return url
    }
}
