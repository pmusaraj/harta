import Foundation

/// Reads our bundled metadata, never private OS catalogs. Availability is checked by UIImage.
actor SymbolCatalog {
    static let shared = SymbolCatalog()

    private struct RawEntry: Sendable {
        let symbol: String
        let searchText: String
    }

    private static let posixLocale = Locale(identifier: "en_US_POSIX")
    private var rawLoadTask: Task<[RawEntry], Error>?
    private var allValidatedTask: Task<[SavedPlaceIcon], Error>?

    func matching(_ query: String) async throws -> [SavedPlaceIcon] {
        let tokens = Self.normalized(query).split(whereSeparator: \.isWhitespace)
        if tokens.isEmpty {
            return try await loadAllValidated()
        }
        let entries = try await loadRawEntries()
        try Task.checkCancellation()
        var matchedSymbols: [String] = []
        for (index, entry) in entries.enumerated() {
            if index & 511 == 0 { try Task.checkCancellation() }
            if tokens.allSatisfy({ entry.searchText.contains($0) }) {
                matchedSymbols.append(entry.symbol)
            }
        }
        try Task.checkCancellation()
        return matchedSymbols.compactMap { SavedPlaceIcon(systemName: $0) }
    }

    private func loadRawEntries() async throws -> [RawEntry] {
        if let rawLoadTask {
            return try await rawLoadTask.value
        }
        let task = Task<[RawEntry], Error> {
            guard let url = Bundle.main.url(forResource: "SymbolCatalog", withExtension: "json") else {
                throw CocoaError(.fileNoSuchFile)
            }
            let data = try Data(contentsOf: url)
            let metadata = try JSONDecoder().decode([String: [String]].self, from: data)
            var loaded: [RawEntry] = []
            loaded.reserveCapacity(metadata.count + SavedPlaceIcon.allCases.count)
            var seen = Set<String>()
            // Keep familiar place categories at the top, followed by the full catalog.
            let names = SavedPlaceIcon.allCases.map(\.symbol) + metadata.keys.sorted()
            for name in names {
                guard seen.insert(name).inserted else { continue }
                let title = SavedPlaceIcon.preset(forSymbol: name)?.title ?? name.replacing(".", with: " ")
                let text = ([name, title] + (metadata[name] ?? [])).joined(separator: " ")
                loaded.append(RawEntry(symbol: name, searchText: Self.normalized(text)))
            }
            return loaded
        }
        rawLoadTask = task
        do {
            return try await task.value
        } catch {
            rawLoadTask = nil
            throw error
        }
    }

    private func loadAllValidated() async throws -> [SavedPlaceIcon] {
        if let allValidatedTask {
            return try await allValidatedTask.value
        }
        let raw = try await loadRawEntries()
        let task = Task<[SavedPlaceIcon], Error> {
            raw.compactMap { SavedPlaceIcon(systemName: $0.symbol) }
        }
        allValidatedTask = task
        do {
            return try await task.value
        } catch {
            allValidatedTask = nil
            throw error
        }
    }

    static func matches(_ query: String, text: String) -> Bool {
        let tokens = normalized(query).split(whereSeparator: \.isWhitespace)
        let normalizedText = normalized(text)
        return tokens.allSatisfy { normalizedText.contains($0) }
    }

    private static func normalized(_ text: String) -> String {
        text.replacing(".", with: " ")
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: posixLocale)
    }
}
