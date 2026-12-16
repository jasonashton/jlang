import Foundation
import FSRS

/// Owns FSRS-6 vocabulary review schedules (`vocabulary-reviews.json`), candidate queues, and grading.
struct VocabularyReviewStore {
    private let calendar: Calendar
    private var file: JSONFileStore<VocabularyReviewHistory>

    init(directory: URL, calendar: Calendar) {
        self.calendar = calendar
        self.file = JSONFileStore(url: directory.appendingPathComponent("vocabulary-reviews.json"))
    }

    mutating func loadHistory() throws -> VocabularyReviewHistory {
        try file.load(default: VocabularyReviewHistory.init)
    }

    mutating func reviewCards(
        for word: String, cards: [String: StoredWordCard]
    ) throws -> [VocabularyReviewCard] {
        let spelling = WordForms.key(for: word)
        return reviewCards(forSpelling: spelling, cards: cards, history: try loadHistory())
    }

    mutating func enrolledReviews(cards: [String: StoredWordCard]) throws -> [VocabularyReviewItem] {
        try loadHistory().entries.compactMap { spelling, entry in
            guard let status = cards[spelling]?.card.status, status != .ignored else { return nil }
            return VocabularyReviewItem(card: entry.card(for: spelling), status: status)
        }.sorted {
            let left = $0.card.due ?? .distantFuture
            let right = $1.card.due ?? .distantFuture
            return left == right ? $0.id < $1.id : left < right
        }
    }

    mutating func reviewProgress(cutoff: StudyDayEnd, on date: Date) throws -> VocabularyReviewProgress {
        let day = cutoff.studyDate(containing: date, calendar: calendar)
        var reviewed = 0
        var recalled = 0
        for entry in try loadHistory().entries.values {
            for event in entry.events.reversed() {
                guard cutoff.studyDate(containing: event.date, calendar: calendar) >= day else { break }
                guard event.date <= date else { continue }
                reviewed += 1
                if event.grade == .recalled { recalled += 1 }
            }
        }
        return VocabularyReviewProgress(reviewed: reviewed, recalled: recalled)
    }

    mutating func unrolledLearningSpellings(cards: [String: StoredWordCard]) throws -> [String] {
        let history = try loadHistory()
        return cards.compactMap { spelling, record in
            record.card.status == .learning && !spelling.contains(" ") && history.entries[spelling] == nil ? spelling : nil
        }
    }

    mutating func nextReview(
        rankedWords: [String], newLimit: Int, cutoff: StudyDayEnd,
        cards: [String: StoredWordCard], on date: Date
    ) throws -> VocabularyReviewItem? {
        let enrolled = try enrolledReviews(cards: cards)
        if let due = enrolled.first(where: { ($0.card.due ?? .distantFuture) <= date }) { return due }
        let history = try loadHistory()
        guard introducedReviews(in: history, cutoff: cutoff, on: date) < newLimit else { return nil }
        return try newReviewCandidates(rankedWords: rankedWords, limit: 1, matching: 1...1, cards: cards).first
    }

    mutating func ambiguousReviewWords(
        rankedWords: [String], limit: Int, cards: [String: StoredWordCard]
    ) throws -> [String] {
        try newReviewCandidates(rankedWords: rankedWords, limit: limit, matching: 2...Int.max, cards: cards).map(\.id)
    }

    mutating func gradeReview(
        _ card: VocabularyReviewCard, _ grade: VocabularyReviewGrade, id: UUID,
        on date: Date, newLimit: Int?, cutoff: StudyDayEnd, cards: [String: StoredWordCard]
    ) throws -> VocabularyReviewCard {
        var history = try loadHistory()
        let spelling = card.spelling
        if let entry = history.entries[spelling], entry.events.contains(where: { $0.id == id }) {
            return entry.card(for: spelling)
        }
        guard reviewCards(forSpelling: spelling, cards: cards, history: history).contains(card) else {
            throw VocabularyReviewError.cardChanged
        }
        if let due = card.due, due > date { throw VocabularyReviewError.notDue }
        if card.due == nil, let newLimit, introducedReviews(in: history, cutoff: cutoff, on: date) >= newLimit {
            throw VocabularyReviewError.dailyLimitReached
        }

        var entry = history.entries[spelling] ?? .init(meaning: card.meaning, headword: card.headword,
                                                       state: FSRSDefaults().createEmptyCard(now: date))
        let previousState = entry.state.state
        let previousDue = entry.events.isEmpty ? nil : entry.state.due
        let result = try FSRS(parameters: history.parameters).next(card: entry.state, now: date, grade: grade.rating)
        entry.state = result.card
        entry.events.append(.init(
            id: id, date: date, grade: grade, due: result.card.due,
            previousState: previousState, previousDue: previousDue,
            elapsedDays: result.log.elapsedDays, scheduledDays: result.log.scheduledDays,
            resultingState: result.card.state, promptVersion: 1
        ))
        history.entries[spelling] = entry
        history.schemaVersion = VocabularyReviewHistory.currentSchemaVersion
        try file.save(history)
        return entry.card(for: spelling)
    }

