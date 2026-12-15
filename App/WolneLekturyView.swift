import ImageIO
import JlangReader
import SwiftUI
import Translation

struct WolneLekturyView: View {
    let model: ReaderModel
    let close: () -> Void
    @Environment(\.dynamicTypeSize) private var typeSize

    @State private var catalog: WolneLekturyCatalog?
    @State private var query = ""
    @State private var loadAttempt = 0
    @State private var loadFailed = false
    @State private var filters = WolneLekturyFilters()
    @State private var showsFilters = false
    @State private var visibleBooks: Set<WolneLekturyBook> = []
    @AppStorage("wolneLekturyShowsEnglishTitles") private var showsEnglishTitles = false

    var body: some View {
        if #available(iOS 18.0, *) {
            navigation.modifier(WolneLekturyTitleTranslation(
                enabled: $showsEnglishTitles, visibleBooks: visibleBooks, model: model
            ))
        } else {
            navigation
        }
    }

    private var navigation: some View {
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
                WolneLekturyBookView(
                    book: book, englishTitle: englishTitle(for: book), model: model, close: close
                )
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
        let books = catalog.matching(query, filters: filters)
        let imported = Set(model.books.compactMap(\.wolneLekturyURL))
        return List(books) { book in
            NavigationLink(value: book) {
                HStack(spacing: 12) {
                    WolneLekturyCover(url: book.thumbnailURL, width: 42)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(book.title)
                            .font(.system(.headline, design: .serif))
                        if let title = englishTitle(for: book) {
                            Text(title).font(.subheadline.italic()).foregroundStyle(Paper.secondary)
                                .accessibilityLabel("English title: \(title)")
                        }
                        if !book.author.isEmpty {
                            Text(book.author).font(.subheadline).foregroundStyle(Paper.secondary)
                        }
                        if !book.genre.isEmpty {
                            Text(book.genre).font(.caption).foregroundStyle(Paper.secondary)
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
            .onAppear { visibleBooks.insert(book) }
            .onDisappear { visibleBooks.remove(book) }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always),
                    prompt: "Title, author, or genre")
        .overlay {
            if books.isEmpty {
                ContentUnavailableView {
                    Label("No matching books", systemImage: "books.vertical")
                } actions: {
                    if filters.count > 0 {
                        Button("Clear Filters") { filters = .init() }
                    }
                }
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            HStack(spacing: 16) {
                Button {
                    showsFilters = true
                } label: {
                    Label(filters.count == 0 ? "Filters" : "Filters (\(filters.count))",
                          systemImage: "line.3.horizontal.decrease.circle")
                }
                if !typeSize.isAccessibilitySize {
                    Text(books.count == 1 ? "1 book" : "\(books.count.formatted()) books")
                        .foregroundStyle(Paper.secondary)
                }
                Spacer(minLength: 0)
                if #available(iOS 18.0, *) {
                    Button {
                        showsEnglishTitles.toggle()
                    } label: {
                        Label("English", systemImage: showsEnglishTitles ? "checkmark.circle.fill" : "translate")
                    }
                    .accessibilityLabel("English title translations")
                    .accessibilityValue(showsEnglishTitles ? "On" : "Off")
                }
            }
            .font(.subheadline.weight(.medium))
            .buttonStyle(.borderless)
            .padding(.horizontal, 16)
            .frame(minHeight: 48)
            .background(Paper.background)
            .overlay(alignment: .bottom) { Divider() }
        }
        .sheet(isPresented: $showsFilters) {
            WolneLekturyFilterView(catalog: catalog, filters: $filters)
        }
    }

    private func englishTitle(for book: WolneLekturyBook) -> String? {
        guard showsEnglishTitles, let title = model.wolneLekturyEnglishTitles[book.id],
              title.localizedCaseInsensitiveCompare(book.title) != .orderedSame else { return nil }
        return title
    }
}

private struct WolneLekturyFilterView: View {
    let catalog: WolneLekturyCatalog
    @Binding var filters: WolneLekturyFilters
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    picker("Genre", values: catalog.genres, selection: $filters.genre)
                    picker("Literary period", values: catalog.epochs, selection: $filters.epoch)
                    picker("Literary form", values: catalog.kinds, selection: $filters.kind)
                    Toggle("Has audiobook", isOn: $filters.hasAudio)
                }
                Section {
                    Picker("Difficulty", selection: $filters.difficulty) {
                        Text("Any").tag(nil as WolneLekturyDifficulty?)
                        ForEach(WolneLekturyDifficulty.allCases, id: \.self) { level in
                            Text(level.rawValue).tag(Optional(level))
                        }
                    }
                    .pickerStyle(.navigationLink)
                } footer: {
                    Text("Difficulty is estimated from genre, literary form, and period.")
                }
            }
            .navigationTitle("Filters")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Reset") { filters = .init() }
                        .disabled(filters.count == 0)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .tint(Paper.accent)
    }

    private func picker(_ title: String, values: [String], selection: Binding<String?>) -> some View {
        Picker(title, selection: selection) {
            Text("Any").tag(nil as String?)
            ForEach(values, id: \.self) { Text($0).tag(Optional($0)) }
        }
        .pickerStyle(.navigationLink)
    }
}

private struct WolneLekturyBookView: View {
    let book: WolneLekturyBook
    let englishTitle: String?
    let model: ReaderModel
    let close: () -> Void

    @State private var isImporting = false
    @State private var errorMessage: String?

