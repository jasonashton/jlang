import JlangReader
import SwiftUI

struct ReadingView: View {
    @Environment(LibraryModel.self) private var library
    private var telemetry: LearningTelemetry { library.telemetry }
    let session: ReadingSession
    let speech: PolishSpeech
    let chapterAudioState: ChapterAudioState
    let toggleChapterListening: () -> Void
    let readingPace: ReadingPace
    let canPlayListeningSentence: Bool
    let isBusy: Bool
    let showLibrary: () -> Void
    let showInfo: () -> Void
    let showSettings: () -> Void
    let move: (ReadingPosition, Range<Int>?) -> Void
    let finish: (Range<Int>) -> Void
    let loadVocabulary: (Set<String>) async throws -> [String: ReadingVocabulary]
    let saveWordCard: (WordCard, String, VocabularySource) async throws -> WordCard
    let studyInteraction: () -> Void
    @Binding var showsContents: Bool
    @AppStorage(AppStorageKeys.readingMode) private var mode = ReaderMode.sentence
    @State private var pageRange: Range<Int>?
    @State private var contentsQuery = ""
    @State private var contentsMatches: [ReadingPosition] = []
    @State private var lookupVisit: UUID?
    @State private var selectedWord: ReaderWord?
    @State private var selectedGloss: SelectedWordGloss?
    @State private var vocabulary: [String: ReadingVocabulary] = [:]
    @State private var lookupError: String?
    @State private var popupFrame: CGRect?
    @State private var isHolding = false
    @State private var revealedPosition: ReadingPosition?
    @State private var readingWordIndex: ReadingWordIndex?
    private var preferences = ReaderPreferences()

    private var position: ReadingPosition { session.entry.position }
    private var chapter: Chapter { session.book.chapters[position.chapter] }
    private struct ListeningSentence: Equatable {
        let mode: ReaderMode
        let position: ReadingPosition

        var target: PolishSpeech.Target { .listeningSentence(mode, position) }
    }

