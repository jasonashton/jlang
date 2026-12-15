import ImageIO
import JlangReader
import SwiftUI
import Translation

struct WolneLekturyView: View {
    let model: ReaderModel
    let close: () -> Void
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("wolneLekturySort") private var sort: WolneLekturySort = .catalogOrder

    @State private var catalog: WolneLekturyCatalog?
    @State private var query = ""
    @State private var loadAttempt = 0
    @State private var loadFailed = false
    @State private var filters = WolneLekturyFilters()
    @State private var showsFilters = false
    @State private var visibleBooks: Set<WolneLekturyBook> = []
    @State private var path: [WolneLekturyBook] = []
    @State private var translationAttempt = 0
    @State private var translationUnavailable = false
    @State private var checksAllBooks = false
    @State private var batchMessage: String?

    var body: some View {
        if #available(iOS 18.0, *) {
            navigation.modifier(WolneLekturyTitleTranslation(
                attempt: translationAttempt, unavailable: $translationUnavailable,
                visibleBooks: visibleBooks.union(path.suffix(1)), model: model
            ))
        } else {
            navigation
        }
    }

    private var navigation: some View {
        NavigationStack(path: $path) {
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
        .task(id: checksAllBooks && scenePhase == .active) {
            guard checksAllBooks, scenePhase == .active, let catalog else { return }
            await checkRemainingBooks(in: catalog)
        }
    }

    private func bookList(_ catalog: WolneLekturyCatalog) -> some View {
        let coverage = model.bookVocabularyCoverage
        let books = sort.ordered(catalog.matching(query, filters: filters), coverage: coverage)
        let imported = Set(model.books.compactMap(\.wolneLekturyURL))
        return List(books) { book in
            NavigationLink(value: book) {
                HStack(spacing: 12) {
                    WolneLekturyCover(url: book.thumbnailURL, width: 42)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(book.title)
                            .font(.system(.headline, design: .serif))
                        if let title = model.wolneLekturyEnglishTitle(for: book) {
                            Text(title).font(.subheadline.italic()).foregroundStyle(Paper.secondary)
                                .accessibilityLabel("English title: \(title)")
                        }
                        if !book.author.isEmpty {
                            Text(book.author).font(.subheadline).foregroundStyle(Paper.secondary)
                        }
                        if !book.genre.isEmpty {
                            Text(WolneLekturyLabels.metadata(book.genre)).font(.caption).foregroundStyle(Paper.secondary)
                        }
                        if let fraction = coverage[BookVocabularyCoverage.key(for: book)]?.fraction {
                            KnownWordsLabel(fraction: fraction)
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
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 12) {
                    Button {
                        showsFilters = true
                    } label: {
                        Label(filters.count == 0 ? "Filters" : "Filters (\(filters.count))",
                              systemImage: "line.3.horizontal.decrease.circle")
                    }
                    Menu {
                        Picker("Sort", selection: $sort) {
                            Text("Catalog order").tag(WolneLekturySort.catalogOrder)
                            Text("Highest percentage known").tag(WolneLekturySort.mostKnown)
                            Text("Lowest percentage known").tag(WolneLekturySort.leastKnown)
                        }
                    } label: {
                        Label("Sort", systemImage: sort == .catalogOrder
                              ? "arrow.up.arrow.down.circle" : "arrow.up.arrow.down.circle.fill")
                    }
                    Spacer(minLength: 0)
                    if !typeSize.isAccessibilitySize {
                        Text(books.count == 1 ? "1 book" : "\(books.count.formatted()) books")
                            .foregroundStyle(Paper.secondary)
                    }
                    if translationUnavailable {
                        Button("Retry English", systemImage: "arrow.clockwise") {
                            translationUnavailable = false
                            translationAttempt += 1
                        }
                        .labelStyle(.iconOnly)
                    }
                }
                .frame(minHeight: 48)
                catalogCoverageControls(catalog, coverage: coverage)
            }
            .font(.subheadline.weight(.medium))
            .buttonStyle(.borderless)
            .padding(.horizontal, 16)
            .background(Paper.background)
            .overlay(alignment: .bottom) { Divider() }
        }
        .sheet(isPresented: $showsFilters) {
            WolneLekturyFilterView(catalog: catalog, filters: $filters)
        }
    }

    @ViewBuilder
    private func catalogCoverageControls(
        _ catalog: WolneLekturyCatalog, coverage: [String: BookVocabularyCoverage]
    ) -> some View {
        let checked = catalog.books.filter { coverage[BookVocabularyCoverage.key(for: $0)] != nil }.count
        if checked < catalog.books.count || batchMessage != nil {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    if checksAllBooks {
                        Button("Pause", systemImage: "pause.circle") { checksAllBooks = false }
                            .accessibilityLabel("Pause catalog vocabulary check")
                    } else if checked < catalog.books.count {
                        Button(checked == 0 ? "Check all books" : "Check remaining books",
                               systemImage: "checkmark.circle") {
                            batchMessage = nil
                            checksAllBooks = true
                        }
                    }
                    Spacer(minLength: 4)
                    if checked > 0 || checksAllBooks {
                        Text("\(checked.formatted()) of \(catalog.books.count.formatted()) checked")
                            .monospacedDigit()
                            .foregroundStyle(Paper.secondary)
                    }
                }
                if checksAllBooks {
                    ProgressView(value: Double(checked), total: Double(catalog.books.count))
                        .accessibilityLabel("Catalog vocabulary check")
                } else if let batchMessage {
                    Text(batchMessage).foregroundStyle(Paper.secondary)
                }
            }
            .font(.footnote)
            .padding(.bottom, 10)
        }
    }

    private func checkRemainingBooks(in catalog: WolneLekturyCatalog) async {
        var skipped = 0
        for book in catalog.books {
            guard !Task.isCancelled else { return }
            guard model.bookVocabularyCoverage[BookVocabularyCoverage.key(for: book)] == nil else { continue }
            do {
                try await model.refreshBookVocabularyCoverage(for: book, force: false)
            } catch {
                guard !Task.isCancelled else { return }
                switch error {
                case is URLError, WolneLektury.CatalogError.serviceUnavailable:
                    batchMessage = "Paused. \(error.localizedDescription)"
                    checksAllBooks = false
                    return
                default:
                    skipped += 1
                }
            }
            do { try await Task.sleep(for: .milliseconds(300)) }
            catch { return }
        }
        guard !Task.isCancelled else { return }
        batchMessage = skipped == 0 ? "Catalog check complete." : "Couldn’t check \(skipped.formatted()) titles."
        checksAllBooks = false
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
                    picker("Gatunek (Genre)", values: catalog.genres, selection: $filters.genre)
                    picker("Epoka (Literary period)", values: catalog.epochs, selection: $filters.epoch)
                    picker("Rodzaj (Literary form)", values: catalog.kinds, selection: $filters.kind)
                    Toggle("Ma audiobook (Has audiobook)", isOn: $filters.hasAudio)
                }
                Section {
                    Picker("Trudność (Difficulty)", selection: $filters.difficulty) {
                        Text("Dowolna (Any)").tag(nil as WolneLekturyDifficulty?)
                        ForEach(WolneLekturyDifficulty.allCases, id: \.self) { level in
                            Text(WolneLekturyLabels.difficulty(level)).tag(Optional(level))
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
            Text("Dowolne (Any)").tag(nil as String?)
            ForEach(values, id: \.self) { Text(WolneLekturyLabels.metadata($0)).tag(Optional($0)) }
        }
        .pickerStyle(.navigationLink)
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
                    WolneLekturyCover(url: book.thumbnailURL, width: 86)
                    VStack(alignment: .leading, spacing: 5) {
                        Text(book.title)
                            .font(.system(.title, design: .serif))
                            .accessibilityAddTraits(.isHeader)
                        if let englishTitle = model.wolneLekturyEnglishTitle(for: book) {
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
                BookVocabularyCoverageView(coverage: model.bookVocabularyCoverage[BookVocabularyCoverage.key(for: book)]) {
                    try await model.refreshBookVocabularyCoverage(for: book, force: $0)
                }
                WolneLekturyDescription(url: book.url, model: model)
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
    @State private var state = LoadState.loading
    @State private var attempt = 0

    private enum LoadState {
        case loading
        case loaded([String])
        case failed
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("About the book").font(.headline).accessibilityAddTraits(.isHeader)
            switch state {
            case .loading:
                ProgressView("Loading description…")
            case .loaded(let paragraphs) where paragraphs.isEmpty:
                Text("Wolne Lektury has no description for this book.")
                    .foregroundStyle(Paper.secondary)
            case .loaded(let paragraphs):
                #if !targetEnvironment(simulator)
                if #available(iOS 18.0, *) {
                    WolneLekturyEnglishDescription(url: url, paragraphs: paragraphs, model: model)
                    Text("Polish").font(.subheadline.weight(.semibold)).accessibilityAddTraits(.isHeader)
                }
                #endif
                Text(paragraphs.joined(separator: "\n\n"))
                    .foregroundStyle(Paper.secondary)
            case .failed:
                Text("Couldn’t load the description.").foregroundStyle(Paper.secondary)
                Button("Retry") { attempt += 1 }
            }
        }
        .task(id: attempt) {
            state = .loading
            do {
                let paragraphs = try await model.wolneLekturyDescription(at: url)
                try Task.checkCancellation()
                state = .loaded(paragraphs)
            } catch {
                if !Task.isCancelled { state = .failed }
            }
        }
    }
}

@available(iOS 18.0, *)
private struct WolneLekturyEnglishDescription: View {
    let url: URL
    let paragraphs: [String]
    let model: ReaderModel
    @State private var configuration = TranslationSession.Configuration(
        source: .init(identifier: "pl"), target: .init(identifier: "en")
    )
    @State private var failed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("English").font(.subheadline.weight(.semibold)).accessibilityAddTraits(.isHeader)
            if let translation = model.wolneLekturyEnglishDescriptions[url] {
                Text(translation).foregroundStyle(Paper.secondary)
            } else if failed {
                Button("Retry English translation") {
                    failed = false
                    configuration.invalidate()
                }
            } else {
                ProgressView("Translating description…")
            }
        }
        .padding(.bottom, 8)
        .translationTask(configuration) { session in
            guard model.wolneLekturyEnglishDescriptions[url] == nil else { return }
            do {
                let requests = paragraphs.map { TranslationSession.Request(sourceText: $0) }
                let translations = try await session.translations(from: requests)
                try Task.checkCancellation()
                model.wolneLekturyEnglishDescriptions[url] = translations.map(\.targetText)
                    .joined(separator: "\n\n")
            } catch {
                if !Task.isCancelled { failed = true }
            }
        }
    }
}

@available(iOS 18.0, *)
private struct WolneLekturyTitleTranslation: ViewModifier {
    let attempt: Int
    @Binding var unavailable: Bool
    let visibleBooks: Set<WolneLekturyBook>
    let model: ReaderModel

    private struct BatchSink {
        let id: UUID
        let continuation: AsyncStream<Set<WolneLekturyBook>>.Continuation
    }

    @State private var configuration: TranslationSession.Configuration?
    @State private var sink: BatchSink?

    func body(content: Content) -> some View {
        content
            .onChange(of: attempt, initial: true) { _, _ in
                if configuration == nil {
                    configuration = .init(source: .init(identifier: "pl"), target: .init(identifier: "en"))
                } else {
                    configuration?.invalidate()
                }
            }
            .onChange(of: visibleBooks) { _, books in
                sink?.continuation.yield(books)
            }
            .translationTask(configuration) { session in
                await translateTitles(with: session)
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
            if !Task.isCancelled { unavailable = true }
        }
    }
}
