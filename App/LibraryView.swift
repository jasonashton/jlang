import ImageIO
import JlangReader
import SwiftUI

struct LibraryView: View {
    let books: [LibraryBook]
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

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                header
                studyCard
                Button(action: showReview) {
                    HStack {
                        Label("Review", systemImage: "rectangle.on.rectangle")
                            .font(.subheadline.weight(.semibold))
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Paper.secondary)
                            .accessibilityHidden(true)
                    }
                    .padding(16)
                    .background(Paper.surface, in: RoundedRectangle(cornerRadius: 14))
                    .contentShape(RoundedRectangle(cornerRadius: 14))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("openReview")
                if let current = books.first {
                    continueReading(current)
                    if books.count > 1 {
                        otherBooks
                    }
                } else {
                    emptyLibrary
                }
            }
            .padding(.horizontal, 24)
            .padding(.top, 30)
            .padding(.bottom, 28)
            .frame(maxWidth: 620)
            .frame(maxWidth: .infinity)
        }
        .accessibilityIdentifier("library")
    }

    private var studyCard: some View {
        Button(action: showStats) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Label("Current streak", systemImage: "flame")
                        .font(.subheadline.weight(.semibold))
                    Spacer(minLength: 8)
                    Text(currentStreak.map(dayCount) ?? "—")
                        .font(.system(.title3, design: .serif).monospacedDigit())
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Paper.secondary)
                        .accessibilityHidden(true)
                }
                DailyStudyGoalView(progress: studyProgress, title: "Today’s study goal")
            }
            .padding(16)
            .background(Paper.surface, in: RoundedRectangle(cornerRadius: 14))
            .contentShape(RoundedRectangle(cornerRadius: 14))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("libraryStudyProgress")
    }

    private var header: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: 0) {
                libraryTitle
                Spacer(minLength: 8)
                headerActions
            }
            VStack(alignment: .leading, spacing: 12) {
                libraryTitle
                headerActions
            }
        }
    }

    private var headerActions: some View {
        HStack(spacing: 8) {
            headerButton("Vocabulary", icon: "text.book.closed", action: showVocabulary)
                .accessibilityIdentifier("openVocabulary")
            headerButton("Stats", icon: "chart.bar.xaxis", action: showStats)
                .accessibilityIdentifier("openStats")
            headerButton("Settings", icon: "gearshape", action: showSettings)
                .accessibilityIdentifier("openSettings")
            headerButton("Import EPUB", icon: "square.and.arrow.down", action: showImport)
                .accessibilityIdentifier("openImport")
        }
    }

    private func headerButton(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .labelStyle(.iconOnly)
                .font(.body.weight(.semibold))
                .foregroundStyle(Paper.accent)
                .frame(minWidth: 44, minHeight: 44)
                .background(Paper.surface, in: Circle())
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var libraryTitle: some View {
        Text("Library")
            .font(.system(.largeTitle, design: .serif).weight(.regular))
            .accessibilityAddTraits(.isHeader)
    }

    private var emptyLibrary: some View {
        VStack(alignment: .leading, spacing: 12) {
            Image(systemName: "books.vertical")
                .font(.system(size: 27, weight: .light))
                .foregroundStyle(Paper.accent)
                .accessibilityHidden(true)
            Text("Start with a book")
                .font(.system(.title2, design: .serif))
            Text("Import a Polish EPUB from Files to start reading.")
                .font(.subheadline)
                .foregroundStyle(Paper.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(24)
        .background(Paper.surface, in: RoundedRectangle(cornerRadius: 14))
    }

    private func continueReading(_ book: LibraryBook) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Continue reading")
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                infoButton(book)
            }

            Button { open(book) } label: {
                HStack(alignment: .center, spacing: 16) {
                    BookCover(url: coverURL(book), width: 76)
                    VStack(alignment: .leading, spacing: 7) {
                        Text(book.title)
                            .font(.system(.title3, design: .serif).weight(.medium))
                            .lineLimit(3)
                        if let author = book.author {
                            Text(author)
                                .font(.subheadline)
                                .foregroundStyle(Paper.secondary)
                                .lineLimit(2)
                        }
                        ProgressView(value: Double(book.sentenceNumber), total: Double(book.sentenceCount))
                            .padding(.top, 4)
                            .accessibilityLabel("Reading progress")
                        Text("Sentence \(book.sentenceNumber) of \(book.sentenceCount)")
                            .font(.caption)
                            .monospacedDigit()
                            .foregroundStyle(Paper.secondary)
                    }
                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(Paper.secondary)
                        .accessibilityHidden(true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(15)
                .background(Paper.surface, in: RoundedRectangle(cornerRadius: 14))
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("continueReading")
        }
    }

    private var otherBooks: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Other books")
                .font(.headline)
                .padding(.bottom, 8)
                .accessibilityAddTraits(.isHeader)
            ForEach(books.dropFirst()) { book in
                HStack(spacing: 4) {
                    Button { open(book) } label: {
                        HStack(spacing: 13) {
                            BookCover(url: coverURL(book), width: 42)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(book.title)
                                    .font(.system(.body, design: .serif).weight(.medium))
                                if let author = book.author {
                                    Text(author)
                                        .font(.caption)
                                        .foregroundStyle(Paper.secondary)
                                }
                            }
                            Spacer(minLength: 8)
                            Image(systemName: "chevron.right")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(Paper.secondary)
                                .accessibilityHidden(true)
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

struct BookCover: View {
    let url: URL?
    let width: CGFloat
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 4)
                .fill(Paper.background)
            Image(systemName: "book.closed")
                .font(.system(size: width * 0.30, weight: .light))
                .foregroundStyle(Paper.accent)
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            }
        }
        .frame(width: width, height: width * 1.42)
        .clipShape(.rect(cornerRadius: 4))
        .accessibilityHidden(true)
        .task(id: url) {
            guard let url else {
                image = nil
                return
            }
            let thumbnail = await Task.detached(priority: .utility) {
                guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                      let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                          kCGImageSourceCreateThumbnailFromImageAlways: true,
                          kCGImageSourceThumbnailMaxPixelSize: 360,
                          kCGImageSourceCreateThumbnailWithTransform: true
                      ] as CFDictionary) else { return nil as CGImage? }
                return thumbnail
            }.value
            if !Task.isCancelled { image = thumbnail.map { UIImage(cgImage: $0) } }
        }
    }
}
