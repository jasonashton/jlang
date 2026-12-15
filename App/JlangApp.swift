import JlangReader
import SwiftUI

@main
struct JlangApp: App {
    @State private var model = ReaderModel()

    var body: some Scene {
        WindowGroup {
            ReaderRoot(model: model)
        }
    }
}

@Observable
@MainActor
final class ReaderModel {
    private struct ChapterPlayback {
        let id = UUID()
        let chapter: Int
        var isPaused = false
    }

    private let store: LibraryStore
    let speech = PolishSpeech()
    var books: [LibraryBook] = []
    var session: ReadingSession?
    var isReady = false
    var isBusy = false
    var errorMessage: String?
    private var metadataAttempts: Set<String> = []
    private var wolneLekturyCatalog: WolneLekturyCatalog?
    private var wolneLekturyDescriptions: [URL: [String]] = [:]
    var wolneLekturyEnglishDescriptions: [URL: String] = [:]
    var wolneLekturyEnglishTitles: [String: String] = [:]
    private(set) var metadataInProgress: Set<String> = []
    private(set) var vocabularyRevision = 0
    private(set) var bookVocabularyCoverage: [String: BookVocabularyCoverage] = [:]
    private(set) var studyProgress = DailyStudyProgress()
    private(set) var readingPace = ReadingPace()
    private(set) var currentStreak: Int?
    private(set) var studyDayEnd = StudyDayEnd.midnight
    private(set) var latestStudyDate = Calendar.autoupdatingCurrent.startOfDay(for: .now)
    var studyGoal: StudyGoal { studyProgress.goal }
    @ObservationIgnored private var studyClock = StudyClock()
    @ObservationIgnored private var readingClock = StudyClock()
    @ObservationIgnored private var readingIdleLimit: TimeInterval?
    private var chapterPlayback: ChapterPlayback?

    var chapterAudioState: ChapterAudioState {
        guard let chapterPlayback else { return .idle }
        return chapterPlayback.isPaused ? .paused : .playing
    }

    init() {
        store = LibraryStore(directory: URL.applicationSupportDirectory.appending(path: "jlang", directoryHint: .isDirectory))
    }

    func start() async {
        guard !isReady else { return }
        bookVocabularyCoverage = await store.cachedBookVocabularyCoverage()
        do {
            books = try await store.books()
            session = try await store.resume()
            _ = try await store.enableActiveStudy()
            studyDayEnd = try await store.studyDayEnd()
            readingPace = try await store.readingPace()
        } catch {
            errorMessage = error.localizedDescription
        }
        isReady = true
        if let book = session?.entry ?? books.first(where: { !$0.hasCover || $0.author == nil }) {
            lookUpMetadataIfNeeded(for: book)
        }
    }

    func importBook(_ url: URL) async throws {
        isBusy = true
        defer { isBusy = false }
        try await showImportedBook(from: url)
    }

    func loadWolneLekturyCatalog() async throws -> WolneLekturyCatalog {
        if let wolneLekturyCatalog { return wolneLekturyCatalog }
        let catalog = try await WolneLektury.catalog()
        wolneLekturyCatalog = catalog
        return catalog
    }

    func wolneLekturyDescription(at url: URL) async throws -> [String] {
        if let paragraphs = wolneLekturyDescriptions[url] { return paragraphs }
        let paragraphs = try await WolneLektury.description(at: url)
        wolneLekturyDescriptions[url] = paragraphs
        return paragraphs
    }

    func wolneLekturyEnglishTitle(for book: WolneLekturyBook) -> String? {
        guard let title = wolneLekturyEnglishTitles[book.id], !title.isEmpty,
              title.localizedCaseInsensitiveCompare(book.title) != .orderedSame else { return nil }
        return title
    }

    func importWolneLekturyBook(_ book: WolneLekturyBook) async throws {
        isBusy = true
        defer { isBusy = false }
        if let existing = books.first(where: { $0.wolneLekturyURL == book.url }) {
            session = try await store.open(existing.id)
            books = try await store.books()
            return
        }
        let file = try await WolneLektury.downloadEPUB(for: book)
        defer { try? FileManager.default.removeItem(at: file) }
        try await showImportedBook(from: file, wolneLekturyBook: book)
    }

    private func showImportedBook(from url: URL, wolneLekturyBook: WolneLekturyBook? = nil) async throws {
        session = try await store.importBook(from: url, wolneLekturyBook: wolneLekturyBook)
        books = try await store.books()
        if let book = session?.entry { lookUpMetadataIfNeeded(for: book) }
    }

