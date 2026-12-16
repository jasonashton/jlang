import Foundation
import ImageIO
@testable import JlangReader
import UniformTypeIdentifiers
import XCTest

final class BookMetadataLookupTests: XCTestCase {
    func testISBNParsingValidatesChecksumsAndStripsPrefixes() {
        XCTAssertEqual(BookMetadataLookup.isbn(from: "978-0-306-40615-7"), "9780306406157")
        XCTAssertEqual(BookMetadataLookup.isbn(from: "urn:isbn:9780306406157"), "9780306406157")
        XCTAssertEqual(BookMetadataLookup.isbn(from: "ISBN: 0-8044-2957-X"), "080442957X")
        XCTAssertEqual(BookMetadataLookup.isbn(from: "isbn 0-8044-2957-x"), "080442957X")
        XCTAssertNil(BookMetadataLookup.isbn(from: "978-0-306-40615-8"))
        XCTAssertNil(BookMetadataLookup.isbn(from: "0-8044-2957-9"))
        XCTAssertNil(BookMetadataLookup.isbn(from: "not-an-isbn"))
    }

    func testPolishTitleNormalizationFoldsPolishLAndDiacritics() {
        XCTAssertEqual(BookMetadataLookup.normalized("Lalka — Bolesław Prus"), "lalka boleslaw prus")
        XCTAssertEqual(BookMetadataLookup.normalized("Żółć!"), "zolc")
    }

    func testFindReturnsEditionCoverAndAuthorFromMockedOpenLibrary() async throws {
        let pngData = try makeValidPNG(width: 4, height: 4)
        let transport = MockDataTransport(data: { request in
            let url = try XCTUnwrap(request.url)
            if url.host == "covers.openlibrary.org" {
                return (pngData, MockDataTransport.httpResponse(url: url, mimeType: "image/png"))
            }
            let payload = """
                {
                  "docs": [
                    { "key": "/works/OL123W", "title": "Lalka", "author_name": ["Bolesław Prus"], "cover_i": 42 }
                  ]
                }
                """
            return (Data(payload.utf8), MockDataTransport.httpResponse(url: url))
        })

        let entry = LibraryBook(
            id: "book-1", title: "Lalka", author: nil, sentenceCount: 10,
            hasCover: false, metadataSource: nil, wolneLekturyURL: nil,
            importedAt: .now, lastOpenedAt: nil, position: ReadingPosition(), sentenceNumber: 1, finishedAt: nil
        )
        let match = try await BookMetadataLookup.find(for: entry, isbn: "978-0-306-40615-7", transport: transport)
        let resolved = try XCTUnwrap(match)
        XCTAssertEqual(resolved.author, "Bolesław Prus")
        XCTAssertEqual(resolved.cover, pngData)
        XCTAssertEqual(resolved.source.absoluteString, "https://openlibrary.org/works/OL123W")
    }

    func testFindRejectsAmbiguousTitleMatches() async throws {
        let transport = MockDataTransport(data: { request in
            let url = try XCTUnwrap(request.url)
            let payload = """
                {
                  "docs": [
                    { "key": "/works/OL1W", "title": "Zamek", "author_name": ["Author A"], "cover_i": 1 },
                    { "key": "/works/OL2W", "title": "Zamek", "author_name": ["Author B"], "cover_i": 2 }
                  ]
                }
                """
            return (Data(payload.utf8), MockDataTransport.httpResponse(url: url))
        })
        let entry = LibraryBook(
            id: "book-2", title: "Zamek", author: nil, sentenceCount: 10,
            hasCover: false, metadataSource: nil, wolneLekturyURL: nil,
            importedAt: .now, lastOpenedAt: nil, position: ReadingPosition(), sentenceNumber: 1, finishedAt: nil
        )
        let match = try await BookMetadataLookup.find(for: entry, isbn: nil, transport: transport)
        XCTAssertNil(match)
    }

    func testFindIgnoresOnePixelPlaceholderCover() async throws {
        let tinyPNG = try makeValidPNG(width: 1, height: 1)
        let transport = MockDataTransport(data: { request in
            let url = try XCTUnwrap(request.url)
            if url.host == "covers.openlibrary.org" {
                return (tinyPNG, MockDataTransport.httpResponse(url: url, mimeType: "image/png"))
            }
            let payload = """
                {
                  "docs": [
                    { "key": "/works/OL7W", "title": "Zamek", "author_name": ["Franz Kafka"], "cover_i": 7 }
                  ]
                }
                """
            return (Data(payload.utf8), MockDataTransport.httpResponse(url: url))
        })
        let entry = LibraryBook(
            id: "book-2b", title: "Zamek", author: nil, sentenceCount: 10,
            hasCover: false, metadataSource: nil, wolneLekturyURL: nil,
            importedAt: .now, lastOpenedAt: nil, position: ReadingPosition(), sentenceNumber: 1, finishedAt: nil
        )
        let match = try await BookMetadataLookup.find(for: entry, isbn: nil, transport: transport)
        let resolved = try XCTUnwrap(match)
        XCTAssertEqual(resolved.author, "Franz Kafka")
        XCTAssertNil(resolved.cover)
    }

    func testFindMatchesTitleAndAuthorRegardlessOfWordOrderAndPolishL() async throws {
        let pngData = try makeValidPNG(width: 8, height: 12)
        let transport = MockDataTransport(data: { request in
            let url = try XCTUnwrap(request.url)
            if url.host == "covers.openlibrary.org" {
                return (pngData, MockDataTransport.httpResponse(url: url, mimeType: "image/png"))
            }
            let payload = """
                {
                  "docs": [
                    { "key": "/works/OL99W", "title": "Lalka", "author_name": ["Prus Boleslaw"], "cover_i": 99 }
                  ]
                }
                """
            return (Data(payload.utf8), MockDataTransport.httpResponse(url: url))
        })
        let entry = LibraryBook(
            id: "book-3", title: "Lalka", author: "Bolesław Prus", sentenceCount: 10,
            hasCover: false, metadataSource: nil, wolneLekturyURL: nil,
            importedAt: .now, lastOpenedAt: nil, position: ReadingPosition(), sentenceNumber: 1, finishedAt: nil
        )
        let match = try await BookMetadataLookup.find(for: entry, isbn: nil, transport: transport)
        XCTAssertEqual(match?.cover, pngData)
        XCTAssertEqual(match?.source.absoluteString, "https://openlibrary.org/works/OL99W")
    }

    private func makeValidPNG(width: Int, height: Int) throws -> Data {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let context = try XCTUnwrap(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        let image = try XCTUnwrap(context.makeImage())
        let data = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return data as Data
    }
}
