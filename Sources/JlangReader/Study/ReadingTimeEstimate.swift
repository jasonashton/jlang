import Foundation

/// Estimated time remaining to finish the current chapter and book at a given reading pace.
public struct ReadingTimeEstimate: Equatable, Sendable {
    static let minimumPaceSeconds: TimeInterval = 30

    public let chapter: TimeInterval
    public let book: TimeInterval
}

/// Prefix-sum word-count index enabling O(1) remaining-time estimates for any reading position.
public struct ReadingWordIndex: Sendable {
    private let chapterOffsets: [[Int]]
    private let totalWords: Int

    public init(book: Book) throws {
        var countedWords = 0
        chapterOffsets = try book.chapters.map { chapter in
            var offsets = [countedWords]
            for sentence in chapter.sentences {
                try Task.checkCancellation()
                countedWords += WordForms.ranges(in: sentence).count
                offsets.append(countedWords)
            }
            return offsets
        }
        totalWords = countedWords
    }

    public func timeRemaining(from position: ReadingPosition, at pace: ReadingPace) -> ReadingTimeEstimate? {
        guard pace.seconds >= ReadingTimeEstimate.minimumPaceSeconds, pace.words > 0,
              chapterOffsets.indices.contains(position.chapter) else { return nil }
        let offsets = chapterOffsets[position.chapter]
        guard position.sentence >= 0, position.sentence < offsets.count - 1,
              let chapterEnd = offsets.last else { return nil }
        let offset = offsets[position.sentence]
        let secondsPerWord = pace.seconds / Double(pace.words)
        return ReadingTimeEstimate(
            chapter: Double(chapterEnd - offset) * secondsPerWord,
            book: Double(totalWords - offset) * secondsPerWord
        )
    }
}
