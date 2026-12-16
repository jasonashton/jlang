import JlangReader
import SwiftUI
import UniformTypeIdentifiers

struct BackupView: View {
    @Environment(BackupManager.self) private var manager
    @Environment(LibraryModel.self) private var library
    @State private var selecting = false
    @State private var choosingFolder = false
    @State private var folderPath: String?
    @State private var folder: URL?
    @State private var export: URL?
    @State private var prepared: PreparedBackup?
    @State private var confirming = false
    @State private var undoing = false
    @State private var visible = false
    @State private var eventCount: Int?
    @State private var cards = 0
    @State private var reviews = 0

    var body: some View {
        @Bindable var manager = manager
        Form {
            if let prepared {
                preview(prepared)
            } else {
                backupOptions
            }
        }
        .paperForm()
        .navigationTitle(prepared == nil ? "Backup & Restore" : "Review Backup")
        .navigationBarTitleDisplayMode(.inline)
        .disabled(manager.busy)
        .navigationBarBackButtonHidden(manager.busy)
        .overlay { if manager.busy { ProgressView().padding().background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14)) } }
        .interactiveDismissDisabled(manager.busy)
        .onAppear { visible = true }
        .onDisappear {
            visible = false
            prepared?.discard()
            prepared = nil
            if let export { try? FileManager.default.removeItem(at: export) }
            export = nil
        }
        .task {
            guard !recovering else { return }
            cards = (try? await library.store.savedVocabulary().count) ?? 0
            cards += (try? await library.store.importedPhrases().count) ?? 0
            reviews = (try? await library.store.enrolledReviews().count) ?? 0
            #if !JLANG_FOLDER_BACKUPS
            await manager.refresh()
            #endif
        }
        .fileImporter(isPresented: $selecting, allowedContentTypes: [.zip]) { result in
            Task {
                do {
                    let candidate = try await manager.preview(result.get())
                    if !recovering { eventCount = try? await library.telemetry.recorder.statistics().count }
                    guard visible else { candidate.discard(); return }
                    prepared?.discard()
                    prepared = candidate
                } catch { manager.error = error.localizedDescription }
            }
        }
        .fileDialogDefaultDirectory(folder)
        .confirmationDialog("Replace your library and settings?", isPresented: $confirming) {
            Button("Restore Backup", role: .destructive) {
                guard let candidate = prepared else { return }
                prepared = nil
                Task { await manager.replace(with: candidate) }
            }
        } message: { Text(recovering ? "The verified backup will become your active library." : "Changes since the snapshot won’t be merged. You can switch back until your next restore.") }
        .confirmationDialog("Switch libraries and settings?", isPresented: $undoing) {
            Button("Switch to previous library", role: .destructive) { Task { await manager.replace(with: nil) } }
        } message: { Text("The current library will become the previous library.") }
        .errorAlert("Backup & Restore", message: $manager.error)
    }

    private var recovering: Bool { manager.installation?.isRecovery == true }

    @ViewBuilder
    private var backupOptions: some View {
        if recovering {
            Text("The library couldn’t be opened. Try reopening jlang or choose a trusted backup to recover your data. Unidentified library files will be preserved.")
        } else {
            saveOptions
        }
        restoreOptions
    }

    @ViewBuilder
    private var saveOptions: some View {
        #if JLANG_FOLDER_BACKUPS
        Section {
            if let destination = manager.folder {
                VStack(alignment: .leading, spacing: 5) {
                    Text("Folder").font(.subheadline).foregroundStyle(Paper.secondary)
                    Text(verbatim: folderPath ?? destination.name)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
                .task(id: destination.id) {
                    folderPath = nil
                    let path = await destination.displayPath()
                    if !Task.isCancelled { folderPath = path }
                }
                if let saved = destination.saved {
                    LabeledContent("Last saved") { Text(saved, format: .dateTime.month().day().hour().minute()) }
                }
                if let bytes = destination.bytes {
                    LabeledContent("ZIP size", value: ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file))
                }
                if destination.enabled {
                    Button("Back Up Now", systemImage: "arrow.up.doc") { Task { await manager.saveToFolder() } }
                }
            }
            if let issue = manager.folderIssue { Text(issue).foregroundStyle(.orange) }
            Button(manager.folder == nil ? "Choose Backup Folder" : "Reconnect or Change Folder", systemImage: "folder") {
                choosingFolder = true
            }
            .fileImporter(isPresented: $choosingFolder, allowedContentTypes: [.folder]) { result in
                switch result {
                case .success(let url): Task { await manager.connect(url) }
                case .failure(let error): manager.error = error.localizedDescription
                }
            }
            if manager.folder != nil {
                Button("Disconnect Folder", role: .destructive) { manager.disconnect() }
            }
        } header: {
            Text("Daily folder backups")
        } footer: {
            Text("Choose a private folder to save an unencrypted ZIP now and daily while jlang is open. Includes books and learning history. Keep the jlang-folder text file for access checks. Old ZIPs stay until you delete them. Check Finder to confirm sync.")
        }
        .listRowBackground(Paper.surface)
        #else
        Section {
            Toggle("Automatic iCloud backups", isOn: Binding(get: { manager.automatic }, set: { value in
                manager.setAutomatic(value)
                if value { Task { await manager.automaticIfDue() } }
            }))
            Button("Back Up Now", systemImage: "icloud.and.arrow.up") {
                Task { await manager.publish() }
            }
            if let receipt = manager.receipt {
                LabeledContent(manager.uploaded ? "Uploaded" : "Last saved to Drive") {
                    Text(receipt.date, format: .dateTime.month().day().year().hour().minute())
                }
                LabeledContent("Archive size", value: ByteCountFormatter.string(fromByteCount: receipt.bytes, countStyle: .file))
                if !manager.uploaded {
                    Text("Upload not confirmed").foregroundStyle(Paper.secondary)
                    Button("Check upload status") { Task { await manager.refresh() } }
                }
            }
            if let issue = manager.cloudIssue { Text(issue).foregroundStyle(.orange) }
        } header: {
            Text("iCloud Drive")
        } footer: {
            Text("Automatic backups run once a day while jlang is open. Each ZIP stays in iCloud Drive → jlang → Backups until you remove it. Keep an independent copy on your Mac.")
        }
        .listRowBackground(Paper.surface)

        #endif

        Section {
            if let export {
                ShareLink("Share or save ZIP", item: export)
            } else {
                Button("Export Backup", systemImage: "square.and.arrow.up") {
                    Task {
                        do {
                            let file = try await manager.export()
                            if visible { export = file }
                            else { try? FileManager.default.removeItem(at: file) }
                        } catch { manager.error = error.localizedDescription }
                    }
                }
            }
        } footer: {
            Text("Backups include books, notes, vocabulary, reviews, settings and learning history. ZIP files are unencrypted. Keep them private. API keys are excluded.")
        }
        .listRowBackground(Paper.surface)
    }

    private var restoreOptions: some View {
        Section {
            #if !JLANG_FOLDER_BACKUPS
            Button("Restore from iCloud Drive", systemImage: "icloud.and.arrow.down") {
                Task {
                    do {
                        let destination = try await manager.cloudFolder()
                        guard visible else { return }
                        folder = destination
                        selecting = true
                    } catch { manager.error = error.localizedDescription }
                }
            }
            #endif
            Button("Restore from File", systemImage: "folder") {
                folder = nil
                selecting = true
            }
            if manager.installation?.canUndo == true {
                Button("Switch to previous library") { undoing = true }
            }
        } header: {
            Text("Restore")
        } footer: {
            if !recovering { Text("Review a backup before replacing this library. The previous library stays on this device until the next restore. Automatic backups turn off after a restore.") }
        }
        .listRowBackground(Paper.surface)
    }

    private func preview(_ backup: PreparedBackup) -> some View {
        Section("Verified backup") {
            LabeledContent("Created") { Text(backup.date, format: .dateTime.year().month().day().hour().minute()) }
            LabeledContent("Books", value: "\(library.books.count) → \(backup.summary.books)")
            LabeledContent("Vocabulary", value: "\(cards) → \(backup.summary.cards)")
            LabeledContent("Review cards", value: "\(reviews) → \(backup.summary.reviews)")
            LabeledContent("Learning events", value: "\(eventCount?.formatted() ?? "—") → \(backup.summary.events.formatted())")
            if let title = backup.summary.currentTitle, let sentence = backup.summary.sentence {
                Text("Resume \(title) at sentence \(sentence).")
            }
            Text("Only restore a file you trust. Verification checks for damaged data and cannot establish who created the archive.")
                .font(.footnote)
                .foregroundStyle(Paper.secondary)
            Button("Restore This Backup", role: .destructive) { confirming = true }
            Button("Cancel") {
                backup.discard()
                prepared = nil
            }
        }
        .listRowBackground(Paper.surface)
    }
}
