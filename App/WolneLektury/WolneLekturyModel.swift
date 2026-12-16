import Foundation
import JlangReader

@Observable
@MainActor
final class WolneLekturyModel {
    private var catalog: WolneLekturyCatalog?
    private var descriptions: [URL: [String]] = [:]
    var englishDescriptions: [URL: String] = [:]
    var englishTitles: [String: String] = [:]

    func loadCatalog() async throws -> WolneLekturyCatalog {
        if let catalog { return catalog }
        let loaded = try await WolneLektury.catalog()
        catalog = loaded
        return loaded
    }

    func description(at url: URL) async throws -> [String] {
        if let paragraphs = descriptions[url] { return paragraphs }
        let paragraphs = try await WolneLektury.description(at: url)
        descriptions[url] = paragraphs
        return paragraphs
    }

    func englishTitle(for book: WolneLekturyBook) -> String? {
        guard let title = englishTitles[book.id], !title.isEmpty,
              title.localizedCaseInsensitiveCompare(book.title) != .orderedSame else { return nil }
        return title
    }
}