    func open(_ book: LibraryBook) async {
        await update {
            session = try await store.open(book.id)
            books = try await store.books()
            if let book = session?.entry { lookUpMetadataIfNeeded(for: book) }
        }
    }

    func move(to position: ReadingPosition, passing sentences: Range<Int>?) async {
        guard !isBusy, position != session?.entry.position else { return }
        let readingSeconds = sentences.flatMap { _ in completedReadingTime() }
        defer { beginReadingMeasurement(idleLimit: readingIdleLimit) }
        if let chapterPlayback {
            if position.chapter == chapterPlayback.chapter {
                speech.stop(.readingChapter, reportsCancellation: false)
            } else {
                stopChapterListening()
            }
        }
        await update {
            session = try await store.move(to: position, passing: sentences, readingSeconds: readingSeconds)
            if readingSeconds != nil { readingPace = try await store.readingPace() }
        }
        if let chapterPlayback, !chapterPlayback.isPaused {
            if session?.entry.position == position {
                playChapterSentence()
            } else {
                stopChapterListening()
            }
        }
    }

    func finish(passing sentences: Range<Int>) async {
        guard !isBusy else { return }
        let readingSeconds = completedReadingTime()
        defer { beginReadingMeasurement(idleLimit: readingIdleLimit) }
        stopChapterListening()
        await update {
            session = try await store.finish(passing: sentences, readingSeconds: readingSeconds)
            if readingSeconds != nil { readingPace = try await store.readingPace() }
        }
    }

    func close() async {
        stopChapterListening()
        await update {
            try await store.closeBook()
            books = try await store.books()
            session = nil
        }
    }

    func toggleChapterListening() {
        guard !isBusy, let position = session?.entry.position else { return }
        switch chapterAudioState {
        case .idle:
            chapterPlayback = ChapterPlayback(chapter: position.chapter)
            playChapterSentence()
        case .playing:
            chapterPlayback?.isPaused = true
            if !speech.pause(.readingChapter) {
                speech.stop(.readingChapter, reportsCancellation: false)
            }
        case .paused:
            chapterPlayback?.isPaused = false
            if !speech.resume(.readingChapter) { playChapterSentence() }
        }
    }

    func stopChapterListening() {
        chapterPlayback = nil
        speech.stop(.readingChapter)
    }

    private func playChapterSentence() {
        guard let session, let playback = chapterPlayback else { return }
        let position = session.entry.position
        let sentence = session.book.chapters[position.chapter].sentences[position.sentence]
        speech.stop(.readingChapter, reportsCancellation: false)
        speech.play(.readingChapter, text: sentence) { [weak self] finished in
            guard let self, chapterPlayback?.id == playback.id else { return }
            if finished {
                Task { await self.advanceAfterListening(from: position, playbackID: playback.id) }
            } else {
                stopChapterListening()
            }
        }
    }

    private func advanceAfterListening(from position: ReadingPosition, playbackID: UUID) async {
        guard let session, session.entry.position == position, !isBusy, speech.playing != .readingChapter,
              let chapterPlayback, chapterPlayback.id == playbackID, !chapterPlayback.isPaused else { return }
        guard let next = session.book.position(after: position, withinChapter: true) else {
            stopChapterListening()
            return
        }
        await move(to: next, passing: nil)
    }

    func coverURL(for book: LibraryBook) -> URL? {
        store.coverURL(for: book)
    }

    func details(for book: LibraryBook) async throws -> BookDetails {
        let details = try await store.details(for: book.id)
        books = try await store.books()
        return details
    }

    func refreshBookVocabularyCoverage(for book: LibraryBook, force: Bool = false) async throws {
        let coverage = try await store.bookVocabularyCoverage(for: book, force: force)
        bookVocabularyCoverage[BookVocabularyCoverage.key(for: book)] = coverage
    }

    func refreshBookVocabularyCoverage(for book: WolneLekturyBook, force: Bool) async throws {
        let coverage = try await store.bookVocabularyCoverage(for: book, force: force)
        bookVocabularyCoverage[BookVocabularyCoverage.key(for: book)] = coverage
    }

    func fetchMetadata(for book: LibraryBook) async throws -> Bool {
        guard metadataInProgress.insert(book.id).inserted else { return false }
        defer { metadataInProgress.remove(book.id) }
        let details = try await details(for: book)
        guard let match = try await BookMetadataLookup.find(for: details.entry, isbn: details.isbn) else {
            return false
        }
        try await store.addMetadata(match, to: book.id)
        books = try await store.books()
        return true
    }

