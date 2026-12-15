import CryptoKit
import DeviceCheck
import Foundation
import os

protocol ProxyAuthorizing: Sendable {
    func authorizationHeader(forceRefresh: Bool) async throws -> String
}

extension ProxyAuthorizing {
    func authorizationHeader() async throws -> String {
        try await authorizationHeader(forceRefresh: false)
    }
}

protocol AppAttestProviding: Sendable {
    var isSupported: Bool { get }
    func generateKey() async throws -> String
    func attestKey(_ keyId: String, clientDataHash: Data) async throws -> Data
    func generateAssertion(_ keyId: String, clientDataHash: Data) async throws -> Data
}

struct AppleAppAttestProvider: AppAttestProviding {
    var isSupported: Bool {
        DCAppAttestService.shared.isSupported
    }

    func generateKey() async throws -> String {
        try await DCAppAttestService.shared.generateKey()
    }

    func attestKey(_ keyId: String, clientDataHash: Data) async throws -> Data {
        try await DCAppAttestService.shared.attestKey(keyId, clientDataHash: clientDataHash)
    }

    func generateAssertion(_ keyId: String, clientDataHash: Data) async throws -> Data {
        try await DCAppAttestService.shared.generateAssertion(keyId, clientDataHash: clientDataHash)
    }
}

enum ProxyAuthError: LocalizedError, Equatable, Sendable {
    case unsupported
    case unauthorized
    case badResponse
    case httpError(Int)

    var errorDescription: String? {
        switch self {
        case .unsupported:
            "App Attest is unavailable on this device and no development token is configured."
        case .unauthorized:
            "Proxy authentication was rejected."
        case .badResponse:
            "The proxy authentication service returned an unexpected response."
        case .httpError(let code):
            "Proxy authentication failed (HTTP \(code))."
        }
    }
}

