import JlangReader
import SwiftUI

struct ReadingView: View {
    let session: ReadingSession
    let studyProgress: ReadingStudyProgress
    let isBusy: Bool
    let showLibrary: () -> Void
    let showInfo: () -> Void
    let showSettings: () -> Void
    let move: (ReadingPosition, Range<Int>?) -> Void
    let finish: (Range<Int>) -> Void
    let loadVocabulary: (Set<String>) async throws -> [String: ReadingVocabulary]
    let saveWordCard: (WordCard, String) async throws -> WordCard
    let studyInteraction: () -> Void
    @Binding var showsContents: Bool
    @AppStorage("readingMode") private var mode = ReaderMode.sentence
    @State private var contentsQuery = ""
    @State private var contentsMatches: [ReadingPosition] = []
    @State private var selectedWord: ReaderWord?
    @State private var vocabulary: [String: ReadingVocabulary] = [:]
    @State private var lookupError: String?
    @State private var popupFrame: CGRect?
    @State private var isHolding = false
    private var preferences = ReaderPreferences()

    private var position: ReadingPosition { session.entry.position }
    private var chapter: Chapter { session.book.chapters[position.chapter] }

    private var glosses: [String: String] {
        isHolding ? vocabulary.compactMapValues(\.wordGloss) : [:]
    }

