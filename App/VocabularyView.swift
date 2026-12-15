import JlangReader
import SwiftUI

struct VocabularyView: View {
    let model: ReaderModel

    @Environment(\.dismiss) private var dismiss
    @State private var entries: [SavedVocabularyEntry]?
    @State private var matches: [SavedVocabularyEntry] = []
    @State private var loadError: String?
    @State private var query = ""
    @State private var filter = Filter.all
    @State private var visibleCount = 150
    @State private var revision = 0

    private enum Filter: Hashable, CaseIterable {
        case all, learning, known, ignored

        var status: WordCard.Status? {
            switch self {
            case .all: nil
            case .learning: .learning
            case .known: .learned
            case .ignored: .ignored
            }
        }

        var label: String { status?.vocabularyLabel ?? "All" }
    }

    private struct Search: Equatable {
        let query: String
        let filter: Filter
        let revision: Int
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("Word status", selection: $filter) {
                    ForEach(Filter.allCases, id: \.self) { filter in
                        Text(filter.label).tag(filter)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 20)
                .padding(.vertical, 10)
                .accessibilityIdentifier("vocabularyFilter")

                list
            }
            .background(Paper.background)
            .navigationTitle("Vocabulary")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always),
                        prompt: "Search words or saved meanings")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .navigationDestination(for: String.self) { spelling in
                if let entry = entries?.first(where: { $0.id == spelling }) {
                    VocabularyDetailView(entry: entry, entries: $entries, save: save)
                }
            }
        }
        .tint(Paper.accent)
        .foregroundStyle(Paper.ink)
        .task { await load() }
        .task(id: Search(query: query, filter: filter, revision: revision)) {
            await search(query: query, status: filter.status)
        }
        .onChange(of: filter) { _, _ in visibleCount = 150 }
        .onChange(of: query) { _, _ in visibleCount = 150 }
    }

    private var list: some View {
        List {
            if let loadError {
                ContentUnavailableView {
                    Label("Couldn’t load vocabulary", systemImage: "text.book.closed")
                } description: {
                    Text(loadError)
                } actions: {
                    Button("Try Again") { Task { await load() } }
                }
                .listRowBackground(Color.clear)
            } else if entries == nil {
                ProgressView("Loading vocabulary")
                    .listRowBackground(Color.clear)
            } else if matches.isEmpty {
                ContentUnavailableView(
                    query.isEmpty && filter == .all ? "No saved words yet" : "No matching words",
                    systemImage: "text.book.closed",
                    description: query.isEmpty && filter == .all
                        ? Text("Mark a word while reading or import vocabulary from LingQ.")
                        : nil
                )
                .listRowBackground(Color.clear)
            } else {
                Section {
                    ForEach(matches.prefix(visibleCount)) { entry in
                        NavigationLink(value: entry.id) { row(entry) }
                            .accessibilityIdentifier("vocabularyEntry-\(entry.id)")
                    }
                    .listRowBackground(Paper.surface)

                    if matches.count > visibleCount {
                        Button("Show more") { visibleCount += 150 }
                            .listRowBackground(Paper.surface)
                    }
                } header: {
                    Text("\(matches.count.formatted()) \(matches.count == 1 ? "word" : "words")")
                }
            }
        }
        .scrollContentBackground(.hidden)
        .accessibilityIdentifier("vocabularyList")
    }

    private func row(_ entry: SavedVocabularyEntry) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(entry.id)
                    .font(.system(.headline, design: .serif))
                if !entry.card.meaning.isEmpty {
                    Text(entry.card.meaning)
                        .font(.subheadline)
                        .foregroundStyle(Paper.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            if let icon = entry.card.status.vocabularyIcon {
                Image(systemName: icon)
                    .foregroundStyle(Paper.accent)
                    .accessibilityLabel(entry.card.status.vocabularyLabel)
            }
        }
    }

    private func load() async {
        loadError = nil
        do {
            entries = try await model.savedVocabulary()
            revision += 1
        } catch {
            loadError = error.localizedDescription
        }
    }

    private func search(query: String, status: WordCard.Status?) async {
        guard let entries else { return }
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if !term.isEmpty {
            do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
        }
        let result = await Task.detached(priority: .userInitiated) {
            entries.filter { entry in
                (status == nil || entry.card.status == status)
                    && (term.isEmpty || entry.id.localizedStandardContains(term)
                        || entry.card.meaning.localizedStandardContains(term))
            }
        }.value
        if !Task.isCancelled { matches = result }
    }

    private func save(_ card: WordCard, for spelling: String) async throws -> SavedVocabularyEntry {
        let updated = try await model.saveVocabularyEntry(card, for: spelling)
        if let index = entries?.firstIndex(where: { $0.id == spelling }) {
            entries?[index] = updated
            revision += 1
        }
        return updated
    }
}

private struct VocabularyDetailView: View {
    let entry: SavedVocabularyEntry
    @Binding var entries: [SavedVocabularyEntry]?
    let save: (WordCard, String) async throws -> SavedVocabularyEntry