/// Manages Apple App Attest registration and short-lived Bearer JWT sessions for Harta's proxy.
actor ProxyAuthSession: ProxyAuthorizing {
    private struct ChallengeResponse: Decodable {
        let challenge: String
        let expiresIn: Int
    }

    private struct TokenResponse: Decodable {
        let token: String
        let expiresIn: Int
    }

    private struct AttestPayload: Encodable {
        let keyId: String
        let attestation: String
        let challenge: String
    }

    private struct AssertPayload: Encodable {
        let keyId: String
        let assertion: String
        let clientData: String
    }

    private struct AssertClientData: Encodable {
        let challenge: String
        let keyId: String
    }

    private static let sharedLock = OSAllocatedUnfairLock<[URL: ProxyAuthSession]>(initialState: [:])

    static func shared(for baseURL: URL) -> ProxyAuthSession {
        sharedLock.withLock { registry in
            if let existing = registry[baseURL] {
                return existing
            }
            let created = ProxyAuthSession(baseURL: baseURL)
            registry[baseURL] = created
            return created
        }
    }

    private let baseURL: URL
    private let session: URLSession
    private let attestProvider: any AppAttestProviding
    private let devToken: String
    private let userDefaults: UserDefaults
    private let keyStorageKey: String

    private var cachedToken: String?
    private var cachedTokenExpiry: Date?
    private var refreshTask: Task<String, Error>?

    init(
        baseURL: URL,
        session: URLSession = .shared,
        attestProvider: any AppAttestProviding = AppleAppAttestProvider(),
        devToken: String = AppConfiguration.proxyDevToken,
        userDefaultsSuiteName: String? = nil
    ) {
        self.baseURL = baseURL
        self.session = session
        self.attestProvider = attestProvider
        self.devToken = devToken
        self.userDefaults = userDefaultsSuiteName.flatMap { UserDefaults(suiteName: $0) } ?? .standard
        let host = baseURL.host?.lowercased() ?? "default"
        let portSuffix = baseURL.port.map { ":\($0)" } ?? ""
        self.keyStorageKey = "harta.proxy.attestKeyId.\(host)\(portSuffix)"
    }

    func authorizationHeader(forceRefresh: Bool = false) async throws -> String {
        if !forceRefresh,
           let cachedToken,
           let cachedTokenExpiry,
           cachedTokenExpiry.timeIntervalSinceNow > 60 {
            return "Bearer \(cachedToken)"
        }

        if forceRefresh {
            cachedToken = nil
            cachedTokenExpiry = nil
        }

        if let refreshTask {
            return try await refreshTask.value
        }

        let task = Task { try await fetchFreshAuthorizationHeader() }
        refreshTask = task
        do {
            let header = try await task.value
            refreshTask = nil
            return header
        } catch {
            refreshTask = nil
            throw error
        }
    }

    private func fetchFreshAuthorizationHeader() async throws -> String {
        guard attestProvider.isSupported else {
            let trimmedDev = devToken.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedDev.isEmpty else {
                throw ProxyAuthError.unsupported
            }
            return "Bearer \(trimmedDev)"
        }

        if let storedKeyId = userDefaults.string(forKey: keyStorageKey),
           !storedKeyId.isEmpty {
            do {
                return try await assertAndExchangeToken(keyId: storedKeyId)
            } catch ProxyAuthError.unauthorized {
                // Server evicted or does not recognize the stored key; re-attest cleanly.
                userDefaults.removeObject(forKey: keyStorageKey)
            }
        }

        return try await attestNewKey()
    }

    private func attestNewKey() async throws -> String {
        let challenge = try await fetchChallenge()
        let keyId = try await attestProvider.generateKey()
        let clientDataHash = Data(SHA256.hash(data: Data(challenge.utf8)))
        let attestation = try await attestProvider.attestKey(keyId, clientDataHash: clientDataHash)

        let payload = AttestPayload(
            keyId: keyId,
            attestation: attestation.base64EncodedString(),
            challenge: challenge
        )
        let response: TokenResponse = try await postJSON(path: "v1/auth/attest", body: payload)
        userDefaults.set(keyId, forKey: keyStorageKey)
        cache(tokenResponse: response)
        return "Bearer \(response.token)"
    }

    private func assertAndExchangeToken(keyId: String) async throws -> String {
        let challenge = try await fetchChallenge()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let clientDataBytes = try encoder.encode(AssertClientData(challenge: challenge, keyId: keyId))
        guard let clientDataString = String(data: clientDataBytes, encoding: .utf8) else {
            throw ProxyAuthError.badResponse
        }
        let clientDataHash = Data(SHA256.hash(data: clientDataBytes))
        let assertion = try await attestProvider.generateAssertion(keyId, clientDataHash: clientDataHash)

        let payload = AssertPayload(
            keyId: keyId,
            assertion: assertion.base64EncodedString(),
            clientData: clientDataString
        )
        let response: TokenResponse = try await postJSON(path: "v1/auth/assert", body: payload)
        cache(tokenResponse: response)
        return "Bearer \(response.token)"
    }

    private func cache(tokenResponse: TokenResponse) {
        cachedToken = tokenResponse.token
        cachedTokenExpiry = Date.now.addingTimeInterval(TimeInterval(max(60, tokenResponse.expiresIn)))
    }

    private func fetchChallenge() async throws -> String {
        let url = baseURL.appending(path: "v1/auth/challenge")
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.httpMethod = "POST"
        request.setValue(AppConfiguration.userAgent, forHTTPHeaderField: "User-Agent")
        let (data, response) = try await session.data(for: request)
        try validateHTTPResponse(response)
        let decoded = try JSONDecoder().decode(ChallengeResponse.self, from: data)
        guard !decoded.challenge.isEmpty else {
            throw ProxyAuthError.badResponse
        }
        return decoded.challenge
    }

    private func postJSON<Body: Encodable, Output: Decodable>(path: String, body: Body) async throws -> Output {
        let url = baseURL.appending(path: path)
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(AppConfiguration.userAgent, forHTTPHeaderField: "User-Agent")
        request.httpBody = try JSONEncoder().encode(body)
        let (data, response) = try await session.data(for: request)
        try validateHTTPResponse(response)
        return try JSONDecoder().decode(Output.self, from: data)
    }

    private func validateHTTPResponse(_ response: URLResponse) throws {
        guard let http = response as? HTTPURLResponse else {
            throw ProxyAuthError.badResponse
        }
        switch http.statusCode {
        case 200..<300:
            return
        case 401, 403:
            throw ProxyAuthError.unauthorized
        default:
            throw ProxyAuthError.httpError(http.statusCode)
        }
    }
}
