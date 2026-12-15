import Foundation

public struct ReadingPosition: Codable, Hashable, Sendable {
    public let chapter: Int
    public let sentence: Int

    public init(chapter: Int = 0, sentence: Int = 0) {
        self.chapter = chapter
        self.sentence = sentence
    }
}

public struct Chapter: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let title: String
    public let sentences: [String]
    public let paragraphStarts: [Int]

    public func paragraph(containing sentence: Int) -> Int {
        paragraphStarts.lastIndex { $0 <= sentence } ?? 0
    }

    public func sentences(inParagraph index: Int) -> ArraySlice<String> {
        let end = index + 1 < paragraphStarts.count ? paragraphStarts[index + 1] : sentences.count
        return sentences[paragraphStarts[index]..<end]
    }
}

public struct Book: Codable, Equatable, Sendable {
    public let title: String
    public let author: String?
    public let chapters: [Chapter]
    public let isbn: String?
    public let language: String?
    let includesNavigation: Bool?

    public var sentenceCount: Int {
        chapters.reduce(0) { $0 + $1.sentences.count }
    }

    public func contains(_ position: ReadingPosition) -> Bool {
        chapters.indices.contains(position.chapter)
            && chapters[position.chapter].sentences.indices.contains(position.sentence)
    }

    public func position(after position: ReadingPosition, withinChapter: Bool = false) -> ReadingPosition? {
        guard contains(position) else { return nil }
        let nextSentence = position.sentence + 1
        if chapters[position.chapter].sentences.indices.contains(nextSentence) {
            return ReadingPosition(chapter: position.chapter, sentence: nextSentence)
        }
        guard !withinChapter else { return nil }
        let nextChapter = position.chapter + 1
        return chapters.indices.contains(nextChapter) ? ReadingPosition(chapter: nextChapter) : nil
    }

    public func position(before position: ReadingPosition) -> ReadingPosition? {
        guard contains(position) else { return nil }
        if position.sentence > 0 {
            return ReadingPosition(chapter: position.chapter, sentence: position.sentence - 1)
        }
        let previousChapter = position.chapter - 1
        guard chapters.indices.contains(previousChapter) else { return nil }
        return ReadingPosition(chapter: previousChapter, sentence: chapters[previousChapter].sentences.count - 1)
    }

    public func ordinal(at position: ReadingPosition) -> Int {
        chapters.prefix(position.chapter).reduce(position.sentence + 1) { $0 + $1.sentences.count }
    }

    public func positions(matching text: String, limit: Int = 50) -> [ReadingPosition] {
        let query = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !query.isEmpty, limit > 0 else { return [] }

        var matches: [ReadingPosition] = []
        for (chapterIndex, chapter) in chapters.enumerated() {
            for (sentenceIndex, sentence) in chapter.sentences.enumerated()
                where sentence.localizedStandardContains(query) {
                matches.append(ReadingPosition(chapter: chapterIndex, sentence: sentenceIndex))
                if matches.count == limit { return matches }
            }
        }
        return matches
    }

    func position(ofOrdinal ordinal: Int) -> ReadingPosition? {
        guard ordinal > 0 else { return nil }
        var remaining = ordinal - 1
        for (index, chapter) in chapters.enumerated() {
            if remaining < chapter.sentences.count { return ReadingPosition(chapter: index, sentence: remaining) }
            remaining -= chapter.sentences.count
        }
        return nil
    }
}
