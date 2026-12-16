import Foundation

/// Tags word occurrences in a Polish sentence so on-device translation spans can align back to inline glosses.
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

    // A translation can express the right meaning but drop its source attribute.
    // Only recover unambiguous, whole-word matches, never position by proximity.
    public static func supplement(
        _ aligned: [Int: String], sentence: String, translation: String,
        vocabulary: [String: ReadingVocabulary]
    ) -> [Int: String] {
        guard !vocabulary.isEmpty else { return aligned }
        let source = WordForms.ranges(in: sentence).map { WordForms.key(for: String(sentence[$0])) }
        let occurrences = Dictionary(grouping: source.indices, by: { source[$0] })
        let target = WordForms.ranges(in: translation).map { translation[$0].lowercased() }
        let claimed = Set(aligned.values.map { $0.lowercased() })
        let unique = Set(Dictionary(grouping: target, by: { $0 }).filter { $0.value.count == 1 }.keys)
            .subtracting(claimed)
        var proposals: [String: [Int]] = [:]
        for (key, positions) in occurrences {
            guard positions.count == 1, let index = positions.first, aligned[index] == nil,
                  let word = vocabulary[key], word.card.status != .learned, word.card.status != .ignored,
                  let match = word.uniqueTranslation(in: unique) else { continue }
            proposals[match, default: []].append(index)
        }
        var result = aligned
        for (match, positions) in proposals where positions.count == 1 {
            result[positions[0]] = match
        }
        return result
    }
}
