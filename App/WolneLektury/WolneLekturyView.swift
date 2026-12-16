import JlangReader
import SwiftUI

struct WolneLekturyView: View {
    let close: () -> Void
    @Environment(LibraryModel.self) private var library
    @Environment(WolneLekturyModel.self) private var wolneLektury
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(AppStorageKeys.wolneLekturySort) private var sort: WolneLekturySort = .catalogOrder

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
    @State private var displayedBooks: [WolneLekturyBook]?
    @State private var lastQuery = ""
    @State private var checkedCount = 0

    private struct CatalogQuery: Equatable {
        let catalogCount: Int
        let query: String
        let filters: WolneLekturyFilters
        let sort: WolneLekturySort
        let coverageRevision: Int
    }

    var body: some View {
        if #available(iOS 18.0, *) {
            navigation.modifier(WolneLekturyTitleTranslation(
                attempt: translationAttempt, unavailable: $translationUnavailable,
                visibleBooks: visibleBooks.union(path.suffix(1)), wolneLektury: wolneLektury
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
                WolneLekturyBookView(book: book, close: close)
            }
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", action: close)
                        .disabled(library.isImporting)
                }
            }
        }
        .foregroundStyle(Paper.ink)
        .tint(Paper.accent)
        .interactiveDismissDisabled(library.isImporting)
        .task(id: loadAttempt) {
            do {
                let loaded = try await wolneLektury.loadCatalog()
                catalog = loaded
                if displayedBooks == nil, query.isEmpty, filters.count == 0, sort == .catalogOrder {
                    displayedBooks = loaded.books
                }
            } catch {
                if !Task.isCancelled { loadFailed = true }
            }
        }
        .task(id: checksAllBooks && scenePhase == .active) {
            guard checksAllBooks, scenePhase == .active, let catalog else { return }
            await checkRemainingBooks(in: catalog)
        }
        .task(id: library.coverageRevision) {
            guard let catalog else {
                checkedCount = 0
                return
            }
            let currentCoverage = library.bookVocabularyCoverage
            let checked = await runDetached(priority: .utility) {
                catalog.books.reduce(into: 0) { count, book in
                    if currentCoverage[BookVocabularyCoverage.key(for: book)] != nil { count += 1 }
                }
            }
            if !Task.isCancelled { checkedCount = checked }
        }
        .onChange(of: catalog?.books.count) { _, _ in
            guard let catalog else {
                checkedCount = 0
                return
            }
            let coverage = library.bookVocabularyCoverage
            checkedCount = catalog.books.reduce(into: 0) { count, book in
                if coverage[BookVocabularyCoverage.key(for: book)] != nil { count += 1 }
            }
        }
        .task(id: CatalogQuery(
            catalogCount: catalog?.books.count ?? 0,
            query: query,
            filters: filters,
            sort: sort,
            coverageRevision: sort == .catalogOrder ? 0 : library.coverageRevision
        )) {
            guard let catalog else {
                displayedBooks = nil
                return
            }
            let currentQuery = query
            let queryChanged = currentQuery != lastQuery
            lastQuery = currentQuery
            let currentFilters = filters
            let currentSort = sort
            let currentCoverage = library.bookVocabularyCoverage
            if queryChanged, !currentQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
            }
            let books = await runDetached(priority: .userInitiated) {
                currentSort.ordered(
                    catalog.matching(currentQuery, filters: currentFilters),
                    coverage: currentCoverage
                )
            }
            if !Task.isCancelled {
                displayedBooks = books
            }
        }
    }

    private func bookList(_ catalog: WolneLekturyCatalog) -> some View {
        let coverage = library.bookVocabularyCoverage
        let books = displayedBooks ?? catalog.books
        let imported = Set(library.books.compactMap(\.wolneLekturyURL))
        return List(books) { book in
            NavigationLink(value: book) {
                HStack(spacing: 12) {
                    RemoteBookCover(url: book.thumbnailURL, width: 42)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(book.title)
                            .font(.system(.headline, design: .serif))
                        if let title = wolneLektury.englishTitle(for: book) {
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
            if let displayedBooks, displayedBooks.isEmpty {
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
                catalogCoverageControls(catalog)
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
    private func catalogCoverageControls(_ catalog: WolneLekturyCatalog) -> some View {
        let checked = checkedCount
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
            guard library.bookVocabularyCoverage[BookVocabularyCoverage.key(for: book)] == nil else { continue }
            do {
                try await library.refreshBookVocabularyCoverage(for: book, force: false)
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