    static func reviewDetails(
        for card: VocabularyReviewCard, example: VocabularySource?
    ) -> VocabularyReviewDetails {
        let meanings = PolishDictionary.meanings(for: card.spelling).filter { meaning in
            card.headword == nil || meaning.headword == card.headword
        }
        let exact = meanings.filter { $0.gloss.split(whereSeparator: \.isNewline).contains { $0 == card.meaning } }
        let entry = exact.count == 1 ? exact.first : meanings.count == 1 ? meanings.first : nil
        let form = entry.map { PolishDictionary.inflections(for: card.spelling, entry: $0) } ?? []
        return VocabularyReviewDetails(
            headword: card.headword ?? entry?.headword,
            partOfSpeech: entry?.partOfSpeechLabel,
            inflections: form,
            example: example
        )
    }

    static func findExample(
        for spelling: String, savedSource: VocabularySource?, bookFiles: [(title: String, file: URL)]
    ) async throws -> VocabularySource? {
        if let savedSource { return savedSource }
        guard !spelling.isEmpty else { return nil }
        return try await runDetached(priority: .userInitiated) { () throws -> VocabularySource? in
            for (title, file) in bookFiles {
                try Task.checkCancellation()
                guard let data = try? Data(contentsOf: file),
                      let book = try? JSONDecoder().decode(Book.self, from: data) else { continue }
                if let sentence = try reviewSentence(in: book, spelling: spelling) {
                    return VocabularySource(bookTitle: title, sentence: sentence)
                }
            }
            return nil
        }
    }

    private func reviewCards(
        forSpelling spelling: String, cards: [String: StoredWordCard], history: VocabularyReviewHistory
    ) -> [VocabularyReviewCard] {
        guard let vocabulary = cards[spelling]?.card, vocabulary.status != .ignored else { return [] }
        if let entry = history.entries[spelling] { return [entry.card(for: spelling)] }
        guard vocabulary.status == .learning else { return [] }
        return newReviewCards(for: spelling, vocabulary: vocabulary, meanings: PolishDictionary.meanings(for: spelling))
    }

    private func newReviewCards(
        for spelling: String, vocabulary: WordCard, meanings: [DictionaryMeaning]
    ) -> [VocabularyReviewCard] {
        let customMeaning = vocabulary.meaning.trimmingCharacters(in: .whitespacesAndNewlines)
        if !customMeaning.isEmpty {
            return [.init(spelling: spelling, meaning: customMeaning, headword: nil, due: nil, lastEventID: nil)]
        }

        var choices: [VocabularyReviewCard] = []
        for entry in meanings where entry.allowsInlineGloss {
            for meaning in entry.usableGlossLines {
                let choice = VocabularyReviewCard(spelling: spelling, meaning: meaning, headword: entry.headword,
                                                  due: nil, lastEventID: nil)
                if !choices.contains(choice) { choices.append(choice) }
            }
        }
        return choices
    }

    private mutating func newReviewCandidates(
        rankedWords: [String], limit: Int, matching choiceCount: ClosedRange<Int>,
        cards: [String: StoredWordCard]
    ) throws -> [VocabularyReviewItem] {
        guard limit > 0 else { return [] }
        let history = try loadHistory()
        let candidates = rankedWords.filter { history.entries[$0] == nil && cards[$0]?.card.status == .learning }
        var results: [VocabularyReviewItem] = []
        for start in stride(from: 0, to: candidates.count, by: 32) {
            try Task.checkCancellation()
            let batch = candidates[start..<min(start + 32, candidates.count)]
            let meanings = PolishDictionary.meanings(forSpellings: Set(batch))
            for spelling in batch {
                guard let word = cards[spelling]?.card else { continue }
                let choices = newReviewCards(for: spelling, vocabulary: word, meanings: meanings[spelling] ?? [])
                if choiceCount.contains(choices.count), let first = choices.first {
                    results.append(VocabularyReviewItem(card: first, status: word.status))
                    if results.count == limit { return results }
                }
            }
        }
        return results
    }

    private func introducedReviews(in history: VocabularyReviewHistory, cutoff: StudyDayEnd, on date: Date) -> Int {
        let day = cutoff.studyDate(containing: date, calendar: calendar)
        return history.entries.values.filter { entry in
            entry.events.first.map { cutoff.studyDate(containing: $0.date, calendar: calendar) == day } ?? false
        }.count
    }

    private static func reviewSentence(in book: Book, spelling: String) throws -> String? {
        for chapter in book.chapters {
            try Task.checkCancellation()
            for sentence in chapter.sentences where sentence.range(of: spelling, options: .caseInsensitive) != nil {
                if WordForms.ranges(in: sentence).contains(where: { WordForms.key(for: String(sentence[$0])) == spelling }) {
                    return sentence
                }
            }
        }
        return nil
    }
}
