import SwiftUI
@preconcurrency import Translation

struct WolneLekturyDescription: View {
    let url: URL
    @Environment(WolneLekturyModel.self) private var wolneLektury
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
                    WolneLekturyEnglishDescription(url: url, paragraphs: paragraphs, wolneLektury: wolneLektury)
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
                let paragraphs = try await wolneLektury.description(at: url)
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
    let wolneLektury: WolneLekturyModel
    @State private var configuration = TranslationSession.Configuration(
        source: .init(identifier: "pl"), target: .init(identifier: "en")
    )
    @State private var failed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("English").font(.subheadline.weight(.semibold)).accessibilityAddTraits(.isHeader)
            if let translation = wolneLektury.englishDescriptions[url] {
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
            guard wolneLektury.englishDescriptions[url] == nil else { return }
            do {
                let translated = try await Self.translate(paragraphs, using: session)
                try Task.checkCancellation()
                wolneLektury.englishDescriptions[url] = translated
            } catch {
                if !Task.isCancelled { failed = true }
            }
        }
    }

    private nonisolated static func translate(
        _ paragraphs: [String], using session: TranslationSession
    ) async throws -> String {
        let requests = paragraphs.map { TranslationSession.Request(sourceText: $0) }
        let translations = try await session.translations(from: requests)
        return translations.map(\.targetText).joined(separator: "\n\n")
    }
}
