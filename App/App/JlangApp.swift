import JlangReader
import SwiftUI

@main
struct JlangApp: App {
    @State private var library = LibraryModel()

    var body: some Scene {
        WindowGroup {
            ReaderRoot(library: library)
                .environment(library)
                .environment(library.study)
                .environment(library.speech)
                .environment(library.wolneLektury)
        }
    }
}

private struct ReaderRoot: View {
    @Bindable var library: LibraryModel
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(AppStorageKeys.appAppearance) private var appearance = AppAppearance.dark
    @AppStorage(AppStorageKeys.readingMode) private var readingMode = ReaderMode.sentence
    @State private var showsImport = false
    @State private var showsWolneLektury = false
    @State private var showsStats = false
    @State private var showsVocabulary = false
    @State private var showsReview = false
    @State private var showsSettings = false
    @State private var showsContents = false
    @State private var infoBook: LibraryBook?
    @State private var significantTimeChanges = 0

    private var study: StudyModel { library.study }

    private struct StudyContext: Equatable {
        let bookID: String
        let mode: ReaderMode
    }

    private var studyContext: StudyContext? {
        guard library.isReady, scenePhase == .active, !showsImport, !showsWolneLektury, !showsStats, !showsSettings, !showsContents,
              infoBook == nil, library.errorMessage == nil, let session = library.session else { return nil }
        return StudyContext(bookID: session.entry.id, mode: readingMode)
    }

    private var readingTimingContext: StudyContext? {
        guard let context = studyContext, context.mode == .sentence || context.mode == .page,
              library.chapterAudio.state == .idle, library.speech.playing != .sentence else { return nil }
        return context
    }

    private var studyDisplayIsLibrary: Bool? {
        guard library.isReady, scenePhase == .active else { return nil }
        return library.session == nil
    }

    private var libraryCoverageKeys: [String]? {
        guard scenePhase == .active else { return nil }
        return library.books.map { BookVocabularyCoverage.key(for: $0) }
    }

    private struct StudyDisplay: Equatable {
        let isLibrary: Bool?
        let dayEnd: StudyDayEnd
        let significantTimeChanges: Int
    }

    var body: some View {
        Group {
            if let session = library.session {
                ReadingView(
                    session: session,
                    speech: library.speech,
                    chapterAudioState: library.chapterAudio.state,
                    toggleChapterListening: library.toggleChapterListening,
                    readingPace: study.readingPace,
                    canPlayListeningSentence: studyContext != nil,
                    isBusy: library.isBusy,
                    showLibrary: { Task { await library.close() } },
                    showInfo: { infoBook = session.entry },
                    showSettings: { showsSettings = true },
                    move: { position, sentences in Task { await library.move(to: position, passing: sentences) } },
                    finish: { sentences in Task { await library.finish(passing: sentences) } },
                    loadVocabulary: library.prepareVocabulary(for:),
                    saveWordCard: library.saveWordCard(_:for:source:),
                    studyInteraction: { study.studyInteraction(isLibrary: library.session == nil) },
                    showsContents: $showsContents
                )
                .id(library.vocabularyRevision)
            } else if library.isReady {
                LibraryView(
                    books: library.books,
                    vocabularyCoverage: library.bookVocabularyCoverage,
                    studyProgress: study.studyProgress,
                    currentStreak: study.currentStreak,
                    coverURL: library.coverURL(for:),
                    open: { book in Task { await library.open(book) } },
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
                    for book in library.books {
                        guard !Task.isCancelled else { break }
                        try? await library.refreshBookVocabularyCoverage(for: book)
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
        .modifier(BookImporter(isPresented: $showsImport, importBook: library.importBook))
        .sheet(isPresented: $showsWolneLektury) {
            WolneLekturyView(close: { showsWolneLektury = false })
        }
        .sheet(item: $infoBook) { book in
            BookInfoView(book: book)
        }
        .sheet(isPresented: $showsStats) {
            StatsView()
        }
        .sheet(isPresented: $showsVocabulary, onDismiss: {
            Task { await study.refreshDisplay(isLibrary: true) }
        }) {
            VocabularyView()
        }
        .sheet(isPresented: $showsReview, onDismiss: {
            Task { await study.refreshDisplay(isLibrary: true) }
        }) {
            ReviewQueueView()
        }
        .sheet(isPresented: $showsSettings) {
            SettingsView(appearance: $appearance)
                .preferredColorScheme(appearance.colorScheme)
        }
        .errorAlert("jlang", message: $library.errorMessage)
        .task { await library.start() }
        .task(id: StudyDisplay(isLibrary: studyDisplayIsLibrary, dayEnd: study.studyDayEnd,
                               significantTimeChanges: significantTimeChanges)) {
            guard let studyDisplayIsLibrary else { return }
            while !Task.isCancelled {
                let now = Date.now
                let boundary = study.studyDayEnd.nextBoundary(after: now, calendar: .autoupdatingCurrent)
                await study.refreshDisplay(isLibrary: studyDisplayIsLibrary)
                guard let boundary, boundary > now else { break }
                do { try await Task.sleep(for: .seconds(max(0, boundary.timeIntervalSinceNow))) }
                catch { break }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)) { _ in
            significantTimeChanges += 1
        }
        .onChange(of: studyContext, initial: true) { _, context in
            study.beginStudy(idleLimit: context.map { $0.mode == .page ? 300 : 60 })
            if context?.mode != .sentence { library.chapterAudio.stop() }
            if context == nil { library.speech.stop() }
        }
        .onChange(of: readingTimingContext, initial: true) { _, context in
            study.beginReadingMeasurement(idleLimit: context.map { $0.mode == .page ? 300 : 60 })
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                if showsSettings || !library.speech.voices.isEmpty { library.speech.refreshVoices() }
            } else {
                library.chapterAudio.stop()
                library.speech.stop()
            }
        }
        .preferredColorScheme(appearance.colorScheme)
    }
}
