import JlangReader
import SwiftUI

struct VocabularyView: View {
    let model: ReaderModel

    @Environment(\.dismiss) private var dismiss
    @AppStorage("vocabularySort") private var sort = Sort.alphabetical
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

        var label: String { status?.vocabularyLabel ?? "All" }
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
                    VocabularyDetailView(entry: entry, entries: $entries, frequencies: $frequencies, save: save, model: model)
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

    private func loadFrequencies() async {
        guard let entries else { return }
        frequencyError = nil
        do {
            let result = try await model.vocabularyFrequencies(for: Set(entries.map(\.id)))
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
        let result = await Task.detached(priority: .userInitiated) {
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
    @Binding var frequencies: [String: VocabularyFrequency]?
    let save: (WordCard, String) async throws -> SavedVocabularyEntry
    let model: ReaderModel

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
        save: @escaping (WordCard, String) async throws -> SavedVocabularyEntry, model: ReaderModel
    ) {
        self.entry = entry
        _entries = entries
        _frequencies = frequencies
        self.save = save
        self.model = model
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
                        WordReviewView(spelling: entry.id, model: model, status: savedCard.status) { _ in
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
        .task(id: savedCard) {
            let choices = try? await model.reviewCards(for: entry.id)
            if !Task.isCancelled { canReview = choices?.isEmpty == false }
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

struct ReviewQueueView: View {
    let model: ReaderModel
    @Environment(\.dismiss) private var dismiss
    @AppStorage("dailyNewReviewLimit") private var newLimit = 5
    @State private var enrolled: [VocabularyReviewItem] = []
    @State private var progress: VocabularyReviewProgress?
    @State private var rankedWords: [String]?
    @State private var selection: VocabularyReviewItem?
    @State private var isStarting = false
    @State private var sessionComplete = false
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TimelineView(.periodic(from: .now, by: 15)) { context in
                        let due = enrolled.filter { ($0.card.due ?? .distantFuture) <= context.date }.count
                        ViewThatFits(in: .horizontal) {
                            HStack(alignment: .top, spacing: 12) { reviewStats(due: due) }
                            VStack(alignment: .leading, spacing: 16) { reviewStats(due: due) }
                        }
                        .padding(.vertical, 8)
                    }
                    DailyStudyGoalView(progress: model.studyProgress, title: "Study goal")
                        .padding(.vertical, 4)
                } header: {
                    Text("Today")
                }
                .listRowBackground(Paper.surface)

                Section {
                    Button("Start review", systemImage: "play.fill") { Task { await start() } }
                        .disabled(isStarting)
                        .accessibilityIdentifier("startReview")
                    NavigationLink {
                        ChooseReviewMeaningsView(model: model, newLimit: newLimit, rankedWords: reviewRanking)
                    } label: {
                        Label("Choose meanings", systemImage: "list.bullet.rectangle")
                    }
                    .accessibilityIdentifier("chooseReviewMeanings")
                    if isStarting {
                        ProgressView()
                    } else if sessionComplete {
                        Text("You’re caught up for now.")
                            .foregroundStyle(Paper.secondary)
                    }
                }
                .listRowBackground(Paper.surface)

                if !enrolled.isEmpty {
                    Section("Enrolled words") {
                        ForEach(enrolled) { item in
                            Button {
                                selection = item
                            } label: {
                                LabeledContent {
                                    if let due = item.card.due {
                                        Text(due, format: .dateTime.month().day().hour().minute())
                                            .foregroundStyle(Paper.secondary)
                                    }
                                } label: {
                                    VStack(alignment: .leading) {
                                        Text(item.id).foregroundStyle(Paper.ink)
                                        Text(item.status.vocabularyLabel).font(.caption).foregroundStyle(Paper.secondary)
                                    }
                                }
                            }
                        }
                    }
                    .listRowBackground(Paper.surface)
                }
            }
            .scrollContentBackground(.hidden)
            .background(Paper.background)
            .navigationTitle("Review")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .task(id: model.latestStudyDate) { await reload() }
            .sheet(item: $selection, onDismiss: { Task { await reload() } }) { item in
                NavigationStack {
                    WordReviewView(spelling: item.id, model: model, status: item.status, initialCard: item.card,
                                   newLimit: newLimit, advance: next, markKnown: model.markReviewWordKnown)
                }
                .tint(Paper.accent)
            }
            .alert("Review", isPresented: Binding(
                get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } }
            )) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(errorMessage ?? "")
            }
        }
        .tint(Paper.accent)
    }

    @ViewBuilder
    private func reviewStats(due: Int) -> some View {
        reviewStat(progress == nil ? "—" : due.formatted(), title: "Due now")
        reviewStat(progress?.reviewed.formatted() ?? "—", title: "Answers")
        reviewStat(progress?.recallRate?.formatted(.percent.precision(.fractionLength(0))) ?? "—", title: "Recall")
    }

    private func reviewStat(_ value: String, title: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(value).font(.system(.title, design: .serif).monospacedDigit()).foregroundStyle(Paper.accent)
            Text(title).font(.subheadline).foregroundStyle(Paper.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func reload() async {
        do {
            enrolled = try await model.enrolledReviews()
            progress = try await model.reviewProgress()
        }
        catch { errorMessage = error.localizedDescription }
    }

    private func start() async {
        guard !isStarting else { return }
        isStarting = true
        defer { isStarting = false }
        do { selection = try await next() }
        catch { errorMessage = error.localizedDescription }
    }

    private func next() async throws -> VocabularyReviewItem? {
        if let due = try await model.nextReview(rankedWords: [], newLimit: newLimit) {
            sessionComplete = false
            return due
        }
        if newLimit > 0 {
            if let item = try await model.nextReview(rankedWords: reviewRanking(), newLimit: newLimit) {
                sessionComplete = false
                return item
            }
        }
        sessionComplete = true
        return nil
    }

    private func reviewRanking() async throws -> [String] {
        if let rankedWords { return rankedWords }
        let words = try await model.rankedNewReviewWords()
        rankedWords = words
        return words
    }
}

private struct ChooseReviewMeaningsView: View {
    let model: ReaderModel
    let newLimit: Int
    let rankedWords: () async throws -> [String]
    @State private var words: [String]?
    @State private var limit = 25
    @State private var errorMessage: String?

    var body: some View {
        List {
            if let words {
                if words.isEmpty {
                    ContentUnavailableView("No words need a meaning", systemImage: "checkmark.circle")
                } else {
                    ForEach(words.prefix(limit), id: \.self) { spelling in
                        NavigationLink {
                            WordReviewView(spelling: spelling, model: model, status: .learning, newLimit: newLimit,
                                           markKnown: model.markReviewWordKnown)
                        } label: {
                            Text(spelling)
                        }
                        .listRowBackground(Paper.surface)
                    }
                    if words.count > limit {
                        Button("Show more") { limit += 25 }
                            .listRowBackground(Paper.surface)
                    }
                }
            } else if let errorMessage {
                Text(errorMessage).foregroundStyle(Paper.secondary)
                Button("Try again") { Task { await reload() } }
            } else {
                ProgressView("Finding words with multiple meanings")
            }
        }
        .scrollContentBackground(.hidden)
        .background(Paper.background)
        .navigationTitle("Choose meanings")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: limit) { await reload() }
    }

    private func reload() async {
        do {
            let results = try await model.ambiguousReviewWords(rankedWords: rankedWords(), limit: limit + 1)
            if !Task.isCancelled {
                words = results
                errorMessage = nil
            }
        } catch {
            if !Task.isCancelled {
                words = nil
                errorMessage = error.localizedDescription
            }
        }
    }
}

