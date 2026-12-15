import JlangReader
import SwiftUI
import UniformTypeIdentifiers

struct LingQImportView: View {
    let model: ReaderModel

    @State private var showsFiles = false
    @State private var working = false
    @State private var source: LingQImport?
    @State private var preview: LingQImportSummary?
    @State private var fileNames: [String] = []
    @State private var error: String?
    @State private var importMessage: String?
    @State private var streakMessage: String?
    @State private var streakCount = ""
    @State private var lastGoal: GoalDay?
    @State private var confirmsStreak = false
    @State private var csvStatus = LingQImport.CSVStatus.unspecified

    private enum GoalDay: String, CaseIterable {
        case today = "Today"
        case yesterday = "Yesterday"
    }

    var body: some View {
        Form {
            Section {
                Picker("CSV levels", selection: $csvStatus) {
                    Text("Unspecified").tag(LingQImport.CSVStatus.unspecified)
                    Text("1–3 · Learning").tag(LingQImport.CSVStatus.learning)
                    Text("4 · Learned").tag(LingQImport.CSVStatus.learned)
                    Text("Known (✓)").tag(LingQImport.CSVStatus.known)
                }
                .onChange(of: csvStatus) { _, _ in
                    source = nil
                    preview = nil
                    fileNames = []
                    importMessage = nil
                }
                Button {
                    showsFiles = true
                } label: {
                    Label("Choose LingQ files", systemImage: "folder")
                }
                .accessibilityIdentifier("chooseLingQFiles")
                ForEach(fileNames.indices, id: \.self) { index in
                    Text(fileNames[index]).font(.subheadline).foregroundStyle(Paper.secondary)
                }
            } header: {
                Text("Vocabulary")
            } footer: {
                Text("For filtered CSV exports, choose the levels in that batch before selecting files. Cards JSON supplies the levels automatically. You can also select Known Words JSON.")
            }
            .listRowBackground(Paper.surface)

            if let source, let preview, !source.entries.isEmpty {
                vocabularyPreview(source, preview: preview)
            }
            if let importMessage {
                Section { Label(importMessage, systemImage: "checkmark.circle") }
                    .listRowBackground(Paper.surface)
            }
            if let source, source.skippedRecords > 0 || source.hasPartialCards {
                Section("Export notes") {
                    if source.skippedRecords > 0 {
                        Text("\(source.skippedRecords) blank or non-Polish records were skipped.")
                    }
                    if source.hasPartialCards {
                        Text("Some cards pages are missing. Select the remaining JSON pages to import the full list.")
                    }
                }
                .listRowBackground(Paper.surface)
            }

            streakSection

            NavigationLink("Browse imported phrases") {
                ImportedPhrasesView(model: model)
            }
            .listRowBackground(Paper.surface)

            Section("Reading position") {
                Text("Re-import your current EPUB. In the reader, open Contents, search for a few Polish words from your current sentence, and tap the match to save your place.")
                    .font(.footnote)
                    .foregroundStyle(Paper.secondary)
            }
            .listRowBackground(Paper.surface)

            Section("Get your export") {
                Link("LingQ vocabulary export guide",
                     destination: URL(string: "https://forum.lingq.com/t/importing-exporting-vocabulary/2622111/1")!)
                Link("Open Polish Cards JSON",
                     destination: URL(string: "https://www.lingq.com/api/v2/pl/cards/")!)
                Link("Open Polish Known Words JSON",
                     destination: URL(string: "https://www.lingq.com/api/languages/pl/known-words/")!)
                Link("Open Polish study-stats JSON",
                     destination: URL(string: "https://www.lingq.com/api/v2/pl/study-stats/")!)
                Text("Open the JSON links in a browser signed in to LingQ and save the responses as files.")
                    .font(.footnote)
                    .foregroundStyle(Paper.secondary)
            }
            .listRowBackground(Paper.surface)

            if working { ProgressView().frame(maxWidth: .infinity) }
        }
        .disabled(working)
        .scrollDismissesKeyboard(.interactively)
        .scrollContentBackground(.hidden)
        .background(Paper.background)
        .foregroundStyle(Paper.ink)
        .navigationTitle("Import from LingQ")
        .navigationBarTitleDisplayMode(.inline)
        .fileImporter(isPresented: $showsFiles, allowedContentTypes: [.commaSeparatedText, .json, .plainText],
                      allowsMultipleSelection: true) { selection in
            handle(selection)
        }
        .alert("Transfer LingQ streak?", isPresented: $confirmsStreak) {
            Button("Transfer") { transferStreak() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Use the current Polish streak from LingQ. This sets the carried-over streak and keeps your jlang activity.")
        }
        .alert("Couldn’t import from LingQ", isPresented: Binding(
            get: { error != nil }, set: { if !$0 { error = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(error ?? "")
        }
    }

    private func vocabularyPreview(_ source: LingQImport, preview: LingQImportSummary) -> some View {
        Section("Vocabulary preview") {
            LabeledContent("Learning", value: source.entries.filter { !$0.known && !$0.isPhrase }.count.formatted())
            LabeledContent("Known", value: source.entries.filter { $0.known && !$0.isPhrase }.count.formatted())
            let studied = source.entries.filter { $0.knownOrigin == .learnedThroughStudy && !$0.isPhrase }.count
            if studied > 0 {
                LabeledContent("Learned through study", value: studied.formatted())
            }
            LabeledContent("Phrases", value: source.entries.filter(\.isPhrase).count.formatted())
            LabeledContent("New entries", value: preview.new.formatted())
            LabeledContent("Updated entries", value: preview.updated.formatted())
            LabeledContent("Unchanged entries", value: preview.unchanged.formatted())
            let examples = source.entries.lazy.filter { !$0.meanings.isEmpty }.prefix(3)
            ForEach(Array(examples)) { entry in
                VStack(alignment: .leading, spacing: 4) {
                    Text(entry.term).fontWeight(.semibold)
                    Text(entry.meanings.joined(separator: " · "))
                        .font(.footnote)
                        .foregroundStyle(Paper.secondary)
                        .lineLimit(2)
                }
            }
            Text("Your jlang edits take precedence. Explicit levels can correct earlier LingQ imports.")
                .font(.footnote)
                .foregroundStyle(Paper.secondary)

            Button("Import vocabulary") {
                perform {
                    let result = try await model.importLingQ(source)
                    importMessage = "Imported \(result.new.formatted()) new and \(result.updated.formatted()) updated entries."
                    self.preview = try await model.previewLingQ(source)
                }
            }
            .disabled(preview.new + preview.updated == 0)
            .accessibilityIdentifier("confirmLingQVocabulary")
        }
        .listRowBackground(Paper.surface)
    }

    private var streakSection: some View {
        Section {
            TextField("Current streak in days", text: $streakCount)
                .keyboardType(.numberPad)
                .accessibilityIdentifier("lingQStreakCount")
            Picker("Last LingQ goal met", selection: $lastGoal) {
                Text("Choose").tag(nil as GoalDay?)
                ForEach(GoalDay.allCases, id: \.self) { day in
                    Text(day.rawValue).tag(Optional(day))
                }
            }
            .accessibilityIdentifier("lingQStreakLastDay")
            Button("Transfer streak") { confirmsStreak = true }
                .disabled(Int(streakCount).map(LingQImport.validStreak) != true || lastGoal == nil)
            if let streakMessage { Label(streakMessage, systemImage: "checkmark.circle") }
            if source?.streakDays == 0 {
                Text("The selected study-stats file shows no current streak.").font(.footnote)
            }
        } header: {
            Text("Streak at switch")
        } footer: {
            Text("Transfer this on the day you switch. If you last met your LingQ goal yesterday, study in jlang today to keep the streak going.")
        }
        .listRowBackground(Paper.surface)
    }

    private func handle(_ selection: Result<[URL], any Error>) {
        perform {
            let urls = try selection.get()
            guard !urls.isEmpty else { return }
            let csvStatus = self.csvStatus
            let next = try await Task.detached(priority: .userInitiated) {
                try LingQImport.read(from: urls, csvStatus: csvStatus)
            }.value
            let summary = try await model.previewLingQ(next)
            source = next
            preview = summary
            fileNames = urls.map(\.lastPathComponent)
            importMessage = nil
            if let days = next.streakDays {
                streakCount = days > 0 ? String(days) : ""
                lastGoal = nil
                streakMessage = nil
            }
            if next.entries.isEmpty, next.streakDays == nil {
                importMessage = "No Polish vocabulary entries found."
            }
        }
    }

    private func transferStreak() {
        guard let days = Int(streakCount), let lastGoal else { return }
        perform {
            try await model.transferLingQStreak(days: days, lastGoalWasToday: lastGoal == .today)
            streakMessage = "Transferred \(days.formatted()) \(days == 1 ? "day" : "days")."
        }
    }

    private func perform(_ action: @escaping @MainActor () async throws -> Void) {
        guard !working else { return }
        working = true
        error = nil
        Task {
            defer { working = false }
            do {
                try await action()
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}

private struct ImportedPhrasesView: View {
    let model: ReaderModel
    @State private var phrases: [ImportedPhrase]?
    @State private var error: String?

    var body: some View {
        Group {
            if let phrases, !phrases.isEmpty {
                List(phrases) { phrase in
                    VStack(alignment: .leading, spacing: 5) {
                        Text(phrase.id).font(.headline)
                        if !phrase.card.meaning.isEmpty {
                            Text(phrase.card.meaning).font(.subheadline)
                        }
                        Text(phrase.card.status == .learned ? "Known" : "Learning")
                            .font(.caption)
                            .foregroundStyle(Paper.secondary)
                    }
                    .listRowBackground(Paper.surface)
                }
                .scrollContentBackground(.hidden)
            } else if let error {
                ContentUnavailableView("Couldn’t load phrases", systemImage: "exclamationmark.circle", description: Text(error))
            } else if phrases != nil {
                ContentUnavailableView("No imported phrases", systemImage: "text.quote")
            } else {
                ProgressView()
            }
        }
        .background(Paper.background)
        .foregroundStyle(Paper.ink)
        .navigationTitle("Imported phrases")
        .task {
            do { phrases = try await model.importedPhrases() }
            catch { self.error = error.localizedDescription }
        }
    }
}
