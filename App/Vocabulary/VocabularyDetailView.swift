import JlangReader
import SwiftUI

struct VocabularyDetailView: View {
    let entry: SavedVocabularyEntry
    @Binding var entries: [SavedVocabularyEntry]?
    @Binding var frequencies: [String: VocabularyFrequency]?
    let save: (WordCard, String) async throws -> SavedVocabularyEntry

    @Environment(LibraryModel.self) private var library
    @State private var draft: WordCard
    @State private var savedCard: WordCard
    @State private var dictionary: DictionaryDetails?
    @State private var isSaving = false
    @State private var saveError: String?
    @State private var canReview = false
    @FocusState private var isMeaningFocused: Bool

    private struct DictionaryDetails {
        let meanings: [DictionaryMeaning]
        let related: [Int: Set<String>]
    }

    init(
        entry: SavedVocabularyEntry, entries: Binding<[SavedVocabularyEntry]?>,
        frequencies: Binding<[String: VocabularyFrequency]?>,
        save: @escaping (WordCard, String) async throws -> SavedVocabularyEntry
    ) {
        self.entry = entry
        _entries = entries
        _frequencies = frequencies
        self.save = save
        _draft = State(initialValue: entry.card)
        _savedCard = State(initialValue: entry.card)
    }

    var body: some View {
        Form {
            Section("Your word") {
                Picker("Status", selection: $draft.status) {
                    if savedCard.status.systemImage == nil {
                        Text("Unmarked").tag(savedCard.status)
                    }
                    ForEach([WordCard.Status.learning, .learned, .ignored], id: \.self) { status in
                        Label(status.displayLabel, systemImage: status.systemImage ?? "circle").tag(status)
                    }
                }
                .accessibilityIdentifier("vocabularyWordStatus")

                DisclosureGroup("Custom meaning (optional)") {
                    TextField("Custom meaning", text: $draft.meaning, axis: .vertical)
                        .lineLimit(2...6)
                        .focused($isMeaningFocused)
                        .accessibilityIdentifier("vocabularyWordMeaning")
                }
            }
            .listRowBackground(Paper.surface)
            .disabled(isSaving)

            if canReview {
                Section {
                    NavigationLink {
                        WordReviewView(spelling: entry.id, status: savedCard.status) { _ in
                            var known = savedCard
                            known.status = .learned
                            savedCard = try await save(known, entry.id).card
                            draft.status = savedCard.status
                        }
                    } label: {
                        Label("Review this word", systemImage: "rectangle.on.rectangle")
                    }
                    .disabled(draft != savedCard)
                    .accessibilityIdentifier("reviewVocabularyWord")
                }
                .listRowBackground(Paper.surface)
            }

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

            if let frequency = frequencies?[entry.id] {
                Section {
                    LabeledContent("Seen while reading", value: frequency.seen.formatted())
                        .accessibilityIdentifier("vocabularySeenCount")
                    LabeledContent("In your library",
                                   value: "\(frequency.libraryOccurrences.formatted()) in \(frequency.books.formatted()) \(frequency.books == 1 ? "book" : "books")")
                        .accessibilityIdentifier("vocabularyLibraryFrequency")
                    LabeledContent("In Polish fiction", value: frequency.fictionPerMillion.map {
                        "\($0.formatted(.number.precision(.fractionLength(0...2)))) per million"
                    } ?? "—")
                    .accessibilityIdentifier("vocabularyFictionFrequency")
                } header: {
                    Text("Frequency")
                } footer: {
                    Link("Corpus of Contemporary Polish · CC BY 4.0", destination: URL(string: "https://kwjp.pl/lists/doc/about/en")!)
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
                    if let source = dictionary.meanings.first?.wiktionaryURL {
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
                                    LabeledContent(form.id, value: form.card.status.displayLabel)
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
        .paperForm()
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
            let result = await runDetached(priority: .userInitiated) {
                let meanings = PolishDictionary.meanings(for: spelling)
                return DictionaryDetails(meanings: meanings, related: PolishDictionary.relatedSpellings(
                    for: meanings, among: savedSpellings
                ))
            }
            if !Task.isCancelled { dictionary = result }
        }
        .task(id: savedCard) {
            let choices = try? await library.store.reviewCards(for: entry.id)
            if !Task.isCancelled { canReview = choices?.isEmpty == false }
        }
        .errorAlert("Couldn’t save word", message: $saveError)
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
