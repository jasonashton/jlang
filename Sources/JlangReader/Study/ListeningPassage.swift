import Foundation

public struct ListeningPassage: Sendable, Identifiable {
    public let chapter: Int
    public let sentences: ArraySlice<String>
    public var id: ReadingPosition { ReadingPosition(chapter: chapter, sentence: sentences.startIndex) }
    public var text: String { sentences.joined(separator: " ") }

    static func passages(in book: Book, before ordinal: Int) -> [Self] {
        var result: [Self] = []
        var remaining = ordinal - 1
        for (index, chapter) in book.chapters.enumerated() {
            guard remaining > 0 else { break }
            let limit = min(remaining, chapter.sentences.count)
            remaining -= limit
            let paragraphs = Set(chapter.paragraphStarts)
            var start = 0
            var words = 0
            func finish(_ end: Int) {
                if words > 0 {
                    result.append(Self(chapter: index, sentences: chapter.sentences[start..<end]))
                }
                words = 0
            }
            for i in 0..<limit {
                let sentence = chapter.sentences[i]
                let count = WordForms.ranges(in: sentence).count
                if count == 0 || sentence == chapter.title {
                    finish(i)
                    continue
                }
                if paragraphs.contains(i) || i - start >= 3 || words + count > 40 { finish(i) }
                if words == 0 { start = i }
                words += count
            }
            finish(limit)
        }
        return result
    }
}

public struct ListeningQuestion: Sendable {
    public let prompt: String
    public let options: [String]
    public let answer: Int
    public let evidence: String

    public init?(prompt: String, correct: String, alternatives: [String], evidence: String, translation: String) {
        let question = prompt.collapsedWhitespace
        let quote = evidence.collapsedWhitespace
        let choices = ([correct] + alternatives).map(\.collapsedWhitespace)
        let keys = choices.map { value in
            value.lowercased().filter { $0.isLetter || $0.isNumber }
        }
        guard question.count >= 8, question.count <= 180, question.hasSuffix("?"),
              choices.count == 3, Set(keys).count == 3, !keys.contains(""),
              choices.allSatisfy({ $0.count <= 110 && !$0.contains("\n") }),
              quote.count >= 8, translation.collapsedWhitespace.contains(quote) else { return nil }
        self.prompt = question
        self.evidence = quote
        let order = choices.indices.shuffled()
        self.options = order.map { choices[$0] }
        guard let answer = order.firstIndex(of: 0) else { return nil }
        self.answer = answer
    }
}
