import Foundation
import NaturalLanguage
import ZIPFoundation

public enum EPUBError: LocalizedError {
    case invalidArchive
    case missingDocument(String)
    case unreadableDocument(String)
    case emptyBook

    public var errorDescription: String? {
        switch self {
        case .invalidArchive: "This file could not be opened as an EPUB."
        case .missingDocument(let name): "The EPUB is missing \(name)."
        case .unreadableDocument(let name): "The EPUB document \(name) could not be read."
        case .emptyBook: "This EPUB has no readable text."
        }
    }
}

struct ImportedEPUB {
    let book: Book
    let cover: Data?
}

enum EPUB {
    static func read(from url: URL, fallbackTitle: String) throws -> ImportedEPUB {
        let archive: Archive
        do {
            archive = try Archive(url: url, accessMode: .read)
        } catch {
            throw EPUBError.invalidArchive
        }

        func data(at path: String) throws -> Data {
            guard let entry = archive[path], entry.type == .file else {
                throw EPUBError.missingDocument(path)
            }
            var contents = Data()
            _ = try archive.extract(entry) { contents.append($0) }
            return contents
        }

        let containerPath = "META-INF/container.xml"
        let container = ContainerDocument()
        try parseXML(data(at: containerPath), named: containerPath, with: container)
        guard let rootfile = container.rootfile, let packagePath = resolve(rootfile, relativeTo: "") else {
            throw EPUBError.unreadableDocument(containerPath)
        }

        let package = PackageDocument()
        try parseXML(data(at: packagePath), named: packagePath, with: package)
        let navigationPath = package.navigation.flatMap { resolve($0.href, relativeTo: packagePath) }
        let navigation = navigationPath.map { path -> [String: [NavigationPoint]] in
            guard let xml = try? data(at: path) else { return [:] }
            let document = NavigationDocument(isNCX: path.lowercased().hasSuffix(".ncx"))
            guard (try? parseXML(readingXML(xml), named: path, with: document)) != nil else { return [:] }
            return Dictionary(grouping: document.points.compactMap { point in
                resolve(point.href, relativeTo: path).map { ($0, point) }
            }, by: { $0.0 }).mapValues { $0.map(\.1) }
        } ?? [:]
        var chapters: [Chapter] = []
        var unreadableChapter: Error?
        let tokenizer = NLTokenizer(unit: .sentence)
        tokenizer.setLanguage(.polish)

        guard !package.spine.isEmpty else { throw EPUBError.unreadableDocument(packagePath) }
        for id in package.spine {
            guard let item = package.items[id] else { throw EPUBError.unreadableDocument(packagePath) }
            guard item.isReadingDocument else { continue }
            guard let path = resolve(item.href, relativeTo: packagePath) else {
                throw EPUBError.unreadableDocument(packagePath)
            }
            let document = ReadingDocument()
            do {
                try parseXML(readingXML(data(at: path)), named: path, with: document)
            } catch {
                unreadableChapter = error
                continue
            }

            var paragraphs: [[String]] = []
            for paragraph in document.paragraphs {
                tokenizer.string = paragraph
                let parts = tokenizer.tokens(for: paragraph.startIndex..<paragraph.endIndex)
                    .map { String(paragraph[$0]).trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                paragraphs.append(parts.isEmpty ? [paragraph] : parts)
            }
            guard !paragraphs.isEmpty else { continue }
            var titles: [Int: String] = [:]
            for point in navigation[path] ?? [] {
                let start: Int? = if let fragment = point.fragment { document.anchors[fragment] } else { 0 }
                if let start, paragraphs.indices.contains(start), titles[start] == nil {
                    titles[start] = point.title
                }
            }
            titles[0] = titles[0] ?? document.title ?? "Section \(chapters.count + 1)"
            let starts = titles.keys.sorted()
            for (index, start) in starts.enumerated() {
                let end = index + 1 < starts.count ? starts[index + 1] : paragraphs.count
                var sentences: [String] = []
                var paragraphStarts: [Int] = []
                for paragraph in paragraphs[start..<end] {
                    paragraphStarts.append(sentences.count)
                    sentences.append(contentsOf: paragraph)
                }
                chapters.append(Chapter(
                    id: index == 0 ? id : "\(id)#\(start)", title: titles[start] ?? id,
                    sentences: sentences, paragraphStarts: paragraphStarts
                ))
            }
        }

        if let unreadableChapter { throw unreadableChapter }
        guard !chapters.isEmpty else { throw EPUBError.emptyBook }
        var coverPath = package.cover.flatMap { resolve($0.href, relativeTo: packagePath) }
        if coverPath == nil,
           let reference = package.coverReference,
           let path = resolve(reference, relativeTo: packagePath) {
            let document = CoverDocument()
            if let xml = try? data(at: path),
               (try? parseXML(readingXML(xml), named: path, with: document)) != nil {
                coverPath = document.image.flatMap { resolve($0, relativeTo: path) }
            }
        }
        let cover = coverPath.flatMap { try? data(at: $0) }
        let title = package.title ?? fallbackTitle
        return ImportedEPUB(book: Book(
            title: title, author: package.author, chapters: chapters, isbn: package.isbn,
            language: package.language, includesNavigation: !navigation.isEmpty
        ), cover: cover)
    }

    private static func parseXML(_ data: Data, named name: String, with delegate: XMLParserDelegate) throws {
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = true
        parser.shouldResolveExternalEntities = false
        parser.delegate = delegate
        guard parser.parse(), parser.parserError == nil else { throw EPUBError.unreadableDocument(name) }
    }

    private static func resolve(_ link: String, relativeTo file: String) -> String? {
        let path = link.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)[0]
        guard let decoded = String(path).removingPercentEncoding,
              !decoded.isEmpty, !decoded.hasPrefix("/"), !decoded.contains(":") else { return nil }
        var components = file.split(separator: "/").dropLast().map(String.init)
        for component in decoded.split(separator: "/") {
            switch component {
            case ".": continue
            case "..":
                guard !components.isEmpty else { return nil }
                components.removeLast()
            default: components.append(String(component))
            }
        }
        return components.isEmpty ? nil : components.joined(separator: "/")
    }

