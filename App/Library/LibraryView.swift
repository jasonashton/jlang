import JlangReader
import SwiftUI

struct LibraryView: View {
    let books: [LibraryBook]
    let vocabularyCoverage: [String: BookVocabularyCoverage]
    let studyProgress: DailyStudyProgress
    let currentStreak: Int?
    let coverURL: (LibraryBook) -> URL?
    let open: (LibraryBook) -> Void
    let showInfo: (LibraryBook) -> Void
    let showStats: () -> Void
    let showVocabulary: () -> Void
    let showReview: () -> Void
    let showSettings: () -> Void
    let showImport: () -> Void
    let showWolneLektury: () -> Void

    @Environment(BackupManager.self) private var backups
    @AppStorage(AppStorageKeys.appAppearance) private var appearance = AppAppearance.dark
    @State private var showListening = false
    @State private var showRestore = false
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                header
                if let current = books.first {
                    continueReading(current)
                } else {
                    emptyLibrary
                }
                study
                if books.count > 1 { otherBooks }
            }
            .padding(.horizontal, 20)
            .padding(.top, 16)
            .padding(.bottom, 32)
            .frame(maxWidth: 620)
            .frame(maxWidth: .infinity)
        }
        .accessibilityIdentifier("library")
        .sheet(isPresented: $showListening) {
            ListeningPracticeView(books: books)
        }
        .sheet(isPresented: $showRestore) {
            NavigationStack {
                BackupView().toolbar {
                    ToolbarItem(placement: .confirmationAction) { Button("Done") { showRestore = false }.disabled(backups.busy) }
                }
            }
            .preferredColorScheme(appearance.colorScheme)
        }
    }

    private var header: some View {
        HStack(spacing: 4) {
            Text("Library")
                .font(.system(.largeTitle, design: .serif))
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 4)
            Button("Settings", systemImage: "gearshape", action: showSettings)
                .accessibilityIdentifier("openSettings")
            if !books.isEmpty {
                Button("Browse Wolne Lektury", systemImage: "books.vertical", action: showWolneLektury)
                    .accessibilityIdentifier("openWolneLektury")
                Button("Import EPUB", systemImage: "plus", action: showImport)
                    .accessibilityIdentifier("openImport")
            }
        }
        .labelStyle(.iconOnly)
        .buttonStyle(LibraryToolbarStyle())
    }

    private struct LibraryToolbarStyle: ButtonStyle {
        func makeBody(configuration: Configuration) -> some View {
            configuration.label
                .font(.title3.weight(.medium))
                .foregroundStyle(Paper.accent)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
                .opacity(configuration.isPressed ? 0.5 : 1)
        }
    }

    private var emptyLibrary: some View {
        VStack(spacing: 8) {
            Text("Start with a book")
                .font(.system(.title2, design: .serif))
                .accessibilityAddTraits(.isHeader)
            Button("Browse Wolne Lektury", systemImage: "books.vertical", action: showWolneLektury)
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .foregroundStyle(Paper.accentInk)
                .padding(.top, 12)
                .accessibilityIdentifier("openWolneLektury")
            Button("Import EPUB from Files", systemImage: "plus", action: showImport)
                .buttonStyle(.borderless)
                .frame(minHeight: 44)
                .accessibilityIdentifier("openImport")
            Button("Restore a backup", systemImage: "arrow.counterclockwise") { showRestore = true }
                .buttonStyle(.borderless)
                .frame(minHeight: 44)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 32)
    }

    private var study: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                sectionTitle("Study")
                Spacer()
                Button("Stats", systemImage: "chart.bar.xaxis", action: showStats)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(Paper.accent)
                    .frame(minHeight: 44)
                    .accessibilityIdentifier("openStats")
            }
            VStack(spacing: 0) {
                Button(action: showStats) {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            Text("Current streak")
                            Spacer()
                            Text(currentStreak.map(Formatters.dayCount) ?? "—")
                                .monospacedDigit()
                        }
                        .font(.subheadline.weight(.medium))
                        DailyStudyGoalView(progress: studyProgress, title: "Today’s study goal")
                    }
                    .padding(.vertical, 16)
                    .contentShape(Rectangle())
                }
                .accessibilityIdentifier("libraryStudyProgress")
                Divider()
                studyLink("Listening practice", icon: "headphones") { showListening = true }
                    .accessibilityIdentifier("openListeningPractice")
                Divider()
                studyLink("Review", icon: "rectangle.on.rectangle", action: showReview)
                    .accessibilityIdentifier("openReview")
                Divider()
                studyLink("Vocabulary", icon: "text.book.closed", action: showVocabulary)
                    .accessibilityIdentifier("openVocabulary")
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 16)
            .background(Paper.surface, in: RoundedRectangle(cornerRadius: 14))
        }
    }

    private func studyLink(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .foregroundStyle(Paper.accent)
                    .frame(width: 24)
                    .accessibilityHidden(true)
                Text(title)
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Paper.secondary)
                    .accessibilityHidden(true)
            }
            .padding(.vertical, 12)
            .frame(minHeight: 52)
            .contentShape(Rectangle())
        }
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title)
            .font(.headline)
            .accessibilityAddTraits(.isHeader)
    }

    private func continueReading(_ book: LibraryBook) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionTitle("Continue reading")
            HStack(spacing: 0) {
                Button { open(book) } label: {
                    let layout = typeSize.isAccessibilitySize
                        ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
                        : AnyLayout(HStackLayout(spacing: 16))
                    layout {
                        BookCover(url: coverURL(book), width: 76)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(book.title)
                                .font(.system(.title3, design: .serif).weight(.medium))
                                .lineLimit(3)
                            if let author = book.author {
                                Text(author)
                                    .font(.subheadline)
                                    .foregroundStyle(Paper.secondary)
                                    .lineLimit(2)
                            }
                            knownWords(book)
                            ProgressView(value: Double(book.sentenceNumber), total: Double(book.sentenceCount))
                                .padding(.top, 8)
                                .accessibilityLabel("Reading progress")
                            Text("Sentence \(book.sentenceNumber) of \(book.sentenceCount)")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(Paper.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 16)
                    .padding(.leading, 16)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("continueReading")
                infoButton(book)
            }
            .padding(.trailing, 4)
            .background(Paper.surface, in: RoundedRectangle(cornerRadius: 14))
        }
    }

    private var otherBooks: some View {
        VStack(alignment: .leading, spacing: 0) {
            sectionTitle("Other books")
                .padding(.bottom, 4)
            ForEach(books.dropFirst()) { book in
                HStack(spacing: 4) {
                    Button { open(book) } label: {
                        HStack(spacing: 16) {
                            BookCover(url: coverURL(book), width: 42)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(book.title)
                                    .font(.system(.body, design: .serif).weight(.medium))
                                if let author = book.author {
                                    Text(author)
                                        .font(.caption)
                                        .foregroundStyle(Paper.secondary)
                                }
                                knownWords(book)
                            }
                            Spacer(minLength: 8)
                        }
                        .padding(.vertical, 12)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    infoButton(book)
                }
                if book.id != books.last?.id { Divider() }
            }
        }
    }

    @ViewBuilder
    private func knownWords(_ book: LibraryBook) -> some View {
        if let fraction = vocabularyCoverage[BookVocabularyCoverage.key(for: book)]?.fraction {
            KnownWordsLabel(fraction: fraction)
        }
    }

    private func infoButton(_ book: LibraryBook) -> some View {
        Button { showInfo(book) } label: {
            Image(systemName: "info.circle")
                .font(.body)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(Paper.accent)
        .accessibilityLabel("Book info for \(book.title)")
        .accessibilityIdentifier("bookInfo")
    }
}