    func prepareVocabulary(for spellings: Set<String>) async throws -> [String: ReadingVocabulary] {
        async let definitions = Task.detached(priority: .userInitiated) {
            PolishDictionary.meanings(forSpellings: spellings)
        }.value
        let cards = try await store.wordCards(forSpellings: spellings)
        let meanings = await definitions
        return Dictionary(uniqueKeysWithValues: cards.map { spelling, card in
            (spelling, ReadingVocabulary(card: card, meanings: meanings[spelling] ?? []))
        })
    }

    func saveWordCard(_ card: WordCard, for word: String, source: VocabularySource) async throws -> WordCard {
        try await store.saveWordCard(card, for: word, source: source)
    }

    func savedVocabulary() async throws -> [SavedVocabularyEntry] {
        try await store.savedVocabulary()
    }

    func reviewCards(for spelling: String) async throws -> [VocabularyReviewCard] {
        try await store.reviewCards(for: spelling)
    }

    func gradeReview(
        _ card: VocabularyReviewCard, _ grade: VocabularyReviewGrade, id: UUID, newLimit: Int? = nil
    ) async throws -> VocabularyReviewCard {
        try await store.gradeReview(card, grade, id: id, newLimit: newLimit)
    }

    func enrolledReviews() async throws -> [VocabularyReviewItem] {
        try await store.enrolledReviews()
    }

    func reviewProgress() async throws -> VocabularyReviewProgress {
        try await store.reviewProgress()
    }

    func reviewDetails(for card: VocabularyReviewCard) async throws -> VocabularyReviewDetails {
        try await store.reviewDetails(for: card)
    }

    func reviewExample(for spelling: String) async throws -> VocabularySource? {
        try await store.reviewExample(for: spelling)
    }

    func ambiguousReviewWords(rankedWords: [String], limit: Int) async throws -> [String] {
        try await store.ambiguousReviewWords(rankedWords: rankedWords, limit: limit)
    }

    func rankedNewReviewWords() async throws -> [String] {
        try await store.rankedNewReviewWords()
    }

    func nextReview(rankedWords: [String], newLimit: Int) async throws -> VocabularyReviewItem? {
        try await store.nextReview(rankedWords: rankedWords, newLimit: newLimit)
    }

    func markReviewWordKnown(_ spelling: String) async throws {
        var word = try await store.wordCard(for: spelling)
        word.status = .learned
        _ = try await store.saveVocabularyEntry(word, for: spelling)
    }

    func vocabularyFrequencies(for spellings: Set<String>) async throws -> [String: VocabularyFrequency] {
        try await store.vocabularyFrequencies(for: spellings)
    }

    func saveVocabularyEntry(_ card: WordCard, for word: String) async throws -> SavedVocabularyEntry {
        try await store.saveVocabularyEntry(card, for: word)
    }

    func statistics(for period: StudyPeriod, containing date: Date) async throws -> StudyStatistics {
        try await store.statistics(for: period, containing: date)
    }

