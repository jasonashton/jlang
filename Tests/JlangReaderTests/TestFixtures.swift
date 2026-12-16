import Foundation
@testable import JlangReader
import XCTest
import ZIPFoundation

enum TestFixtures {
    static var studyCalendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        calendar.firstWeekday = 2
        return calendar
    }

    static func makeDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    static func writeBook(
        to directory: URL,
        name: String = "sample.epub",
        addNavigation: Bool = false,
        firstHeading: String = "Początek"
    ) throws -> URL {
        let url = directory.appendingPathComponent(name)
        var files = [
            "META-INF/container.xml": """
                <container xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
                  <rootfiles><rootfile full-path="OPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles>
                </container>
                """,
            "OPS/content.opf": """
                <package xmlns="http://www.idpf.org/2007/opf" xmlns:dc="http://purl.org/dc/elements/1.1/">
                  <metadata><dc:title>Podróż</dc:title><dc:creator>Autor</dc:creator></metadata>
                  <manifest>
                    <item id="chapter2" href="text/second.xhtml" media-type="application/xhtml+xml"/>
                    <item id="chapter1" href="text/pierwszy%20rozdzial.xhtml" media-type="application/xhtml+xml"/>
                    <item id="cover" href="cover.jpg" media-type="image/jpeg" properties="cover-image"/>
                  </manifest>
                  <spine><itemref idref="chapter1"/><itemref idref="chapter2"/></spine>
                </package>
                """,
            "OPS/text/pierwszy rozdzial.xhtml": """
                <html xmlns="http://www.w3.org/1999/xhtml">
                  <head><title>Ignore this text</title></head>
                  <body><h1>\(firstHeading)</h1>
                    <p>Zażółć&nbsp;<em>gęślą</em> jaźń. Potem odpocznij!</p>
                    <p id="second">To koniec.</p>
                  </body>
                </html>
                """,
            "OPS/text/second.xhtml": """
                <html xmlns="http://www.w3.org/1999/xhtml">
                  <body><p>Nadchodzi noc. Wracamy.</p></body>
                </html>
                """,
            "OPS/cover.jpg": "cover bytes"
        ]
        if addNavigation {
            files["OPS/content.opf"] = files["OPS/content.opf"]?
                .replacingOccurrences(of: "</manifest>", with: """
                    <item id="toc" href="toc.ncx" media-type="application/x-dtbncx+xml"/>
                    </manifest>
                    """)
                .replacingOccurrences(of: "<spine>", with: #"<spine toc="toc">"#)
            files["OPS/toc.ncx"] = """
                <ncx xmlns="http://www.daisy.org/z3986/2005/ncx/"><navMap>
                  <navPoint><navLabel><text>Rozdział pierwszy</text></navLabel><content src="text/pierwszy%20rozdzial.xhtml"/></navPoint>
                  <navPoint><navLabel><text>Rozdział drugi</text></navLabel><content src="text/pierwszy%20rozdzial.xhtml#second"/></navPoint>
                </navMap></ncx>
                """
        }
        return try writeArchive(files, to: url)
    }

    static func writeArchive(_ files: [String: String], to url: URL) throws -> URL {
        let archive = try Archive(url: url, accessMode: .create)
        for (name, contents) in files {
            let data = Data(contents.utf8)
            try archive.addEntry(with: name, type: .file, uncompressedSize: Int64(data.count), compressionMethod: .deflate) { position, size in
                data.subdata(in: Int(position)..<(Int(position) + size))
            }
        }
        return url
    }
}

final class MockDataTransport: DataTransport, @unchecked Sendable {
    typealias DataHandler = @Sendable (URLRequest) async throws -> (Data, URLResponse)
    typealias DownloadHandler = @Sendable (URL) async throws -> (URL, URLResponse)

    private let dataHandler: DataHandler
    private let downloadHandler: DownloadHandler

    init(
        data: @escaping DataHandler = { _ in throw URLError(.unsupportedURL) },
        download: @escaping DownloadHandler = { _ in throw URLError(.unsupportedURL) }
    ) {
        self.dataHandler = data
        self.downloadHandler = download
    }

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        try await dataHandler(request)
    }

    func download(from url: URL) async throws -> (URL, URLResponse) {
        try await downloadHandler(url)
    }

    static func httpResponse(url: URL, statusCode: Int = 200, mimeType: String? = "application/json") -> HTTPURLResponse {
        var headers: [String: String] = [:]
        if let mimeType { headers["Content-Type"] = mimeType }
        return HTTPURLResponse(url: url, statusCode: statusCode, httpVersion: "HTTP/1.1", headerFields: headers)!
    }
}
