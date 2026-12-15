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
