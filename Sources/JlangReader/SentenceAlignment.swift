import Foundation

public struct SentenceAlignment: Sendable {
    private enum Occurrence: CodableAttributedStringKey {
        typealias Value = Int
        static let name = "jlang.wordOccurrence"
    }

    public let source: AttributedString
    private let count: Int

    public init(_ sentence: String) {
        var text = AttributedString(sentence)
        let words = WordForms.ranges(in: sentence)
        for (index, word) in words.enumerated() {
            guard let range = Range(word, in: text) else { continue }
            text[range][Occurrence.self] = index
        }
        source = text
        count = words.count
    }

    public func glosses(in translation: AttributedString) -> [Int: String] {
        var result: [Int: String] = [:]
        var seen: Set<Int> = []
        for (index, range) in translation.runs[Occurrence.self] {
            guard let index, (0..<count).contains(index) else { continue }
            // Separated fragments cannot safely be rendered as one inline gloss.
            guard seen.insert(index).inserted else {
                result[index] = nil
                continue
            }
            let text = String(translation[range].characters)
            let words = WordForms.ranges(in: text)
            guard let first = words.first, let last = words.last, words.count <= 3 else { continue }
            result[index] = String(text[first.lowerBound..<last.upperBound])
        }
        return result
    }
}