    private var listeningSentence: ListeningSentence? {
        guard mode.autoplaysSentence, canPlayListeningSentence else { return nil }
        return ListeningSentence(mode: mode, position: position)
    }
    private var isSentenceHidden: Bool { mode == .listen && revealedPosition != position }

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
                        speech: speech,
                        chapterAudioState: chapterAudioState,
                        toggleChapterListening: toggleChapterListening,
                        position: position,
                        showsPage: mode == .page,
                        listeningTarget: mode.autoplaysSentence ? .listeningSentence(mode, position) : nil,
                        isSentenceHidden: isSentenceHidden,
                        isHolding: isHolding,
                        revealSentence: revealSentence,
                        listeningTouchSurface: mode.autoplaysSentence ? ReadingTouchSurface(
                            popout: selectedWord == nil ? nil : popupFrame,
                            hold: setHold,
                            dismissWord: tapListeningText
                        ) : nil,
                        isBusy: isBusy,
                        isFinished: session.entry.finishedAt != nil,
                        typography: preferences.typography(for: mode),
                        highlightsUnknownWords: preferences.highlightsUnknownWords,
                        wordMarks: wordMarks,
                        glosses: vocabulary,
                        selectedWord: selectedWord,
                        move: { target, range in
                            navigate(target, range, range == nil ? "previous" : "next")
                        },
                        finish: finish,
                        openWord: openWord,
                        studyInteraction: studyInteraction,
                        prepare: prepare,
                        showPage: { range in
                            pageRange = range
                            telemetry.present(session, store: library.store, mode: mode, page: range)
                        }
                    )
                    .id(mode)
                    .onPreferenceChange(SelectedWordGloss.self) { selectedGloss = $0 }
                } else {
                    chapterText
                    chapterNavigation
                }
            }
            .background {
                if !mode.autoplaysSentence {
                    ReadingTouchSurface(popout: selectedWord == nil ? nil : popupFrame, hold: setHold, dismissWord: dismissWord)
                        .allowsHitTesting(false)
                }
            }
            timeRemaining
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
        .task(id: session.entry.id) {
            readingWordIndex = nil
            let book = session.book
            let index = try? await runDetached(priority: .utility) { try ReadingWordIndex(book: book) }
            if !Task.isCancelled { readingWordIndex = index }
        }
        .onChange(of: position) { _, _ in
            speech.stop(.sentence)
            revealedPosition = nil
            isHolding = false
            dismissWord()
        }
        .onChange(of: mode) { _, _ in
            revealedPosition = nil
            isHolding = false
            dismissWord()
        }
        .onChange(of: mode, initial: true) { old, new in
            if old != new {
                telemetry.end("mode")
                telemetry.settings(library.study)
            }
            telemetry.present(session, store: library.store, mode: new)
        }
        .onChange(of: canPlayListeningSentence) { _, active in
            if active, telemetry.reading == nil {
                telemetry.present(session, store: library.store, mode: mode, page: pageRange, hidden: isSentenceHidden)
            }
        }
        .onChange(of: listeningSentence, initial: true) { previous, current in
            if let previous { speech.stop(previous.target) }
            if let current, current.mode == .listenAndRead || isSentenceHidden {
                let sentence = session.book.chapters[current.position.chapter].sentences[current.position.sentence]
                speech.play(current.target, text: sentence, automatic: true)
            }
        }
        .onDisappear { speech.stop(.listeningSentence(mode, position)) }
        .overlay { wordPopout }
    }

    private func revealSentence() {
        guard isSentenceHidden else { return }
        studyInteraction()
        telemetry.log(.reveal)
        revealedPosition = position
    }

    private func tapListeningText() {
        if isSentenceHidden {
            revealSentence()
        } else {
            dismissWord()
        }
    }

    private var timeRemaining: some View {
        Group {
            if session.entry.finishedAt != nil, session.book.position(after: position) == nil {
                Text("Book finished")
            } else if let estimate = readingWordIndex?.timeRemaining(from: position, at: readingPace) {
                let chapter = Formatters.remainingDuration(estimate.chapter)
                let book = Formatters.remainingDuration(estimate.book)
                Text("Chapter \(chapter) · Book \(book) left")
                    .accessibilityLabel("Time left in chapter \(chapter). Time left in book \(book).")
            } else if readingWordIndex != nil {
                Text("Time left appears after more timed reading")
            }
        }
        .font(.caption)
        .foregroundStyle(Paper.secondary)
        .monospacedDigit()
        .multilineTextAlignment(.center)
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity)
        .background(Paper.surface)
        .accessibilityIdentifier("readerTimeRemaining")
    }

    private var wordPopout: some View {
        GeometryReader { geometry in
            if let word = selectedWord {
                let bounds = geometry.frame(in: .global)
                WordPopoutLayout(anchor: word.anchor.offsetBy(dx: -bounds.minX, dy: -bounds.minY)) {
                    WordCardView(
                        word: word,
                        speech: speech,
                        lookup: vocabulary[WordForms.key(for: word.form)],
                        lookupError: lookupError,
                        contextualMeaning: selectedGloss?.id == word.id ? selectedGloss?.text : nil,
                        studyInteraction: studyInteraction,
                        save: { try await save($0, for: word) },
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
        guard !isHolding, !isSentenceHidden,
              selectedWord?.textViewID != word.textViewID || selectedWord?.range != word.range else { return }
        studyInteraction()
        lookupError = nil
        if let selectedWord { telemetry.recorder.record(.dismissLookup(id: selectedWord.id), visit: lookupVisit) }
        lookupVisit = telemetry.reading
        telemetry.log(.lookup(id: word.id, key: telemetry.key(word.form), index: word.tokenIndex, sentence: word.sentenceIndex))
        selectedWord = word
    }

    private func dismissWord() {
        if let selectedWord { telemetry.recorder.record(.dismissLookup(id: selectedWord.id), visit: lookupVisit) }
        selectedWord = nil
        popupFrame = nil
    }

    private func navigate(_ target: ReadingPosition, _ range: Range<Int>?, _ intent: String) {
        telemetry.log(.navigation(intent: intent, chapter: target.chapter, sentence: target.sentence))
        move(target, range)
    }

    private func setHold(_ active: Bool) {
        if active {
            studyInteraction()
            dismissWord()
        }
        if active != isHolding { telemetry.log(.hold(active: active)) }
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

    private func save(_ card: WordCard, for word: ReaderWord) async throws {
        studyInteraction()
        let source = VocabularySource(bookTitle: session.entry.title, sentence: word.sentence)
        let saved = try await saveWordCard(card, word.form, source)
        vocabulary[WordForms.key(for: word.form)]?.card = saved
    }

    private var header: some View {
        VStack(spacing: 2) {
            HStack(spacing: 0) {
                Button(action: showLibrary) {
                    toolbarIcon("Library", systemImage: "chevron.left")
                }
                .accessibilityIdentifier("showLibrary")
                .disabled(isBusy)
                Button {
                    dismissWord()
                    showsContents = true
                } label: {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 6) {
                            Image(systemName: "list.bullet")
                            Text("Ch. \(position.chapter + 1)/\(session.book.chapters.count)")
                                .monospacedDigit()
                        }
                        .fixedSize()
                        Image(systemName: "list.bullet")
                    }
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
                }
                .accessibilityLabel("Contents")
                .accessibilityValue("Chapter \(position.chapter + 1) of \(session.book.chapters.count), \(chapter.title)")
                .accessibilityIdentifier("showContents")

                Spacer(minLength: 4)
                Menu {
                    Picker("Reading mode", selection: $mode) {
                        ForEach(ReaderMode.allCases, id: \.self) { option in
                            Label(option.rawValue, systemImage: modeIcon(option)).tag(option)
                        }
                    }
                    .pickerStyle(.inline)
                } label: {
                    toolbarIcon("Reading mode", systemImage: modeIcon(mode))
                }
                .accessibilityValue(mode.rawValue)
                .accessibilityIdentifier("readingMode")

                Button {
                    dismissWord()
                    showInfo()
                } label: {
                    toolbarIcon("Book info", systemImage: "info.circle")
                }
                .accessibilityIdentifier("readerBookInfo")
                Button {
                    dismissWord()
                    showSettings()
                } label: {
                    toolbarIcon("Settings", systemImage: "gearshape")
                }
                .accessibilityIdentifier("readerSettings")
            }
            .font(.subheadline.weight(.semibold))
            .buttonStyle(.plain)
            .foregroundStyle(Paper.accent)
            .padding(.horizontal, 12)

            ReadingStudyProgress()
                .padding(.horizontal, 24)
        }
        .padding(.bottom, 8)
        .background(alignment: .bottom) {
            Rectangle().fill(Paper.rule).frame(height: 1)
        }
    }

    private func toolbarIcon(_ title: String, systemImage: String) -> some View {
        Label(title, systemImage: systemImage)
            .labelStyle(.iconOnly)
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
    }

    private func modeIcon(_ mode: ReaderMode) -> String {
        switch mode {
        case .sentence: "text.alignleft"
        case .listenAndRead: "speaker.wave.2"
        case .listen: "ear"
        case .page: "doc.text"
        case .chapter: "book"
        }
    }

    private var chapterText: some View {
        let marks = wordMarks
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
                            glosses: vocabulary,
                            showGlosses: isHolding,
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
            Button {
                studyInteraction()
                navigate(ReadingPosition(chapter: position.chapter - 1), nil, "previousChapter")
            } label: {
                toolbarIcon("Previous chapter", systemImage: "chevron.left")
            }
            .disabled(isBusy || position.chapter == 0)
            Spacer()
            if position.chapter + 1 < session.book.chapters.count {
                Button {
                    studyInteraction()
                    navigate(ReadingPosition(chapter: position.chapter + 1), position.sentence..<chapter.sentences.count, "nextChapter")
                } label: {
                    toolbarIcon("Next chapter", systemImage: "chevron.right")
                }
                .disabled(isBusy)
            } else if session.entry.finishedAt == nil {
                Button("Finish book") {
                    studyInteraction()
                    finish(position.sentence..<chapter.sentences.count)
                }
                .frame(minHeight: 44)
                .disabled(isBusy)
            }
        }
        .font(.subheadline.weight(.semibold))
        .padding(.horizontal, 12)
        .background(Paper.surface)
    }

    private var contents: some View {
        NavigationStack {
            Group {
                if contentsQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    List(Array(session.book.chapters.enumerated()), id: \.offset) { index, item in
                        Button {
                            if index != position.chapter {
                                navigate(ReadingPosition(chapter: index), nil, "contents")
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
                        .listRowBackground(Paper.surface)
                    }
                    .paperForm()
                } else {
                    List(contentsMatches, id: \.self) { match in
                        let chapter = session.book.chapters[match.chapter]
                        Button {
                            navigate(match, nil, "search")
                            showsContents = false
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(chapter.sentences[match.sentence]).foregroundStyle(Paper.ink)
                                Text(chapter.title).font(.caption).foregroundStyle(Paper.secondary)
                            }
                        }
                        .listRowBackground(Paper.surface)
                    }
                    .paperForm()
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
                let matches = await runDetached { book.positions(matching: query) }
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
