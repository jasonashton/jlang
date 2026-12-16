import Foundation
import JlangReader

@MainActor @Observable
final class BackupManager {
    #if JLANG_FOLDER_BACKUPS
    private(set) var folder: FolderBackup?
    private(set) var folderIssue: String?

    func connect(_ url: URL) async {
        guard !busy else { return }
        busy = true
        do {
            let chosen = try await FolderBackup.connect(url)
            try chosen.save()
            folder = chosen
            folderIssue = nil
        } catch {
            busy = false
            self.error = "Couldn’t connect the folder. " + error.localizedDescription
            return
        }
        busy = false
        await saveToFolder()
    }

    func disconnect() {
        guard !busy else { return }
        do {
            try FolderBackup.forget()
            folder = nil
            folderIssue = nil
        } catch { self.error = error.localizedDescription }
    }

    func saveToFolder(automatic: Bool = false) async {
        guard !busy, var target = folder else { return }
        busy = true
        defer { busy = false }
        var writing = false
        do {
            let archive = try await create()
            defer { try? FileManager.default.removeItem(at: archive) }
            try Task.checkCancellation()
            writing = true
            let updated = try await target.publish(archive)
            try updated.save()
            folder = updated
            folderIssue = nil
        } catch is CancellationError {
            return
        } catch {
            if writing {
                target.enabled = false
                folder = target
                try? target.save()
                folderIssue = "Daily backups paused. Check storage and folder access, then reconnect. " + error.localizedDescription
            } else {
                folderIssue = "Couldn’t create the backup. " + error.localizedDescription
            }
            if !automatic { self.error = folderIssue }
        }
    }
    #endif
    private(set) var library: LibraryModel?
    private(set) var installation: Installation?
    private(set) var busy = false
    private(set) var receipt: CloudBackup.Receipt?
    private(set) var uploaded = false
    private var uploadFailed = false
    private(set) var automatic = UserDefaults.standard.data(forKey: "automaticBackupAccount") != nil
    private(set) var cloudIssue: String?
    var error: String?

    init() {
        do {
            let state = try Installation(root: .applicationSupportDirectory)
            load(state)
            #if JLANG_FOLDER_BACKUPS
            do {
                folder = try FolderBackup.load()
                if folder?.enabled == false { folderIssue = "Daily backups paused. Reconnect your backup folder." }
            } catch { folderIssue = "Couldn’t load saved access. Choose your folder again." }
            #endif
            if let data = UserDefaults.standard.data(forKey: "lastCloudReceipt") {
                receipt = try? JSONDecoder().decode(CloudBackup.Receipt.self, from: data)
            }
        } catch {
            let recovery = Installation.recovery(root: .applicationSupportDirectory)
            installation = recovery
            library = LibraryModel(directory: recovery.directory)
            setAutomatic(false)
        }
    }

    private func load(_ state: Installation) {
        BackupPreferences.activate(state)
        installation = state
        library = LibraryModel(directory: state.directory)
        automatic = UserDefaults.standard.data(forKey: "automaticBackupAccount") != nil
    }

    func setAutomatic(_ value: Bool) {
        do {
            let account = value ? try CloudBackup.account() : nil
            UserDefaults.standard.set(account, forKey: "automaticBackupAccount")
            automatic = value
            cloudIssue = nil
        } catch { self.error = error.localizedDescription }
    }

    func accountChanged() {
        setAutomatic(false)
        receipt = nil
        uploaded = false
        UserDefaults.standard.removeObject(forKey: "lastCloudReceipt")
        cloudIssue = CloudBackup.Failure.changed.localizedDescription
    }

    func refresh() async {
        guard let receipt else { return }
        do {
            let result = try await runDetached { try CloudBackup.uploaded(receipt) }
            guard receipt.name == self.receipt?.name else { return }
            uploaded = result
            uploadFailed = false
            cloudIssue = nil
        } catch is CancellationError {
            return
        } catch {
            guard receipt.name == self.receipt?.name else { return }
            uploaded = false
            uploadFailed = (error as? CloudBackup.Failure) == .failed
            cloudIssue = error.localizedDescription
        }
    }

