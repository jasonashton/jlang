import JlangReader
import SwiftUI

struct WolneLekturyBookView: View {
    let book: WolneLekturyBook
    let close: () -> Void

    @Environment(LibraryModel.self) private var library
    @Environment(WolneLekturyModel.self) private var wolneLektury
    @State private var isImporting = false
    @State private var errorMessage: String?

    private var isInLibrary: Bool { library.books.contains { $0.wolneLekturyURL == book.url } }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                HStack(alignment: .top, spacing: 16) {
                    RemoteBookCover(url: book.thumbnailURL, width: 86)
                    VStack(alignment: .leading, spacing: 5) {
                        Text(book.title)
                            .font(.system(.title, design: .serif))
                            .accessibilityAddTraits(.isHeader)
                        if let englishTitle = wolneLektury.englishTitle(for: book) {
                            Text(englishTitle).italic().foregroundStyle(Paper.secondary)
                        }
                        if !book.author.isEmpty { Text(book.author).foregroundStyle(Paper.secondary) }
                        if !book.genre.isEmpty {
                            Text(WolneLekturyLabels.metadata(book.genre)).font(.subheadline).foregroundStyle(Paper.secondary)
                        }
                    }
                }
                if isImporting {
                    ProgressView(isInLibrary ? "Opening book…" : "Downloading and importing…")
                } else {
                    Button(isInLibrary ? "Read Book" : "Import EPUB",
                           systemImage: isInLibrary ? "book" : "arrow.down.to.line", action: importBook)
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                        .foregroundStyle(Paper.accentInk)
                }
                BookVocabularyCoverageView(coverage: library.bookVocabularyCoverage[BookVocabularyCoverage.key(for: book)]) {
                    try await library.refreshBookVocabularyCoverage(for: book, force: $0)
                }
                WolneLekturyDescription(url: book.url)
                Link("View on Wolne Lektury", destination: book.url)
                    .font(.subheadline)
                    .disabled(isImporting)
                VStack(alignment: .leading, spacing: 8) {
                    if let epoch = book.epoch, !epoch.isEmpty, epoch != "nie dotyczy" {
                        LabeledContent("Literary period", value: WolneLekturyLabels.metadata(epoch))
                    }
                    if let kind = book.kind, !kind.isEmpty {
                        LabeledContent("Literary form", value: WolneLekturyLabels.metadata(kind))
                    }
                    if book.hasAudio == true { Label("Audiobook available", systemImage: "headphones") }
                    if book.difficulty != .unrated {
                        LabeledContent("Estimated difficulty", value: WolneLekturyLabels.difficulty(book.difficulty))
                    }
                }
                .font(.subheadline)
            }
            .frame(maxWidth: 560, alignment: .leading)
            .padding(24)
            .frame(maxWidth: .infinity)
        }
        .background(Paper.background)
        .navigationTitle("Book Details")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(isImporting)
        .errorAlert("Couldn’t open book", message: $errorMessage)
    }

    private func importBook() {
        isImporting = true
        Task {
            defer { isImporting = false }
            do {
                try await library.importWolneLekturyBook(book)
                close()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}
