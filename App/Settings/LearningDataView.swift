import JlangReader
import SwiftUI

struct LearningDataView: View {
    @Environment(LibraryModel.self) private var library
    private var telemetry: LearningTelemetry { library.telemetry }
    private var recorder: LearningRecorder { telemetry.recorder }
    @State private var stats: LearningJournal.Statistics?
    @State private var export: URL?
    @State private var visible = false
    @State private var busy = false
    @State private var confirmClear = false
    @State private var error: String?

    var body: some View {
        Form {
            Section {
                Toggle("Record learning activity", isOn: Binding(get: { recorder.enabled }, set: { value in
                    telemetry.end("collection")
                    recorder.setEnabled(value)
                    refresh()
                }))
                if let stats {
                    LabeledContent("Events", value: stats.count.formatted())
                    LabeledContent("Storage", value: ByteCountFormatter.string(fromByteCount: stats.bytes, countStyle: .file))
                }
                if recorder.dropped > 0 {
                    Text("Couldn’t save \(recorder.dropped) events this session.").foregroundStyle(.orange)
                }
            } footer: {
                Text("Records reading, possible grammatical forms, help, playback and review activity on this device until cleared. The local database is excluded from Apple device backups. Every jlang backup ZIP includes learning events as JSONL. Pausing leaves your study stats and review schedule unchanged.")
            }
            .listRowBackground(Paper.surface)
            Section {
                if let export {
                    ShareLink("Share JSONL file", item: export)
                } else {
                    Button("Prepare export") { prepareExport() }
                        .disabled(stats?.count == 0)
                }
                Button("Clear learning data", role: .destructive) { confirmClear = true }
            } footer: {
                Text("Exports include timestamps, book identifiers, review state and coded word-family patterns that can reveal your study habits. They exclude book text, audio, notes and credentials.")
            }
            .listRowBackground(Paper.surface)
        }
        .paperForm()
        .navigationTitle("Learning data")
        .disabled(busy)
        .overlay { if busy { ProgressView() } }
        .onAppear {
            visible = true
            refresh()
        }
        .onDisappear {
            visible = false
            removeExport()
        }
        .confirmationDialog("Clear all recorded events?", isPresented: $confirmClear) {
            Button("Clear learning data", role: .destructive) {
                telemetry.end("clear")
                refresh { try await recorder.clear() }
            }
        } message: {
            Text("Your books, vocabulary, study stats and reviews will stay. Existing backups, shared files and the previous library won’t be changed.")
        }
        .errorAlert("Learning data", message: $error)
    }

    private func removeExport() {
        if let export { try? FileManager.default.removeItem(at: export) }
        export = nil
    }

    private func prepareExport() {
        let url = FileManager.default.temporaryDirectory.appending(path: "jlang-\(UUID()).jsonl")
        refresh {
            do {
                try await recorder.export(to: url)
                if visible { export = url }
                else { try? FileManager.default.removeItem(at: url) }
            } catch {
                try? FileManager.default.removeItem(at: url)
                throw error
            }
        }
    }

    private func refresh(_ operation: @escaping () async throws -> Void = {}) {
        removeExport()
        busy = true
        Task {
            defer { busy = false }
            do {
                try await operation()
                stats = try await recorder.statistics()
            } catch {
                self.error = "Couldn’t access learning data. Check available storage and try again."
            }
        }
    }
}
