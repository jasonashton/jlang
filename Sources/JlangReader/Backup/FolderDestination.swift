import Foundation

// Call inside a coordinated write on the selected folder. A bookmark alone can
// resolve to a replacement directory after a provider or account change.
public struct FolderDestination: Codable, Sendable {
    public let id: UUID

    // Only shorten the system's iCloud Drive root. Other providers retain
    // their entire URL path so two folders with the same leaf stay distinct.
    public static func displayPath(for folder: URL) -> String {
        let parts = folder.pathComponents
        if let root = parts.firstIndex(of: "Mobile Documents"),
           parts.dropFirst(root + 1).first == "com~apple~CloudDocs" {
            return (["iCloud Drive"] + parts.dropFirst(root + 2)).joined(separator: " / ")
        }
        return folder.path(percentEncoded: false)
    }

    private var marker: String { "jlang-folder-\(id.uuidString).txt" }
    private var contents: Data { Data("jlang backup folder \(id.uuidString)\nKeep this file for automatic backups.\n".utf8) }

    public init(in directory: URL) throws {
        id = UUID()
        try contents.write(to: directory.appending(path: marker), options: .withoutOverwriting)
    }

    public func publish(_ archive: URL, in directory: URL) throws -> Int {
        let token = directory.appending(path: marker)
        let info = try token.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard info.isRegularFile == true, info.isSymbolicLink != true, info.fileSize == contents.count,
              try Data(contentsOf: token) == contents else { throw CocoaError(.fileWriteNoPermission) }
        let fm = FileManager.default
        let target = directory.appending(path: archive.lastPathComponent)
        let partial = directory.appending(path: "jlang-\(UUID()).partial")
        defer { try? fm.removeItem(at: partial) }
        try fm.copyItem(at: archive, to: partial)
        guard let size = try archive.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              size == (try partial.resourceValues(forKeys: [.fileSizeKey]).fileSize) else { throw BackupError.incomplete }
        try fm.moveItem(at: partial, to: target)
        return size
    }
}
