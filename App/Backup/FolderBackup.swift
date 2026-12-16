#if JLANG_FOLDER_BACKUPS
import Foundation
import JlangReader

struct FolderBackup: Codable, Sendable {
    private(set) var name: String
    var id: UUID { destination.id }
    private let bookmark: Data
    private let destination: FolderDestination
    private(set) var saved: Date?
    private(set) var bytes: Int?
    var enabled = true

    private static let directory = URL.applicationSupportDirectory.appending(path: "BackupAccess", directoryHint: .isDirectory)
    private static var file: URL { directory.appending(path: "folder.json") }

    static func load() throws -> Self? {
        do { return try JSONDecoder().decode(Self.self, from: Data(contentsOf: file)) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return nil }
    }

    static func forget() throws {
        do { try FileManager.default.removeItem(at: file) }
        catch let error as CocoaError where error.code == .fileNoSuchFile { return }
    }

    func save() throws {
        var folder = Self.directory
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try folder.setResourceValues(values)
        try JSONEncoder().encode(self).write(to: Self.file, options: [.atomic, .completeFileProtection])
    }

    static func connect(_ folder: URL) async throws -> Self {
        try await coordinated(folder: folder) { directory in
            let bookmark = try folder.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)
            return Self(name: FolderDestination.displayPath(for: folder), bookmark: bookmark, destination: try FolderDestination(in: directory))
        }
    }

    // Build 41 stored only the leaf name. Resolve its existing bookmark silently.
    func displayPath() async -> String {
        guard let folder = try? resolvedFolder() else { return name }
        return FolderDestination.displayPath(for: folder)
    }

    private func resolvedFolder() throws -> URL {
        var stale = false
        let url = try URL(resolvingBookmarkData: bookmark, options: [.withoutUI], relativeTo: nil, bookmarkDataIsStale: &stale)
        guard !stale else { throw CocoaError(.fileWriteNoPermission) }
        return url
    }

    func publish(_ archive: URL) async throws -> Self {
        let url = try resolvedFolder()
        try Task.checkCancellation()
        var updated = self
        updated.bytes = try await Self.coordinated(folder: url) { directory in
            try destination.publish(archive, in: directory)
        }
        updated.name = FolderDestination.displayPath(for: url)
        updated.saved = Date()
        return updated
    }

    private static func coordinated<T: Sendable>(folder: URL, work: @escaping @Sendable (URL) throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(with: Result {
                    guard folder.startAccessingSecurityScopedResource() else { throw CocoaError(.fileWriteNoPermission) }
                    defer { folder.stopAccessingSecurityScopedResource() }
                    var failure: NSError?
                    var result: Result<T, Error>?
                    NSFileCoordinator().coordinate(writingItemAt: folder, options: [], error: &failure) { directory in
                        result = Result { try work(directory) }
                    }
                    if let failure { throw failure }
                    guard let result else { throw CocoaError(.fileWriteUnknown) }
                    return try result.get()
                })
            }
        }
    }
}
#endif