    private var wordMarks: [String: WordMark] {
        vocabulary.compactMapValues { WordMark(card: $0.card) }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            VStack(spacing: 0) {
                if mode != .chapter {
                    PaginatedReadingView(
                        book: session.book,
                        position: position,
                        showsPage: mode == .page,
                        isBusy: isBusy,
                        isFinished: session.entry.finishedAt != nil,
                        typography: preferences.typography(for: mode),
                        highlightsUnknownWords: preferences.highlightsUnknownWords,
                        wordMarks: wordMarks,
                        glosses: glosses,
                        selectedWord: selectedWord,
                        move: move,
                        finish: finish,
                        openWord: openWord,
                        studyInteraction: studyInteraction,
                        prepare: prepare
                    )
                    .id(mode)
                } else {
                    chapterText
                    chapterNavigation
                }
            }
            .background {
                ReadingTouchSurface(popout: selectedWord == nil ? nil : popupFrame, hold: setHold, dismissWord: dismissWord)
                    .allowsHitTesting(false)
            }
        }
        .sheet(isPresented: $showsContents) {
            contents
        }
        .task(id: selectedWord?.id) {
            guard let word = selectedWord else { return }
            let spelling = WordForms.key(for: word.form)
            guard vocabulary[spelling] == nil else { return }
            do {
                try await prepareSpellings([spelling])
            } catch {
                if selectedWord?.id == word.id { lookupError = error.localizedDescription }
            }
        }
        .onChange(of: position) { _, _ in dismissWord() }
        .onChange(of: mode) { _, _ in dismissWord() }
        .overlay { wordPopout }
    }

    private var wordPopout: some View {
        GeometryReader { geometry in
            if let word = selectedWord {
                let bounds = geometry.frame(in: .global)
                WordPopoutLayout(anchor: word.anchor.offsetBy(dx: -bounds.minX, dy: -bounds.minY)) {
                    WordCardView(
                        word: word,
                        lookup: vocabulary[WordForms.key(for: word.form)],
                        lookupError: lookupError,
                        save: save,
                        close: { if selectedWord?.id == word.id { dismissWord() } }
                    )
                    .background(Paper.background, in: RoundedRectangle(cornerRadius: 17))
                    .overlay { RoundedRectangle(cornerRadius: 17).strokeBorder(Paper.rule).allowsHitTesting(false) }
                    .shadow(color: .black.opacity(0.16), radius: 12, y: 4)
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { popupFrame = $0 }
                    .id(word.id)
                }
                .transaction { $0.disablesAnimations = true }
            }
        }
    }

    private func openWord(_ word: ReaderWord) {
        guard !isHolding,
              selectedWord?.textViewID != word.textViewID || selectedWord?.range != word.range else { return }
        studyInteraction()
        lookupError = nil
        selectedWord = word
    }

    private func dismissWord() {
        selectedWord = nil
        popupFrame = nil
    }

    private func setHold(_ active: Bool) {
        if active {
            studyInteraction()
            dismissWord()
        }
        isHolding = active
    }

    private func prepare(_ sentences: ArraySlice<String>) async {
        let spellings = Set(sentences.flatMap { sentence in
            WordForms.ranges(in: sentence).map { WordForms.key(for: String(sentence[$0])) }
        })
        try? await prepareSpellings(spellings)
    }

    private func prepareSpellings(_ spellings: Set<String>) async throws {
        let missing = spellings.subtracting(vocabulary.keys)
        guard !missing.isEmpty else { return }
        let results = try await loadVocabulary(missing)
        for (spelling, lookup) in results where vocabulary[spelling] == nil {
            vocabulary[spelling] = lookup
        }
    }

    private func save(_ card: WordCard, for word: String) async throws {
        studyInteraction()
        let saved = try await saveWordCard(card, word)
        vocabulary[WordForms.key(for: word)]?.card = saved
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Button(action: showLibrary) {
                    Label("Library", systemImage: "chevron.left")
                }
                .accessibilityIdentifier("showLibrary")
                .disabled(isBusy)
                Spacer()
                Button {
                    dismissWord()
                    showInfo()
                } label: {
                    Image(systemName: "info.circle")
                        .frame(minWidth: 32, minHeight: 30)
                }
                .accessibilityLabel("Book info")
                .accessibilityIdentifier("readerBookInfo")
                Button {
                    dismissWord()
                    showSettings()
                } label: {
                    Label("Settings", systemImage: "gearshape")
                        .labelStyle(.iconOnly)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityIdentifier("readerSettings")
                Button {
                    dismissWord()
                    showsContents = true
                } label: {
                    Label("Contents", systemImage: "list.bullet")
                }
                .accessibilityIdentifier("showContents")
            }
            .font(.subheadline.weight(.semibold))
            .buttonStyle(.plain)
            .foregroundStyle(Paper.accent)
            .padding(.vertical, 8)

            Text(session.book.title)
                .font(.system(.title3, design: .serif).weight(.medium))
                .lineLimit(2)
                .accessibilityAddTraits(.isHeader)

            HStack(alignment: .firstTextBaseline) {
                Text(chapter.title)
                    .lineLimit(2)
                    .accessibilityIdentifier("chapterTitle")
                Spacer(minLength: 12)
                Text("Chapter \(position.chapter + 1) of \(session.book.chapters.count)")
                    .monospacedDigit()
                    .accessibilityIdentifier("chapterPosition")
            }
            .font(.footnote)
            .foregroundStyle(Paper.secondary)

            Picker("Reading mode", selection: $mode) {
                ForEach(ReaderMode.allCases, id: \.self) { option in
                    Text(option.rawValue).tag(option)
                }
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("readingMode")

            studyProgress
        }
        .padding(.horizontal, 22)
        .padding(.bottom, 13)
        .background(alignment: .bottom) {
            Rectangle().fill(Paper.rule).frame(height: 1)
        }
    }

    private var chapterText: some View {
        let marks = wordMarks
        let glosses = glosses
        let typography = preferences.typography(for: .chapter)
        return ScrollViewReader { scroll in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 16) {
                    ForEach(chapter.paragraphStarts.indices, id: \.self) { index in
                        let sentences = chapter.sentences(inParagraph: index)
                        TappableReadingText(
                            sentences: sentences,
                            highlighted: position.sentence,
                            typography: typography,
                            highlightsUnknownWords: preferences.highlightsUnknownWords,
                            wordMarks: marks,
                            glosses: glosses,
                            selectedWord: selectedWord,
                            openWord: openWord
                        )
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 24)
                        .id(index)
                        .task(id: sentences) { await prepare(sentences) }
                    }
                }
                .frame(maxWidth: 640)
                .padding(.vertical, 24)
                .frame(maxWidth: .infinity)
            }
            .accessibilityIdentifier("chapterReading")
            .simultaneousGesture(DragGesture(minimumDistance: 40).onEnded { gesture in
                if abs(gesture.translation.height) > abs(gesture.translation.width) {
                    studyInteraction()
                }
            })
            .task(id: position) {
                scroll.scrollTo(chapter.paragraph(containing: position.sentence), anchor: .top)
            }
        }
    }

    private var chapterNavigation: some View {
        HStack {
            Button("Previous chapter") {
                studyInteraction()
                move(ReadingPosition(chapter: position.chapter - 1), nil)
            }
            .disabled(isBusy || position.chapter == 0)
            Spacer()
            if position.chapter + 1 < session.book.chapters.count {
                Button("Next chapter") {
                    studyInteraction()
                    move(ReadingPosition(chapter: position.chapter + 1), position.sentence..<chapter.sentences.count)
                }
                .disabled(isBusy)
            } else if session.entry.finishedAt == nil {
                Button("Finish book") {
                    studyInteraction()
                    finish(position.sentence..<chapter.sentences.count)
                }
                .disabled(isBusy)
            }
        }
        .font(.subheadline.weight(.semibold))
        .padding(.horizontal, 22)
        .padding(.vertical, 14)
        .background(Paper.surface)
    }

    private var contents: some View {
        NavigationStack {
            Group {
                if contentsQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    List(Array(session.book.chapters.enumerated()), id: \.offset) { index, item in
                        Button {
                            if index != position.chapter {
                                move(ReadingPosition(chapter: index), nil)
                            }
                            showsContents = false
                        } label: {
                            HStack {
                                Text(item.title).foregroundStyle(Paper.ink)
                                Spacer()
                                if index == position.chapter {
                                    Image(systemName: "checkmark").accessibilityLabel("Current section")
                                }
                            }
                        }
                    }
                } else {
                    List(contentsMatches, id: \.self) { match in
                        let chapter = session.book.chapters[match.chapter]
                        Button {
                            move(match, nil)
                            showsContents = false
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(chapter.sentences[match.sentence]).foregroundStyle(Paper.ink)
                                Text(chapter.title).font(.caption).foregroundStyle(Paper.secondary)
                            }
                        }
                    }
                    .overlay {
                        if contentsMatches.isEmpty { ContentUnavailableView.search(text: contentsQuery) }
                    }
                }
            }
            .navigationTitle("Contents")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $contentsQuery, placement: .navigationBarDrawer(displayMode: .always), prompt: "Find text in book")
            .task(id: contentsQuery) {
                let query = contentsQuery
                let book = session.book
                let matches = await Task.detached { book.positions(matching: query) }.value
                if !Task.isCancelled { contentsMatches = matches }
            }
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { showsContents = false }
                }
            }
        }
        .tint(Paper.accent)
    }
}