private struct WordReviewView: View {
    let spelling: String
    let model: ReaderModel
    let status: WordCard.Status
    var initialCard: VocabularyReviewCard?
    var newLimit: Int?
    var advance: (() async throws -> VocabularyReviewItem?)?
    let markKnown: (String) async throws -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var card: VocabularyReviewCard?
    @State private var choices: [VocabularyReviewCard] = []
    @State private var isLoading = true
    @State private var isSaving = false
    @State private var isRevealed = false
    @State private var markedKnown = false
    @State private var isGraded = false
    @State private var errorMessage: String?
    @State private var details: VocabularyReviewDetails?
    @State private var senseExample: VocabularySource?
    @State private var isLookingForExample = false
    @State private var isVisible = false
    @State private var reviewClock: StudyClock?

    private var choosingMeaning: Bool { card == nil && choices.count > 1 }
    private var activeReviewWord: String? {
        guard isVisible, scenePhase == .active, !isGraded, !isSaving, errorMessage == nil, let card,
              card.due.map({ $0 <= .now }) ?? true else { return nil }
        return card.spelling
    }

    var body: some View {
        Form {
            if let card {
                Section {
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(card.spelling)
                                .font(.system(.largeTitle, design: .serif))
                                .accessibilityAddTraits(.isHeader)
                            if let headword = details?.headword ?? card.headword, headword != card.spelling {
                                Text(headword).foregroundStyle(Paper.secondary)
                            }
                            if let part = details?.partOfSpeech {
                                Text(part).font(.subheadline).foregroundStyle(Paper.secondary)
                            }
                        }
                        Spacer()
                        SpeechPlaybackButton(speech: model.speech, target: .reviewWord, text: card.spelling,
                                             title: "Play word", onInteraction: reviewInteraction)
                            .buttonStyle(.borderless)
                            .accessibilityIdentifier("playReviewWord")
                    }
                    if let due = card.due {
                        LabeledContent("Next review") { Text(due, format: .dateTime.month().day().hour().minute().second()) }
                    }
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        if !isGraded && (card.due.map({ $0 <= context.date }) ?? true) {
                            if isRevealed {
                                Text(card.meaning)
                            } else {
                                Button("Reveal meaning") {
                                    reviewInteraction()
                                    isRevealed = true
                                }
                            }
                        }
                    }
                    if isRevealed {
                        Button("Forgot") {
                            reviewInteraction()
                            Task { await grade(card, .forgot) }
                        }
                        Button("Recalled") {
                            reviewInteraction()
                            Task { await grade(card, .recalled) }
                        }
                    }
                    if let advance, isGraded || (card.due.map { $0 > .now } ?? false) {
                        Button("Next word") {
                            Task {
                                await save {
                                    if let item = try await advance() {
                                        self.card = item.card
                                        details = nil
                                        model.speech.stop(.reviewWord)
                                        model.speech.stop(.reviewSentence)
                                        markedKnown = item.status == .learned
                                        isGraded = false
                                        isRevealed = false
                                    } else {
                                        dismiss()
                                    }
                                }
                            }
                        }
                    }
                }
                .listRowBackground(Paper.surface)