    private var isInLibrary: Bool { model.books.contains { $0.wolneLekturyURL == book.url } }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                HStack(alignment: .top, spacing: 16) {
                    WolneLekturyCover(url: book.thumbnailURL, width: 86)
                    VStack(alignment: .leading, spacing: 5) {
                        Text(book.title)
                            .font(.system(.title, design: .serif))
                            .accessibilityAddTraits(.isHeader)
                        if let englishTitle {
                            Text(englishTitle).italic().foregroundStyle(Paper.secondary)
                        }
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
                WolneLekturyDescription(url: book.url, model: model)
                VStack(alignment: .leading, spacing: 8) {
                    if let epoch = book.epoch, !epoch.isEmpty, epoch != "nie dotyczy" {
                        LabeledContent("Literary period", value: epoch)
                    }
                    if let kind = book.kind, !kind.isEmpty { LabeledContent("Literary form", value: kind) }
                    if book.hasAudio == true { Label("Audiobook available", systemImage: "headphones") }
                    if book.difficulty != .unrated {
                        LabeledContent("Estimated difficulty", value: book.difficulty.rawValue)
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
        .alert("Couldn’t open book", isPresented: Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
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

private struct WolneLekturyCover: View {
    let url: URL?
    let width: CGFloat
    @State private var thumbnail: UIImage?

    private static let thumbnails: NSCache<NSURL, UIImage> = {
        let cache = NSCache<NSURL, UIImage>()
        cache.countLimit = 80
        return cache
    }()

    var body: some View {
        Group {
            if let thumbnail {
                Image(uiImage: thumbnail).resizable().scaledToFit()
            } else {
                Image(systemName: "book.closed")
                    .font(.system(size: width * 0.3))
                    .foregroundStyle(Paper.accent)
            }
        }
        .frame(width: width, height: width * 1.42)
        .background(Paper.background)
        .clipShape(.rect(cornerRadius: 4))
        .accessibilityHidden(true)
        .task(id: url) {
            thumbnail = nil
            guard let url else { return }
            if let cached = Self.thumbnails.object(forKey: url as NSURL) {
                thumbnail = cached
                return
            }
            guard let (data, response) = try? await URLSession.shared.data(from: url),
                  (response as? HTTPURLResponse)?.statusCode == 200 else { return }
            let image = await Task.detached(priority: .utility) {
                CGImageSourceCreateWithData(data as CFData, nil).flatMap {
                    CGImageSourceCreateThumbnailAtIndex($0, 0, [
                        kCGImageSourceCreateThumbnailFromImageAlways: true,
                        kCGImageSourceCreateThumbnailWithTransform: true,
                        kCGImageSourceThumbnailMaxPixelSize: 360
                    ] as CFDictionary)
                }
            }.value
            guard !Task.isCancelled, let image else { return }
            let loaded = UIImage(cgImage: image)
            Self.thumbnails.setObject(loaded, forKey: url as NSURL)
            thumbnail = loaded
        }
    }
}

struct WolneLekturyDescription: View {
    let url: URL
    let model: ReaderModel
    @State private var paragraphs: [String] = []

    var body: some View {
        Group {
            if !paragraphs.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("About the book").font(.headline).accessibilityAddTraits(.isHeader)
                    Text(paragraphs.joined(separator: "\n\n")).foregroundStyle(Paper.secondary)
                }
            }
        }
        .task(id: url) {
            guard let result = try? await model.wolneLekturyDescription(at: url),
                  !Task.isCancelled else { return }
            paragraphs = result
        }
    }
}

@available(iOS 18.0, *)
private struct WolneLekturyTitleTranslation: ViewModifier {
    @Binding var enabled: Bool
    let visibleBooks: Set<WolneLekturyBook>
    let model: ReaderModel

    private struct BatchSink {
        let id: UUID
        let continuation: AsyncStream<Set<WolneLekturyBook>>.Continuation
    }

    @State private var configuration: TranslationSession.Configuration?
    @State private var sink: BatchSink?
    @State private var errorMessage: String?

    func body(content: Content) -> some View {
        content
            .onChange(of: enabled, initial: true) { _, enabled in
                configuration = enabled ? .init(source: .init(identifier: "pl"), target: .init(identifier: "en")) : nil
            }
            .onChange(of: visibleBooks) { _, books in
                sink?.continuation.yield(books)
            }
            .translationTask(configuration) { session in
                await translateTitles(with: session)
            }
            .alert("English titles unavailable", isPresented: Binding(
                get: { errorMessage != nil },
                set: { if !$0 { errorMessage = nil } }
            )) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(errorMessage ?? "")
            }
    }

    @MainActor
    private func translateTitles(with session: TranslationSession) async {
        let (batches, continuation) = AsyncStream<Set<WolneLekturyBook>>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let id = UUID()
        sink = BatchSink(id: id, continuation: continuation)
        continuation.yield(visibleBooks)
        defer {
            continuation.finish()
            if sink?.id == id { sink = nil }
        }

        do {
            for await books in batches {
                try Task.checkCancellation()
                let missing = books.filter { model.wolneLekturyEnglishTitles[$0.id] == nil }
                guard !missing.isEmpty else { continue }
                let requests = missing.map {
                    TranslationSession.Request(sourceText: $0.title, clientIdentifier: $0.id)
                }
                let responses = try await session.translations(from: requests)
                try Task.checkCancellation()
                for response in responses {
                    guard let id = response.clientIdentifier else { continue }
                    model.wolneLekturyEnglishTitles[id] = response.targetText
                }
            }
        } catch {
            guard enabled, !Task.isCancelled else { return }
            enabled = false
            switch error {
            case TranslationError.unsupportedSourceLanguage, TranslationError.unsupportedTargetLanguage,
                 TranslationError.unsupportedLanguagePairing:
                errorMessage = "Polish–English translation is unavailable on this device."
            default:
                errorMessage = "Tap English again to retry or finish downloading the translation languages."
            }
        }
    }
}