    @State private var draft: WordCard
    @State private var savedCard: WordCard
    @State private var dictionary: DictionaryDetails?
    @State private var isSaving = false
    @State private var saveError: String?
    @FocusState private var isMeaningFocused: Bool

    private struct DictionaryDetails {
        let meanings: [DictionaryMeaning]
        let related: [Int: Set<String>]
    }

    init(
        entry: SavedVocabularyEntry, entries: Binding<[SavedVocabularyEntry]?>,
        save: @escaping (WordCard, String) async throws -> SavedVocabularyEntry
    ) {
        self.entry = entry
        _entries = entries
        self.save = save
        _draft = State(initialValue: entry.card)
        _savedCard = State(initialValue: entry.card)
    }

    var body: some View {
        Form {
            Section("Your word") {
                Picker("Status", selection: $draft.status) {
                    if savedCard.status.vocabularyIcon == nil {
                        Text("Unmarked").tag(savedCard.status)
                    }
                    ForEach([WordCard.Status.learning, .learned, .ignored], id: \.self) { status in
                        Label(status.vocabularyLabel, systemImage: status.vocabularyIcon ?? "circle").tag(status)
                    }
                }
                .accessibilityIdentifier("vocabularyWordStatus")

                TextField("Saved meaning", text: $draft.meaning, axis: .vertical)
                    .lineLimit(2...6)
                    .focused($isMeaningFocused)
                    .accessibilityIdentifier("vocabularyWordMeaning")
            }
            .listRowBackground(Paper.surface)
            .disabled(isSaving)

            if let source = entry.source {
                Section("From your reading") {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(source.sentence)
                            .font(.system(.body, design: .serif))
                        Text(source.bookTitle)
                            .font(.caption)
                            .foregroundStyle(Paper.secondary)
                    }
                    .accessibilityIdentifier("vocabularySource")
                }
                .listRowBackground(Paper.surface)
            }

            if let dictionary, !dictionary.meanings.isEmpty {
                Section("Dictionary") {
                    ForEach(dictionary.meanings) { meaning in
                        VStack(alignment: .leading, spacing: 5) {
                            Text(meaning.headword)
                                .font(.headline)
                            Text(meaning.gloss.split(separator: "\n").prefix(3).joined(separator: " · "))
                                .foregroundStyle(Paper.secondary)
                        }
                    }
                    if let source = URL(string: "https://en.wiktionary.org/wiki/\(dictionary.meanings[0].headword)#Polish") {
                        Link("Wiktionary · CC BY-SA 4.0", destination: source)
                            .font(.caption)
                    }
                }
                .listRowBackground(Paper.surface)

                ForEach(dictionary.meanings) { meaning in
                    let forms = (entries ?? []).filter { dictionary.related[meaning.id]?.contains($0.id) == true }
                    if !forms.isEmpty {
                        Section {
                            ForEach(forms) { form in
                                NavigationLink(value: form.id) {
                                    LabeledContent(form.id, value: form.card.status.vocabularyLabel)
                                }
                            }
                        } header: {
                            Text("Related forms of \(meaning.headword) · \(meaning.partOfSpeech)")
                        }
                        .listRowBackground(Paper.surface)
                    }
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(Paper.background)
        .navigationTitle(entry.id)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") { Task { await persist() } }
                    .disabled(isSaving || draft == savedCard)
                    .accessibilityIdentifier("saveVocabularyWord")
            }
        }
        .task(id: entry.id) {
            let spelling = entry.id
            let savedSpellings = Set((entries ?? []).map(\.id)).subtracting([spelling])
            let result = await Task.detached(priority: .userInitiated) {
                let meanings = PolishDictionary.meanings(for: spelling)
                return DictionaryDetails(meanings: meanings, related: PolishDictionary.relatedSpellings(
                    for: meanings, among: savedSpellings
                ))
            }.value
            if !Task.isCancelled { dictionary = result }
        }
        .alert("Couldn’t save word", isPresented: Binding(
            get: { saveError != nil }, set: { if !$0 { saveError = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(saveError ?? "")
        }
    }

    private func persist() async {
        guard !isSaving else { return }
        isSaving = true
        defer { isSaving = false }
        do {
            var edited = draft
            edited.meaning = edited.meaning.trimmingCharacters(in: .whitespacesAndNewlines)
            savedCard = try await save(edited, entry.id).card
            draft = savedCard
            isMeaningFocused = false
        } catch {
            saveError = error.localizedDescription
        }
    }
}

private extension WordCard.Status {
    var vocabularyLabel: String {
        switch self {
        case .learning: "Learning"
        case .learned: "Known"
        case .ignored: "Ignored"
        case .unencountered, .encountered: "Unmarked"
        }
    }

    var vocabularyIcon: String? {
        switch self {
        case .learning: "bookmark"
        case .learned: "checkmark"
        case .ignored: "minus.circle"
        case .unencountered, .encountered: nil
        }
    }
}