    private static func readingXML(_ data: Data) -> Data {
        guard var text = String(data: data, encoding: .utf8) else { return data }
        for (entity, value) in htmlEntities {
            if text.contains(entity) {
                text = text.replacingOccurrences(of: entity, with: value)
            }
        }
        return Data(text.utf8)
    }

    private static let htmlEntities = [
        "&nbsp;": "&#160;", "&shy;": "&#173;", "&ndash;": "&#8211;", "&mdash;": "&#8212;",
        "&hellip;": "&#8230;", "&lsquo;": "&#8216;", "&rsquo;": "&#8217;",
        "&ldquo;": "&#8220;", "&rdquo;": "&#8221;", "&bdquo;": "&#8222;",
        "&laquo;": "&#171;", "&raquo;": "&#187;", "&ensp;": "&#8194;",
        "&emsp;": "&#8195;", "&thinsp;": "&#8201;", "&copy;": "&#169;"
    ]
}

private final class ContainerDocument: NSObject, XMLParserDelegate {
    var rootfile: String?

    func parser(
        _ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
        qualifiedName: String?, attributes: [String: String]
    ) {
        if name == "rootfile", rootfile == nil {
            rootfile = attributes["full-path"]
        }
    }
}

private struct ManifestItem {
    let href: String
    let mediaType: String
    let properties: Set<Substring>

    var isReadingDocument: Bool {
        ["application/xhtml+xml", "text/html"].contains(mediaType) && !properties.contains("nav")
    }
}

private final class PackageDocument: NSObject, XMLParserDelegate {
    var title: String?
    var author: String?
    var isbn: String?
    var language: String?
    var items: [String: ManifestItem] = [:]
    var spine: [String] = []
    var coverReference: String?
    private var coverID: String?
    private var navigationID: String?
    private var metadataElement: String?
    private var text = ""

    var cover: ManifestItem? {
        items.values.first(where: { $0.properties.contains("cover-image") })
            ?? coverID.flatMap { items[$0] }
            ?? items.values.sorted(by: { $0.href < $1.href }).first {
                $0.mediaType.hasPrefix("image/") && $0.href.split(separator: "/").last?.lowercased().hasPrefix("cover.") == true
            }
    }

    var navigation: ManifestItem? {
        items.values.first { $0.properties.contains("nav") }
            ?? navigationID.flatMap { items[$0] }
            ?? items.values.first { $0.mediaType == "application/x-dtbncx+xml" }
    }

    func parser(
        _ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
        qualifiedName: String?, attributes: [String: String]
    ) {
        switch name {
        case "title" where title == nil, "creator" where author == nil,
             "identifier" where isbn == nil, "language" where language == nil:
            metadataElement = name
            text = ""
        case "meta" where attributes["name"] == "cover":
            coverID = attributes["content"]
        case "reference" where attributes["type"] == "cover":
            coverReference = attributes["href"]
        case "item":
            if let id = attributes["id"], let href = attributes["href"], let type = attributes["media-type"] {
                items[id] = ManifestItem(
                    href: href, mediaType: type, properties: Set((attributes["properties"] ?? "").split(separator: " "))
                )
            }
        case "spine":
            navigationID = attributes["toc"]
        case "itemref" where attributes["linear"] != "no":
            if let id = attributes["idref"] { spine.append(id) }
        default: break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if metadataElement != nil { text += string }
    }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        guard name == metadataElement else { return }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            switch name {
            case "title": title = trimmed
            case "creator": author = trimmed
            case "identifier": isbn = BookMetadataLookup.isbn(from: trimmed)
            case "language": language = trimmed
            default: break
            }
        }
        metadataElement = nil
    }
}

