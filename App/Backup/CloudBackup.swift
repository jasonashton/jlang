import Foundation
import JlangReader

enum CloudBackup {
    enum Failure: LocalizedError {
        case offline, changed, downloading, failed, conflict

        var errorDescription: String? {
            switch self {
            case .offline: "iCloud Drive is unavailable. Check your Apple Account, iCloud Drive and app permissions, or export a file."
            case .changed: "Your iCloud account changed. Re-enable automatic backups for this account."
            case .downloading: "Downloading the backup from iCloud. Try again after it finishes."
            case .failed: "iCloud couldn’t upload this backup. Check your storage and connection."
            case .conflict: "This file has conflicting versions. Choose an unmodified copy in Files."
            }
        }
    }

    struct Receipt: Codable, Sendable {
        let name: String
        let date: Date
        let bytes: Int64
        let account: Data
    }

    static func account() throws -> Data {
        guard let token = FileManager.default.ubiquityIdentityToken else { throw Failure.offline }
        // Apple's opaque token promises NSCoding. These bytes are only compared, never unarchived.
        let secure = (token as? NSSecureCoding).map { type(of: $0).supportsSecureCoding } ?? false
        return try NSKeyedArchiver.archivedData(withRootObject: token, requiringSecureCoding: secure)
    }

    static func directory(account expected: Data) throws -> URL {
        let fm = FileManager.default
        guard try account() == expected else { throw Failure.changed }
        guard let root = fm.url(forUbiquityContainerIdentifier: "iCloud.com.jasonashton.jlang") else { throw Failure.offline }
        let folder = root.appending(path: "Documents/Backups", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    static func publish(_ url: URL, account expected: Data) throws -> Receipt {
        let destination = try directory(account: expected).appending(path: url.lastPathComponent)
        let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard try account() == expected else { throw Failure.changed }
        try FileManager.default.setUbiquitous(true, itemAt: url, destinationURL: destination)
        return Receipt(name: destination.lastPathComponent, date: Date(), bytes: Int64(size), account: expected)
    }

    static func uploaded(_ receipt: Receipt) throws -> Bool {
        let url = try directory(account: receipt.account).appending(path: receipt.name)
        let state = try url.resourceValues(forKeys: [.ubiquitousItemIsUploadedKey, .ubiquitousItemUploadingErrorKey,
                                                     .ubiquitousItemHasUnresolvedConflictsKey])
        if state.ubiquitousItemHasUnresolvedConflicts == true { throw Failure.conflict }
        if state.ubiquitousItemUploadingError != nil { throw Failure.failed }
        return state.ubiquitousItemIsUploaded == true
    }

    static func read(_ url: URL) async throws -> PreparedBackup {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let local = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: local) }
        if FileManager.default.isUbiquitousItem(at: url) {
            let deadline = ContinuousClock.now + .seconds(60)
            var requested = false
            while true {
                var item = url
                item.removeAllCachedResourceValues()
                let state = try item.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey,
                    .ubiquitousItemHasUnresolvedConflictsKey, .ubiquitousItemDownloadingErrorKey])
                if state.ubiquitousItemHasUnresolvedConflicts == true { throw Failure.conflict }
                if state.ubiquitousItemDownloadingStatus == .current { break }
                if !requested {
                    try FileManager.default.startDownloadingUbiquitousItem(at: url)
                    requested = true
                } else if let error = state.ubiquitousItemDownloadingError { throw error }
                guard ContinuousClock.now < deadline else { throw Failure.downloading }
                try await Task.sleep(for: .milliseconds(500))
            }
        }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(with: Result { try coordinatedCopy(url, to: local) })
            }
        }
        return try await BackupArchive.prepare(from: local)
    }

    private static func coordinatedCopy(_ url: URL, to local: URL) throws {
        var coordination: NSError?
        var result: Result<Void, Error>?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordination) { source in
            result = Result { try FileManager.default.copyItem(at: source, to: local) }
        }
        if let coordination { throw coordination }
        guard let result else { throw BackupError.unavailable }
        try result.get()
    }
}
