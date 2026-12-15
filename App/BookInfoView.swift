import JlangReader
import SwiftUI

struct BookInfoView: View {
    let book: LibraryBook
    let model: ReaderModel
    @Environment(\.dismiss) private var dismiss
    @State private var details: BookDetails?
    @State private var message: String?

    private var entry: LibraryBook {
        model.books.first(where: { $0.id == book.id }) ?? details?.entry ?? book
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    HStack(alignment: .top, spacing: 17) {
                        BookCover(url: model.coverURL(for: entry), width: 86)
                        VStack(alignment: .leading, spacing: 5) {
                            Text(entry.title)
                                .font(.system(.title, design: .serif))
                                .accessibilityAddTraits(.isHeader)
                            if let author = entry.author {
                                Text(author).foregroundStyle(Paper.secondary)
                            }
                            if let isbn = details?.isbn {
                                Text("ISBN \(isbn)")
                                    .font(.footnote)
                                    .foregroundStyle(Paper.secondary)
                            }
                        }
                    }

                    if let details {
                        stats(details)
                    } else if message == nil {
                        ProgressView()
                    }

                    BookVocabularyCoverageView(coverage: model.bookVocabularyCoverage[BookVocabularyCoverage.key(for: entry)]) {
                        try await model.refreshBookVocabularyCoverage(for: entry, force: $0)
                    }

                    if let source = entry.wolneLekturyURL {
                        WolneLekturyDescription(url: source, model: model)
                        Link("View on Wolne Lektury", destination: source)
                            .font(.footnote)
                    }
                    if let source = entry.metadataSource {
                        Link("Metadata from Open Library", destination: source)
                            .font(.footnote)
                    }

                    if model.metadataInProgress.contains(book.id) {
                        ProgressView("Looking up book details…")
                    } else if !entry.hasCover || entry.author == nil {
                        Button("Look up missing metadata") {
                            Task { await lookUpMetadata() }
                        }
                    }
                    if let message {
                        Text(message)
                            .font(.footnote)
                            .foregroundStyle(Paper.secondary)
                    }
                }
                .frame(maxWidth: 560, alignment: .leading)
                .padding(24)
                .frame(maxWidth: .infinity)
            }
            .background(Paper.background)
            .foregroundStyle(Paper.ink)
            .navigationTitle("Book Info")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .tint(Paper.accent)
        .task {
            do {
                details = try await model.details(for: book)
            } catch {
                message = error.localizedDescription
            }
        }
    }

    private func stats(_ details: BookDetails) -> some View {
        VStack(alignment: .leading, spacing: 11) {
            Text("Reading progress").font(.headline).accessibilityAddTraits(.isHeader)
            ProgressView(value: Double(entry.sentenceNumber), total: Double(entry.sentenceCount))
            Text(details.chapterTitle)
                .font(.system(.body, design: .serif).weight(.medium))
            Text("Chapter \(details.entry.position.chapter + 1) of \(details.chapterCount) · Sentence \(details.entry.position.sentence + 1) of \(details.chapterSentenceCount)")
                .font(.subheadline)
                .foregroundStyle(Paper.secondary)
            Divider()
            LabeledContent("Chapters", value: details.chapterCount.formatted())
            LabeledContent("Sentences in book", value: entry.sentenceCount.formatted())
            LabeledContent("Position in book", value: entry.sentenceNumber.formatted())
            if let language = details.language {
                LabeledContent("Language", value: Locale.current.localizedString(forIdentifier: language) ?? language)
            }
            if let lastOpened = entry.lastOpenedAt {
                LabeledContent("Last opened", value: lastOpened.formatted(date: .abbreviated, time: .omitted))
            }
        }
        .padding(16)
        .background(Paper.surface, in: RoundedRectangle(cornerRadius: 14))
        .accessibilityIdentifier("bookStats")
    }

    private func lookUpMetadata() async {
        message = nil
        do {
            let found = try await model.fetchMetadata(for: book)
            details = try await model.details(for: book)
            if !found { message = "Open Library didn’t have a matching result." }
        } catch {
            message = "Couldn’t reach Open Library. Try again when you’re online."
        }
    }
}

struct KnownWordsLabel: View {
    let fraction: Double

    var body: some View {
        Text("\(fraction, format: .percent.precision(.fractionLength(0...1)).rounded(rule: .down)) known")
            .font(.caption.weight(.medium))
            .foregroundStyle(Paper.accent)
            .monospacedDigit()
    }
}

struct BookVocabularyCoverageView: View {
    let coverage: BookVocabularyCoverage?
    let refresh: (Bool) async throws -> Void

    @State private var isRefreshing = false
    @State private var errorMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Known words").font(.headline).accessibilityAddTraits(.isHeader)
            if let coverage {
                if let fraction = coverage.fraction {
                    KnownWordsLabel(fraction: fraction)
                    Text("\(coverage.knownWords.formatted()) of \(coverage.totalWords.formatted()) word occurrences")
                        .font(.subheadline)
                        .foregroundStyle(Paper.secondary)
                } else {
                    Text("This book has no words to count.").foregroundStyle(Paper.secondary)
                }
                Text("Checked \(coverage.checkedAt.formatted(date: .abbreviated, time: .shortened))")
                    .font(.caption)
                    .foregroundStyle(Paper.secondary)
            }
            if isRefreshing {
                ProgressView("Checking vocabulary…").font(.subheadline)
            } else {
                if let errorMessage {
                    Text(errorMessage).font(.footnote).foregroundStyle(Paper.secondary)
                }
                Button(coverage == nil ? "Check known words" : "Refresh known words", systemImage: "arrow.clockwise") {
                    Task { await update(force: true) }
                }
                .font(.subheadline)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(Paper.surface, in: RoundedRectangle(cornerRadius: 14))
        .task { await update(force: false) }
    }

    private func update(force: Bool) async {
        guard !isRefreshing else { return }
        isRefreshing = true
        errorMessage = nil
        defer { isRefreshing = false }
        do {
            try await refresh(force)
        } catch {
            if !Task.isCancelled { errorMessage = error.localizedDescription }
        }
    }
}