                if let example = details?.example {
                    Section("From your library") {
                        Text(example.sentence).font(.system(.body, design: .serif))
                        Text(example.bookTitle).font(.caption).foregroundStyle(Paper.secondary)
                        SpeechPlaybackButton(speech: model.speech, target: .reviewSentence, text: example.sentence,
                                             title: "Play sentence", showsTitle: true, onInteraction: reviewInteraction)
                            .accessibilityIdentifier("playReviewSentence")
                    }
                    .listRowBackground(Paper.surface)
                }

                if let inflections = details?.inflections, !inflections.isEmpty {
                    Section("Word form") {
                        ForEach(inflections, id: \.self) { form in
                            Text(form).font(.subheadline)
                        }
                    }
                    .listRowBackground(Paper.surface)
                }

                if card.due != nil {
                    Section {
                        if markedKnown {
                            Label("Known", systemImage: "checkmark")
                        } else {
                            Button("Mark Known", systemImage: "checkmark") {
                                Task {
                                    await save {
                                        try await markKnown(card.spelling)
                                        markedKnown = true
                                    }
                                }
                            }
                        }
                    }
                    .listRowBackground(Paper.surface)
                }
            } else if !choices.isEmpty {
                if let senseExample {
                    Section("Book example") {
                        Text(senseExample.sentence).font(.system(.body, design: .serif))
                        Text(senseExample.bookTitle).font(.caption).foregroundStyle(Paper.secondary)
                        SpeechPlaybackButton(speech: model.speech, target: .reviewSentence, text: senseExample.sentence,
                                             title: "Play sentence", showsTitle: true)
                    }
                    .listRowBackground(Paper.surface)
                } else if isLookingForExample {
                    ProgressView("Looking for a book example")
                        .listRowBackground(Paper.surface)
                }
                Section("Choose a meaning for \(spelling)") {
                    ForEach(choices.indices, id: \.self) { index in
                        let choice = choices[index]
                        Button {
                            card = choice
                        } label: {
                            VStack(alignment: .leading) {
                                Text(choice.meaning)
                                if let headword = choice.headword {
                                    Text(headword).font(.caption).foregroundStyle(Paper.secondary)
                                }
                            }
                        }
                    }
                }
                .listRowBackground(Paper.surface)
            } else if isLoading {
                ProgressView()
            } else if errorMessage == nil {
                Text("This word is unavailable for review.")
            }
        }
        .disabled(isSaving)
        .scrollContentBackground(.hidden)
        .background(Paper.background)
        .navigationTitle("Review")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { isVisible = true }
        .onDisappear {
            isVisible = false
            reviewClock = nil
        }
        .onChange(of: activeReviewWord, initial: true) { _, word in
            reviewClock = word.map { _ in beginReviewClock() }
        }
        .toolbar {
            if advance != nil {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        .task {
            defer { isLoading = false }
            markedKnown = status == .learned
            if let initialCard {
                card = initialCard
                return
            }
            do {
                choices = try await model.reviewCards(for: spelling)
                if choices.count == 1 { card = choices.first }
            }
            catch { errorMessage = error.localizedDescription }
        }
        .task(id: card?.spelling) {
            guard let card else { return }
            do {
                let result = try await model.reviewDetails(for: card)
                if !Task.isCancelled { details = result }
            } catch {
                if !Task.isCancelled { errorMessage = error.localizedDescription }
            }
        }
        .task(id: choosingMeaning) {
            guard choosingMeaning else { return }
            isLookingForExample = true
            do {
                let example = try await model.reviewExample(for: spelling)
                if !Task.isCancelled { senseExample = example }
            } catch {
                if !Task.isCancelled { errorMessage = error.localizedDescription }
            }
            if !Task.isCancelled { isLookingForExample = false }
        }
        .alert("Review", isPresented: Binding(
            get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private func beginReviewClock() -> StudyClock {
        var clock = StudyClock()
        clock.begin(idleLimit: StudyClock.reviewIdleLimit, date: .now, uptime: ProcessInfo.processInfo.systemUptime)
        return clock
    }

    private func reviewInteraction() {
        guard activeReviewWord != nil else { return }
        guard var clock = reviewClock else {
            reviewClock = beginReviewClock()
            return
        }
        let interval = clock.interact(date: .now, uptime: ProcessInfo.processInfo.systemUptime)
        reviewClock = clock
        if let interval { model.recordStudy(interval) }
    }

    private func grade(_ card: VocabularyReviewCard, _ grade: VocabularyReviewGrade) async {
        await save {
            self.card = try await model.gradeReview(card, grade, id: UUID(), newLimit: newLimit)
            isRevealed = false
            isGraded = advance != nil
        }
    }

    private func save(_ operation: () async throws -> Void) async {
        guard !isSaving else { return }
        isSaving = true
        defer { isSaving = false }
        do { try await operation() }
        catch { errorMessage = error.localizedDescription }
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