private final class ReadingDocument: NSObject, XMLParserDelegate {
    private static let headings: Set<String> = ["h1", "h2", "h3", "h4", "h5", "h6"]
    private static let blocks: Set<String> = ["p", "div", "section", "article", "li", "blockquote", "pre", "td", "figcaption", "hr"]
    private static let ignored: Set<String> = ["head", "nav", "script", "style", "svg", "math", "rt", "rp"]
    private var depth = 0
    private var inBody = false
    private var ignoredDepth: Int?
    private var headingDepth: Int?
    private var text = ""
    var paragraphs: [String] = []
    var title: String?
    var anchors: [String: Int] = [:]

    func parser(
        _ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
        qualifiedName: String?, attributes: [String: String]
    ) {
        let name = name.lowercased()
        depth += 1
        guard ignoredDepth == nil else { return }
        if name == "body" { inBody = true }
        guard inBody else { return }
        if Self.ignored.contains(name) || attributes["epub:type"]?.split(separator: " ").contains("toc") == true {
            ignoredDepth = depth
        } else if Self.headings.contains(name) {
            flush()
            if title == nil { headingDepth = depth }
        } else if Self.blocks.contains(name) {
            flush()
        } else if name == "br" {
            text += " "
        }
        if let id = attributes["id"] ?? attributes["name"] { anchors[id] = paragraphs.count }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if inBody, ignoredDepth == nil { text += string }
    }

    func parser(_ parser: XMLParser, foundCDATA data: Data) {
        if let string = String(data: data, encoding: .utf8) { self.parser(parser, foundCharacters: string) }
    }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        defer { depth -= 1 }
        if let ignoredDepth {
            if ignoredDepth == depth { self.ignoredDepth = nil }
            return
        }

        let name = name.lowercased()
        if headingDepth == depth {
            let heading = clean(text)
            if !heading.isEmpty { title = heading }
            headingDepth = nil
        }
        if inBody, name == "body" || Self.blocks.contains(name) || Self.headings.contains(name) { flush() }
        if name == "body" { inBody = false }
    }

    private func clean(_ value: String) -> String {
        value.replacingOccurrences(of: "\u{00AD}", with: "")
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
    }

    private func flush() {
        let paragraph = clean(text)
        if !paragraph.isEmpty { paragraphs.append(paragraph) }
        text = ""
    }
}

private struct NavigationPoint {
    let href: String
    let title: String

    var fragment: String? {
        guard let separator = href.firstIndex(of: "#") else { return nil }
        return String(href[href.index(after: separator)...]).removingPercentEncoding
    }
}

private final class NavigationDocument: NSObject, XMLParserDelegate {
    let isNCX: Bool
    var points: [NavigationPoint] = []
    private var depth = 0
    private var pointDepth = 0
    private var navDepth: Int?
    private var capturesText = false
    private var title = ""
    private var href: String?

    init(isNCX: Bool) {
        self.isNCX = isNCX
    }

    func parser(
        _ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
        qualifiedName: String?, attributes: [String: String]
    ) {
        depth += 1
        if isNCX {
            if name == "navPoint" {
                pointDepth += 1
                if pointDepth == 1 { title = ""; href = nil }
            }
            guard pointDepth == 1 else { return }
            if name == "content" { href = attributes["src"] }
            if name == "text" { capturesText = true }
        } else {
            let type = attributes["epub:type"] ?? attributes["type"]
            if name == "nav", type?.split(separator: " ").contains("toc") == true {
                navDepth = depth
            }
            guard navDepth != nil else { return }
            if name == "li" { pointDepth += 1 }
            if name == "a", pointDepth == 1 {
                href = attributes["href"]
                title = ""
                capturesText = true
            }
        }
    }

    func parser(_ parser: XMLParser, foundCharacters text: String) {
        if capturesText { title += text }
    }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        defer { depth -= 1 }
        if isNCX {
            if name == "text" { capturesText = false }
            if name == "navPoint" {
                if pointDepth == 1 { appendPoint() }
                pointDepth -= 1
            }
        } else if navDepth != nil {
            if name == "a", pointDepth == 1 {
                capturesText = false
                appendPoint()
            }
            if name == "li" { pointDepth -= 1 }
            if navDepth == depth { navDepth = nil }
        }
    }

    private func appendPoint() {
        let title = title.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        if let href, !title.isEmpty { points.append(NavigationPoint(href: href, title: title)) }
    }
}

private final class CoverDocument: NSObject, XMLParserDelegate {
    var image: String?

    func parser(
        _ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
        qualifiedName: String?, attributes: [String: String]
    ) {
        guard image == nil else { return }
        if name == "img" { image = attributes["src"] }
        if name == "image" { image = attributes["xlink:href"] ?? attributes["href"] }
    }
}
