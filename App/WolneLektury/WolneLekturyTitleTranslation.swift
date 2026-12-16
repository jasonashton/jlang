import JlangReader
import SwiftUI
@preconcurrency import Translation

@available(iOS 18.0, *)
struct WolneLekturyTitleTranslation: ViewModifier {
    let attempt: Int
    @Binding var unavailable: Bool
    let visibleBooks: Set<WolneLekturyBook>
    let wolneLektury: WolneLekturyModel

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
                let missing = books.filter { wolneLektury.englishTitles[$0.id] == nil }
                guard !missing.isEmpty else { continue }
                let pairs = missing.map { ($0.id, $0.title) }
                let translated = try await Self.translate(pairs, using: session)
                try Task.checkCancellation()
                for (id, title) in translated {
                    wolneLektury.englishTitles[id] = title
                }
            }
        } catch {
            if !Task.isCancelled { unavailable = true }
        }
    }

    private nonisolated static func translate(
        _ items: [(id: String, title: String)], using session: TranslationSession
    ) async throws -> [(String, String)] {
        let requests = items.map { TranslationSession.Request(sourceText: $0.title, clientIdentifier: $0.id) }
        let responses = try await session.translations(from: requests)
        return responses.compactMap { response in
            response.clientIdentifier.map { ($0, response.targetText) }
        }
    }
}
