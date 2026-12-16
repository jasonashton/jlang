import JlangReader
import SwiftUI

struct VocabularyView: View {
    @Environment(LibraryModel.self) private var library
    @Environment(\.dismiss) private var dismiss
    @AppStorage(AppStorageKeys.vocabularySort) private var sort = Sort.alphabetical
    @State private var entries: [SavedVocabularyEntry]?
    @State private var matches: [SavedVocabularyEntry] = []
    @State private var loadError: String?
    @State private var frequencies: [String: VocabularyFrequency]?
    @State private var frequencyError: String?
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

        var label: String { status?.displayLabel ?? "All" }
    }

    private enum Sort: String, CaseIterable {
        case alphabetical = "A–Z"
        case importance = "Importance"
    }

    private struct Search: Equatable {
        let query: String
        let filter: Filter
        let sort: Sort
        let hasFrequencies: Bool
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
                ToolbarItem(placement: .topBarLeading) {
                    Menu {
                        Picker("Sort vocabulary", selection: $sort) {
                            ForEach(Sort.allCases, id: \.self) { option in
                                Text(option.rawValue).tag(option)
                            }
                        }
                    } label: {
                        Label("Sort vocabulary", systemImage: "arrow.up.arrow.down")
                    }
                    .accessibilityValue(sort.rawValue)
                    .accessibilityIdentifier("vocabularySort")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .navigationDestination(for: String.self) { spelling in
                if let entry = entries?.first(where: { $0.id == spelling }) {
                    VocabularyDetailView(entry: entry, entries: $entries, frequencies: $frequencies, save: save)
                }
            }
        }
        .tint(Paper.accent)
        .foregroundStyle(Paper.ink)
        .task { await load() }
        .task(id: entries != nil) { await loadFrequencies() }
        .task(id: Search(query: query, filter: filter, sort: sort, hasFrequencies: frequencies != nil, revision: revision)) {
            await search(query: query, status: filter.status, sort: sort)
        }
        .onChange(of: filter) { _, _ in visibleCount = 150 }
        .onChange(of: query) { _, _ in visibleCount = 150 }
        .onChange(of: sort) { _, _ in visibleCount = 150 }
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
            } else if sort == .importance, frequencies == nil, frequencyError == nil {
                ProgressView("Counting words in your library")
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
                if sort == .importance, frequencyError != nil {
                    Button("Couldn’t load counts. Try again") { Task { await loadFrequencies() } }
                        .listRowBackground(Paper.surface)
                }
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
            if let icon = entry.card.status.systemImage {
                Image(systemName: icon)
                    .foregroundStyle(Paper.accent)
                    .accessibilityLabel(entry.card.status.displayLabel)
            }
        }
    }

    private func load() async {
        loadError = nil
        do {
            entries = try await library.store.savedVocabulary()
            revision += 1
        } catch {
            loadError = error.localizedDescription
        }
    }

    private func loadFrequencies() async {
        guard let entries else { return }
        frequencyError = nil
        do {
            let result = try await library.store.vocabularyFrequencies(for: Set(entries.map(\.id)))
            if !Task.isCancelled { frequencies = result }
        } catch {
            if !Task.isCancelled { frequencyError = error.localizedDescription }
        }
    }

    private func search(query: String, status: WordCard.Status?, sort: Sort) async {
        guard let entries else { return }
        let frequencies = self.frequencies
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if !term.isEmpty {
            do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
        }
        let result = await runDetached(priority: .userInitiated) {
            let filtered = entries.filter { entry in
                (status == nil || entry.card.status == status)
                    && (term.isEmpty || entry.id.localizedStandardContains(term)
                        || entry.card.meaning.localizedStandardContains(term))
            }
            guard sort == .importance, let frequencies else { return filtered }
            // Swift's stable sort preserves alphabetical order for equal scores.
            return filtered.map { (entry: $0, score: frequencies[$0.id]?.importance ?? 0) }
                .sorted { $0.score > $1.score }
                .map(\.entry)
        }
        if !Task.isCancelled { matches = result }
    }

    private func save(_ card: WordCard, for spelling: String) async throws -> SavedVocabularyEntry {
        let updated = try await library.saveVocabularyEntry(card, for: spelling)
        if let index = entries?.firstIndex(where: { $0.id == spelling }) {
            entries?[index] = updated
            revision += 1
        }
        return updated
    }
}