    func automaticIfDue() async {
        #if JLANG_FOLDER_BACKUPS
        guard !busy, let library, library.isReady, !library.isBusy, let folder, folder.enabled,
              folder.saved.map(Calendar.current.isDateInToday) != true else { return }
        await saveToFolder(automatic: true)
        #else
        guard automatic, !busy, let library, library.isReady, !library.isBusy,
              let expected = UserDefaults.standard.data(forKey: "automaticBackupAccount") else { return }
        guard let current = try? CloudBackup.account() else {
            cloudIssue = CloudBackup.Failure.offline.localizedDescription
            return
        }
        guard current == expected else {
            setAutomatic(false)
            cloudIssue = CloudBackup.Failure.changed.localizedDescription
            return
        }
        if let receipt, receipt.account == expected, Calendar.current.isDateInToday(receipt.date) {
            if !uploaded { await refresh() }
            // Leave pending files to Drive. Retry a reported failure at most hourly.
            guard uploadFailed, Date().timeIntervalSince(receipt.date) >= 3600,
                  self.receipt?.name == receipt.name, automatic, !Task.isCancelled else { return }
        }
        await publish(automaticAccount: expected)
        #endif
    }

    func publish(automaticAccount: Data? = nil) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do {
            let account = try CloudBackup.account()
            if let automaticAccount, account != automaticAccount { throw CloudBackup.Failure.changed }
            let file = try await create()
            defer { try? FileManager.default.removeItem(at: file) }
            if let automaticAccount, UserDefaults.standard.data(forKey: "automaticBackupAccount") != automaticAccount { return }
            let published = try await runDetached { try CloudBackup.publish(file, account: account) }
            uploadFailed = false
            receipt = published
            uploaded = false
            UserDefaults.standard.set(try JSONEncoder().encode(published), forKey: "lastCloudReceipt")
            await refresh()
        } catch is CancellationError {
            return
        } catch {
            cloudIssue = error.localizedDescription
            if automaticAccount == nil { self.error = error.localizedDescription }
        }
    }

    private func create() async throws -> URL {
        guard let library, library.isReady, !library.isBusy else { throw BackupError.unavailable }
        let stamp = Date.now.ISO8601Format().replacingOccurrences(of: ":", with: "-")
        let file = FileManager.default.temporaryDirectory.appending(path: "jlang-\(stamp)-\(UUID()).zip")
        _ = try await BackupArchive.create(store: library.store, recorder: library.telemetry.recorder,
                                           settings: BackupPreferences.snapshot(), at: file)
        return file
    }

    func export() async throws -> URL {
        guard !busy else { throw BackupError.unavailable }
        busy = true
        defer { busy = false }
        return try await create()
    }

    func cloudFolder() async throws -> URL {
        guard !busy else { throw BackupError.unavailable }
        busy = true
        defer { busy = false }
        return try await runDetached { try CloudBackup.directory(account: CloudBackup.account()) }
    }

    func preview(_ url: URL) async throws -> PreparedBackup {
        guard !busy else { throw BackupError.unavailable }
        busy = true
        defer { busy = false }
        return try await CloudBackup.read(url)
    }

    func replace(with prepared: PreparedBackup?) async {
        defer { prepared?.discard() }
        guard let installation, let library, !busy, !library.isBusy else {
            error = "A library operation is still in progress. Please try again when it finishes."
            return
        }
        busy = true
        defer { busy = false }
        do {
            library.chapterAudio.stop()
            library.speech.stop()
            let telemetry = library.telemetry
            telemetry.end("restore")
            // A damaged outgoing journal must never prevent recovery.
            await telemetry.recorder.flush()
            let settings = BackupPreferences.snapshot()
            #if JLANG_FOLDER_BACKUPS
            // Revoke access before committing the library switch, including across crashes.
            try FolderBackup.forget()
            folder = nil
            folderIssue = nil
            #endif
            let next: Installation
            if let prepared {
                next = try installation.install(prepared, saving: settings)
            } else {
                next = try installation.undo(saving: settings)
            }
            setAutomatic(false)
            load(next)
        } catch { self.error = error.localizedDescription }
    }
}
