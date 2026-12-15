import JlangReader
import SwiftUI

struct WolneLekturyView: View {
    let model: ReaderModel
    let close: () -> Void

    @State private var catalog: WolneLekturyCatalog?
    @State private var query = ""
    @State private var loadAttempt = 0
    @State private var loadFailed = false

    var body: some View {
        NavigationStack {
            Group {
                if let catalog {
                    bookList(catalog)
                } else if loadFailed {
                    ContentUnavailableView {
                        Label("Couldn’t load the catalog", systemImage: "wifi.exclamationmark")
                    } actions: {
                        Button("Try Again") {
                            loadFailed = false
                            loadAttempt += 1
                        }
                        .buttonStyle(.bordered)
                    }
                } else {
                    ProgressView("Loading catalog…")
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Paper.background)
            .navigationTitle("Wolne Lektury")
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(for: WolneLekturyBook.self) { book in
                WolneLekturyBookView(book: book, model: model, close: close)
            }
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", action: close)
                        .disabled(model.isBusy)
                }
            }
        }
        .foregroundStyle(Paper.ink)
        .tint(Paper.accent)
        .interactiveDismissDisabled(model.isBusy)
        .task(id: loadAttempt) {
            do {
                catalog = try await model.loadWolneLekturyCatalog()
            } catch {
                if !Task.isCancelled { loadFailed = true }
            }
        }
    }

    private func bookList(_ catalog: WolneLekturyCatalog) -> some View {
        let books = catalog.matching(query)
        let imported = Set(model.books.compactMap(\.wolneLekturyURL))
        return List(books) { book in
            NavigationLink(value: book) {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(book.title)
                            .font(.system(.headline, design: .serif))
                        if !book.author.isEmpty {
                            Text(book.author).font(.subheadline).foregroundStyle(Paper.secondary)
                        }
                    }
                    Spacer(minLength: 8)
                    if imported.contains(book.url) {
                        Image(systemName: "checkmark.circle")
                            .foregroundStyle(Paper.accent)
                            .accessibilityLabel("In your library")
                    }
                }
                .padding(.vertical, 4)
            }
            .listRowBackground(Paper.surface)
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always),
                    prompt: "Title, author, or genre")
        .overlay {
            if books.isEmpty { ContentUnavailableView.search(text: query) }
        }
    }
}

private struct WolneLekturyBookView: View {
    let book: WolneLekturyBook
    let model: ReaderModel
    let close: () -> Void

    @State private var isImporting = false
    @State private var errorMessage: String?

    private var isInLibrary: Bool { model.books.contains { $0.wolneLekturyURL == book.url } }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                HStack(alignment: .top, spacing: 16) {
                    cover
                    VStack(alignment: .leading, spacing: 5) {
                        Text(book.title)
                            .font(.system(.title, design: .serif))
                            .accessibilityAddTraits(.isHeader)
                        if !book.author.isEmpty { Text(book.author).foregroundStyle(Paper.secondary) }
                        if !book.genre.isEmpty {
                            Text(book.genre).font(.subheadline).foregroundStyle(Paper.secondary)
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
                Link("View on Wolne Lektury", destination: book.url)
                    .font(.subheadline)
                    .disabled(isImporting)
            }
            .frame(maxWidth: 560, alignment: .leading)
            .padding(24)
            .frame(maxWidth: .infinity)
        }
        .background(Paper.background)
        .navigationTitle("Book Details")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(isImporting)
        .alert("Couldn’t open book", isPresented: Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private var cover: some View {
        AsyncImage(url: book.thumbnailURL) { image in
            image.resizable().scaledToFit()
        } placeholder: {
            Image(systemName: "book.closed").font(.title).foregroundStyle(Paper.accent)
        }
        .frame(width: 86, height: 122)
        .background(Paper.surface, in: RoundedRectangle(cornerRadius: 4))
        .accessibilityHidden(true)
    }

    private func importBook() {
        isImporting = true
        Task {
            defer { isImporting = false }
            do {
                try await model.importWolneLekturyBook(book)
                close()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}
