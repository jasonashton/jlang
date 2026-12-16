import Foundation

/// Lazy-loaded, atomically persisted JSON file storage.
struct JSONFileStore<Value: Codable & Sendable> {
    let url: URL
    private var cached: Value?
    private var isLoaded = false

    init(url: URL) {
        self.url = url
    }

    /// Loads the stored value, returning `defaultValue` when the file does not exist yet.
    mutating func load(default makeDefault: () -> Value) throws -> Value {
        if let cached { return cached }
        let loaded: Value
        do {
            loaded = try JSONDecoder().decode(Value.self, from: Data(contentsOf: url))
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            loaded = makeDefault()
        }
        cached = loaded
        isLoaded = true
        return loaded
    }

    /// Loads the stored value if the file exists, or returns `nil` when absent.
    mutating func loadOptional() throws -> Value? {
        if isLoaded { return cached }
        do {
            let loaded = try JSONDecoder().decode(Value.self, from: Data(contentsOf: url))
            cached = loaded
            isLoaded = true
            return loaded
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            isLoaded = true
            cached = nil
            return nil
        }
    }

    /// Loads a derived cache tolerating missing or corrupt files.
    mutating func loadBestEffort(default makeDefault: () -> Value) -> Value {
        if let cached { return cached }
        let loaded = (try? Data(contentsOf: url)).flatMap {
            try? JSONDecoder().decode(Value.self, from: $0)
        } ?? makeDefault()
        cached = loaded
        isLoaded = true
        return loaded
    }

    /// Atomically writes `value` to disk, creating parent directories if needed.
    mutating func save(_ value: Value) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(value).write(to: url, options: .atomic)
        cached = value
        isLoaded = true
    }

    /// Best-effort atomic write for regenerable caches.
    mutating func saveBestEffort(_ value: Value) {
        cached = value
        isLoaded = true
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(value) {
            try? data.write(to: url, options: .atomic)
        }
    }
}