    func setStudyGoal(_ goal: StudyGoal) async {
        do {
            try await store.setStudyGoal(goal)
            await refreshStudyDisplay(isLibrary: session == nil)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func setStudyDayEnd(_ dayEnd: StudyDayEnd) async {
        do {
            try await store.setStudyDayEnd(dayEnd)
            studyDayEnd = dayEnd
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func refreshStudyDisplay(isLibrary: Bool) async {
        let now = Date.now
        latestStudyDate = studyDayEnd.studyDate(containing: now, calendar: .autoupdatingCurrent)
        do {
            if isLibrary {
                let stats = try await store.statistics(for: .day, containing: latestStudyDate, today: now)
                guard !Task.isCancelled else { return }
                currentStreak = stats.currentStreak
                studyProgress = stats.dailyProgress
            } else {
                let progress = try await store.todayStudyProgress(on: now)
                if !Task.isCancelled { studyProgress = progress }
            }
        } catch {
            if !Task.isCancelled { errorMessage = error.localizedDescription }
        }
    }

    func beginStudy(idleLimit: TimeInterval?) {
        studyClock.begin(idleLimit: idleLimit, date: .now, uptime: ProcessInfo.processInfo.systemUptime)
    }

    func beginReadingMeasurement(idleLimit: TimeInterval?) {
        readingIdleLimit = idleLimit
        readingClock.begin(idleLimit: idleLimit, date: .now, uptime: ProcessInfo.processInfo.systemUptime)
    }

    private func completedReadingTime() -> TimeInterval? {
        guard chapterAudioState == .idle, speech.playing != .sentence else { return nil }
        return readingClock.interact(date: .now, uptime: ProcessInfo.processInfo.systemUptime)?.duration
    }

    func studyInteraction() {
        guard let interval = studyClock.interact(date: .now, uptime: ProcessInfo.processInfo.systemUptime) else { return }
        recordStudy(interval)
    }

    func recordStudy(_ interval: DateInterval) {
        Task {
            do {
                let progress = try await store.recordActiveStudy(interval)
                let reachedGoal = studyProgress.activeSeconds < progress.goal.seconds && progress.activeSeconds >= progress.goal.seconds
                studyProgress = progress
                if reachedGoal, session == nil { await refreshStudyDisplay(isLibrary: true) }
            }
            catch { errorMessage = error.localizedDescription }
        }
    }

    func previewLingQ(_ source: LingQImport) async throws -> LingQImportSummary {
        try await store.previewLingQ(source)
    }

    func importLingQ(_ source: LingQImport) async throws -> LingQImportSummary {
        let summary = try await store.importLingQ(source)
        if summary.new + summary.updated > 0 { vocabularyRevision += 1 }
        return summary
    }

    func transferLingQStreak(days: Int, lastGoalWasToday: Bool) async throws {
        try await store.transferLingQStreak(days: days, lastGoalWasToday: lastGoalWasToday)
        await refreshStudyDisplay(isLibrary: session == nil)
    }

    func importedPhrases() async throws -> [ImportedPhrase] {
        try await store.importedPhrases()
    }

    private func lookUpMetadataIfNeeded(for book: LibraryBook) {
        guard !book.hasCover || book.author == nil, metadataAttempts.insert(book.id).inserted else { return }
        Task { _ = try? await fetchMetadata(for: book) }
    }

    private func update(_ action: () async throws -> Void) async {
        guard !isBusy else { return }
        isBusy = true
        defer { isBusy = false }
        do {
            try await action()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

private struct ReaderRoot: View {
    @Bindable var model: ReaderModel
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("appAppearance") private var appearance = AppAppearance.dark
    @AppStorage("readingMode") private var readingMode = ReaderMode.sentence
    @State private var showsImport = false
    @State private var showsWolneLektury = false
    @State private var showsStats = false
    @State private var showsVocabulary = false
    @State private var showsReview = false
    @State private var showsSettings = false
    @State private var showsContents = false
    @State private var infoBook: LibraryBook?
    @State private var significantTimeChanges = 0

    private struct StudyContext: Equatable {
        let bookID: String
        let mode: ReaderMode
    }

    private var studyContext: StudyContext? {
        guard model.isReady, scenePhase == .active, !showsImport, !showsWolneLektury, !showsStats, !showsSettings, !showsContents,
              infoBook == nil, model.errorMessage == nil, let session = model.session else { return nil }
        return StudyContext(bookID: session.entry.id, mode: readingMode)
    }

    private var readingTimingContext: StudyContext? {
        guard let context = studyContext, context.mode == .sentence || context.mode == .page,
              model.chapterAudioState == .idle, model.speech.playing != .sentence else { return nil }
        return context
    }

    private var studyDisplayIsLibrary: Bool? {
        guard model.isReady, scenePhase == .active else { return nil }
        return model.session == nil
    }

    private var libraryCoverageKeys: [String]? {
        guard scenePhase == .active else { return nil }
        return model.books.map { BookVocabularyCoverage.key(for: $0) }
    }

    private struct StudyDisplay: Equatable {
        let isLibrary: Bool?
        let dayEnd: StudyDayEnd
        let significantTimeChanges: Int
    }

    var body: some View {
        Group {
            if let session = model.session {
                ReadingView(
                    session: session,
                    speech: model.speech,
                    chapterAudioState: model.chapterAudioState,
                    toggleChapterListening: model.toggleChapterListening,
                    studyProgress: ReadingStudyProgress(model: model),
                    readingPace: model.readingPace,
                    canPlayListeningSentence: studyContext != nil,
                    isBusy: model.isBusy,
                    showLibrary: { Task { await model.close() } },
                    showInfo: { infoBook = session.entry },
                    showSettings: { showsSettings = true },
                    move: { position, sentences in Task { await model.move(to: position, passing: sentences) } },
                    finish: { sentences in Task { await model.finish(passing: sentences) } },
                    loadVocabulary: model.prepareVocabulary(for:),
                    saveWordCard: model.saveWordCard(_:for:source:),
                    studyInteraction: model.studyInteraction,
                    showsContents: $showsContents
                )
                .id(model.vocabularyRevision)
            } else if model.isReady {
                LibraryView(
                    books: model.books,
                    vocabularyCoverage: model.bookVocabularyCoverage,
                    studyProgress: model.studyProgress,
                    currentStreak: model.currentStreak,
                    coverURL: model.coverURL(for:),
                    open: { book in Task { await model.open(book) } },
                    showInfo: { infoBook = $0 },
                    showStats: { showsStats = true },
                    showVocabulary: { showsVocabulary = true },
                    showReview: { showsReview = true },
                    showSettings: { showsSettings = true },
                    showImport: { showsImport = true },
                    showWolneLektury: { showsWolneLektury = true }
                )
                .task(id: libraryCoverageKeys) {
                    guard scenePhase == .active else { return }
                    for book in model.books {
                        guard !Task.isCancelled else { break }
                        try? await model.refreshBookVocabularyCoverage(for: book)
                    }
                }
            } else {
                ProgressView()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Paper.background.ignoresSafeArea())
        .foregroundStyle(Paper.ink)
        .tint(Paper.accent)
        .modifier(BookImporter(isPresented: $showsImport, importBook: model.importBook))
        .sheet(isPresented: $showsWolneLektury) {
            WolneLekturyView(model: model, close: { showsWolneLektury = false })
        }
        .sheet(item: $infoBook) { book in
            BookInfoView(book: book, model: model)
        }
        .sheet(isPresented: $showsStats) {
            StatsView(model: model)
        }
        .sheet(isPresented: $showsVocabulary, onDismiss: {
            Task { await model.refreshStudyDisplay(isLibrary: true) }
        }) {
            VocabularyView(model: model)
        }
        .sheet(isPresented: $showsReview, onDismiss: {
            Task { await model.refreshStudyDisplay(isLibrary: true) }
        }) {
            ReviewQueueView(model: model)
        }
        .sheet(isPresented: $showsSettings) {
            SettingsView(appearance: $appearance, model: model)
                .preferredColorScheme(appearance.colorScheme)
        }
        .alert("jlang", isPresented: Binding(
            get: { model.errorMessage != nil },
            set: { if !$0 { model.errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) { model.errorMessage = nil }
        } message: {
            Text(model.errorMessage ?? "")
        }
        .task { await model.start() }
        .task(id: StudyDisplay(isLibrary: studyDisplayIsLibrary, dayEnd: model.studyDayEnd,
                               significantTimeChanges: significantTimeChanges)) {
            guard let studyDisplayIsLibrary else { return }
            while !Task.isCancelled {
                let now = Date.now
                let boundary = model.studyDayEnd.nextBoundary(after: now, calendar: .autoupdatingCurrent)
                await model.refreshStudyDisplay(isLibrary: studyDisplayIsLibrary)
                guard let boundary, boundary > now else { break }
                do { try await Task.sleep(for: .seconds(max(0, boundary.timeIntervalSinceNow))) }
                catch { break }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)) { _ in
            significantTimeChanges += 1
        }
        .onChange(of: studyContext, initial: true) { _, context in
            model.beginStudy(idleLimit: context.map { $0.mode == .page ? 300 : 60 })
            if context?.mode != .sentence { model.stopChapterListening() }
            if context == nil { model.speech.stop() }
        }
        .onChange(of: readingTimingContext, initial: true) { _, context in
            model.beginReadingMeasurement(idleLimit: context.map { $0.mode == .page ? 300 : 60 })
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                if showsSettings || !model.speech.voices.isEmpty { model.speech.refreshVoices() }
            } else {
                model.stopChapterListening()
                model.speech.stop()
            }
        }
        .preferredColorScheme(appearance.colorScheme)
    }
}

enum Paper {
    static let background = adaptive(light: 0xF7F4ED, dark: 0x191817)
    static let surface = adaptive(light: 0xEFEBE2, dark: 0x252320)
    static let ink = adaptive(light: 0x24211D, dark: 0xF0EBE3)
    static let secondary = adaptive(light: 0x625C53, dark: 0xBCB3A7)
    static let accent = adaptive(light: 0x80512D, dark: 0xE7B98B)
    static let accentInk = adaptive(light: 0xFFFFFF, dark: 0x231A12)
    static let rule = adaptive(light: 0xD7CFC1, dark: 0x514A42)
    static let unknownWord = adaptive(light: 0xEAD7B4, dark: 0x544032)

    private static func adaptive(light: UInt32, dark: UInt32) -> Color {
        Color(uiColor: UIColor { trait in
            let value = trait.userInterfaceStyle == .dark ? dark : light
            return UIColor(
                red: CGFloat((value >> 16) & 255) / 255,
                green: CGFloat((value >> 8) & 255) / 255,
                blue: CGFloat(value & 255) / 255,
                alpha: 1
            )
        })
    }
}
