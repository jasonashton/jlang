import Foundation
@testable import JlangReader
import XCTest

final class WolneLekturyTests: XCTestCase {
    func testSearchCombinesGenrePeriodFormDifficultyAndAudio() throws {
        let books = try JSONDecoder().decode([WolneLekturyBook].self, from: Data("""
            [
              {
                "slug": "bajka", "title": "Mała bajka", "author": "Łucja", "kind": "Epika",
                "genre": "Bajka, Przypowieść", "epoch": "Modernizm, Współczesność", "has_audio": true,
                "url": "https://wolnelektury.pl/katalog/lektura/bajka/", "href": "https://wolnelektury.pl/api/books/bajka/"
              },
              {
                "slug": "piesn", "title": "Pieśń", "author": "Łucja", "kind": "Liryka",
                "genre": "Pieśń", "epoch": "Barok", "has_audio": false,
                "url": "https://wolnelektury.pl/katalog/lektura/piesn/", "href": "https://wolnelektury.pl/api/books/piesn/"
              }
            ]
            """.utf8))
        let catalog = WolneLekturyCatalog(books: books)
        XCTAssertEqual(Set(catalog.genres), ["Bajka", "Przypowieść", "Pieśń"])
        XCTAssertEqual(catalog.matching("lucja").map(\.id), ["bajka", "piesn"])
        var filters = WolneLekturyFilters()
        filters.genre = "Przypowieść"
        filters.epoch = "Współczesność"
        filters.kind = "Epika"
        filters.difficulty = .easier
        filters.hasAudio = true
        XCTAssertEqual(catalog.matching("lucja", filters: filters).map(\.id), ["bajka"])
        filters.epoch = "Barok"
        XCTAssertTrue(catalog.matching("", filters: filters).isEmpty)
        XCTAssertEqual(books[1].difficulty, .challenging)
    }

    func testKnownWordSortRanksByPercentageAndKeepsUnscoredBooksLast() throws {
        let slugs = ["unscored", "high", "low", "also-high", "zero", "no-words"]
        let records = slugs.map { slug in
            [
                "slug": slug, "title": slug, "author": "Autor", "genre": "Powieść",
                "url": "https://wolnelektury.pl/katalog/lektura/\(slug)/",
                "href": "https://wolnelektury.pl/api/books/\(slug)/"
            ]
        }
        let data = try JSONSerialization.data(withJSONObject: records)
        let books = try JSONDecoder().decode([WolneLekturyBook].self, from: data)
        let counts = ["high": (9, 10), "low": (80, 100), "also-high": (90, 100),
                      "zero": (0, 10), "no-words": (0, 0)]
        let coverage = Dictionary(uniqueKeysWithValues: books.compactMap { book -> (String, BookVocabularyCoverage)? in
            guard let (known, total) = counts[book.id] else { return nil }
            return (BookVocabularyCoverage.key(for: book),
                    BookVocabularyCoverage(knownWords: known, totalWords: total, checkedAt: .now))
        })

        XCTAssertEqual(WolneLekturySort.catalogOrder.ordered(books, coverage: coverage).map(\.id), slugs)
        XCTAssertEqual(WolneLekturySort.mostKnown.ordered(books, coverage: coverage).map(\.id),
                       ["high", "also-high", "low", "zero", "unscored", "no-words"])
        XCTAssertEqual(WolneLekturySort.leastKnown.ordered(books, coverage: coverage).map(\.id),
                       ["zero", "low", "high", "also-high", "unscored", "no-words"])
    }

    func testDescriptionKeepsEditorialParagraphsAndOmitsTableOfContents() {
        let html = """
            <p>Page controls</p>
            <div class="l-article__overlay abstract" data-max-height="327">
              <p><em>Lalka</em> Bolesława Prusa.</p>
              <p>Warszawa&nbsp;&amp; okolice.</p>
              <div class="toc"><p>Table of contents</p></div>
            </div>
            <p>Related books</p>
            """
        XCTAssertEqual(WolneLektury.descriptionParagraphs(in: html),
                       ["Lalka Bolesława Prusa.", "Warszawa & okolice."])
        XCTAssertEqual(WolneLektury.descriptionParagraphs(in: "<p>No abstract</p>"), [])
    }
}
