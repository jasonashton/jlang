import Foundation

// Each restore gets its own directory. A single atomic pointer selects both data and
// preferences. Writers still finishing on the old store cannot touch the new one.
public struct Installation: Sendable {
    private struct Generation: Codable, Sendable {
        let id: UUID?
        let preferences: [String: String]
    }

    private struct Selection: Codable, Sendable {
        let activation: UUID
        let current: Generation
        let previous: Generation?
        var retired: Generation?
    }

    private let root: URL
    private var selection: Selection
    public private(set) var isRecovery = false
    public private(set) var hasSelection = true
    private var pending: URL { root.appending(path: "jlang-pending.json") }
    private var marker: URL { root.appending(path: "jlang-installation.json") }
    public var activation: UUID { selection.activation }
    public var directory: URL { directory(for: selection.current) }
    public var preferences: [String: String] { selection.current.preferences }
    public var canUndo: Bool { selection.previous != nil }

    private func directory(for generation: Generation) -> URL {
        root.appending(path: generation.id.map { "jlang-" + $0.uuidString } ?? "jlang", directoryHint: .isDirectory)
    }

    public init(root: URL) throws {
        self.root = root
        let url = root.appending(path: "jlang-installation.json")
        do {
            selection = try JSONDecoder().decode(Selection.self, from: Data(contentsOf: url))
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            selection = Selection(activation: UUID(), current: Generation(id: nil, preferences: [:]), previous: nil)
            hasSelection = false
            cleanPending()
            return
        }
        if !exists(selection.current) {
            guard let previous = selection.previous, exists(previous) else { throw BackupError.unavailable }
            selection = Selection(activation: UUID(), current: previous, previous: nil)
            try JSONEncoder().encode(selection).write(to: marker, options: .atomic)
        }
        cleanPending()
        if let retired = selection.retired, retired.id != selection.current.id, retired.id != selection.previous?.id || !canUndo {
            try? FileManager.default.removeItem(at: directory(for: retired))
        }
    }

    private func exists(_ generation: Generation) -> Bool {
        var directoryFlag: ObjCBool = false
        return FileManager.default.fileExists(atPath: directory(for: generation).path, isDirectory: &directoryFlag)
            && directoryFlag.boolValue
    }

    private func cleanPending() {
        guard let data = try? Data(contentsOf: pending), let id = try? JSONDecoder().decode(UUID.self, from: data) else { return }
        if id != selection.current.id && id != selection.previous?.id {
            try? FileManager.default.removeItem(at: directory(for: Generation(id: id, preferences: [:])))
        }
        try? FileManager.default.removeItem(at: pending)
    }

    // Leave unidentified directories untouched when the pointer cannot be read.
    public static func recovery(root: URL) -> Installation {
        let blank = Generation(id: UUID(), preferences: [:])
        var state = Installation(root: root, selection: Selection(activation: UUID(), current: blank, previous: nil))
        state.isRecovery = true
        return state
    }

    private init(root: URL, selection: Selection) {
        self.root = root
        self.selection = selection
    }

    public func install(_ backup: PreparedBackup, saving settings: [String: String]) throws -> Installation {
        let id = UUID()
        let next = Generation(id: id, preferences: backup.preferences)
        let destination = directory(for: next)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try JSONEncoder().encode(id).write(to: pending, options: .atomic)
        defer { try? FileManager.default.removeItem(at: pending) }
        try FileManager.default.moveItem(at: backup.directory, to: destination)
        do {
            let result = try switchTo(next, saving: settings, retiring: selection.previous)
            if let prior = selection.previous, prior.id != selection.current.id {
                try? FileManager.default.removeItem(at: directory(for: prior))
            }
            return result
        } catch {
            try? FileManager.default.removeItem(at: destination)
            throw error
        }
    }

    public func undo(saving settings: [String: String]) throws -> Installation {
        guard let previous = selection.previous else { throw BackupError.unavailable }
        return try switchTo(previous, saving: settings)
    }

    private func switchTo(_ next: Generation, saving settings: [String: String], retiring: Generation? = nil) throws -> Installation {
        guard exists(next) else { throw BackupError.unavailable }
        let old = Generation(id: selection.current.id, preferences: settings)
        let state = Selection(activation: UUID(), current: next, previous: isRecovery ? nil : old, retired: retiring)
        try JSONEncoder().encode(state).write(to: marker, options: .atomic)
        return Installation(root: root, selection: state)
    }
}
