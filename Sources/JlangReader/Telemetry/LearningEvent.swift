import Foundation
import CryptoKit

public struct TokenExposure: Codable, Sendable {
    public let key: String
    public let status: WordCard.Status
    public let encounters: Int?
    public let reviews: Int
    public internal(set) var grammarV1: [String]? = nil
    public internal(set) var morphologyV1: [String]? = nil
    public internal(set) var families: [String]? = nil
    public internal(set) var frequencyBand: Int? = nil
    public internal(set) var wasLearning: Bool? = nil
    public internal(set) var review: ReviewSnapshot? = nil
}

public struct ReviewSnapshot: Codable, Sendable {
    public let state: Int
    public let stability: Double
    public let difficulty: Double
    public let lapses: Int
    public let lastReview: Date?
    public let lastGrade: VocabularyReviewGrade?
    public let due: Date

    init(_ entry: VocabularyReviewHistory.Entry) {
        state = entry.state.state.rawValue
        stability = entry.state.stability
        difficulty = entry.state.difficulty
        lapses = entry.state.lapses
        lastReview = entry.state.lastReview ?? entry.events.last?.date
        lastGrade = entry.events.last?.grade
        due = entry.state.due
    }
}

public struct SentenceFeatures: Codable, Sendable {
    public let tokens: Int
    public let paragraphStart: Bool
    public let question: Bool
    public let dialogueDash: Bool
    public let commas: Int
    public let negations: [Int]
    public let capitals: [Int]

    public init(_ sentence: String, paragraphStart: Bool) {
        let words = WordForms.ranges(in: sentence)
        tokens = words.count
        self.paragraphStart = paragraphStart
        question = sentence.contains("?")
        dialogueDash = sentence.first(where: { !$0.isWhitespace }).map { "—–-".contains($0) } ?? false
        commas = sentence.filter { $0 == "," }.count
        negations = words.indices.filter { sentence[words[$0]].lowercased() == "nie" }
        capitals = words.indices.filter { sentence[words[$0]].first?.isUppercase == true }
    }
}

public enum LearningAction: Codable, Sendable {
    case collection(enabled: Bool)
    case loss(count: Int)
    case structureV1(sentences: [SentenceFeatures])
    case navigation(intent: String, chapter: Int, sentence: Int)
    case audioPosition(id: UUID, token: Int?, seconds: Double?, duration: Double?, trigger: String)
    case helpOptions(start: Int, ready: Bool, indices: [Int], sources: [String], highlights: Bool)
    case translationOption(state: String)
    case renderedGloss(start: Int, indices: [Int], sources: [String])
    case scene(active: Bool)
    case context(visible: Bool)
    case study(seconds: Double)
    case idle(seconds: Double)
    case settings(cutoff: Int, goal: Int, newLimit: Int, provider: String, speed: String, mode: String)
    case presentation(book: String, chapter: Int, start: Int, end: Int, mode: String, hidden: Bool, revision: String)
    case familiarity(tokens: [TokenExposure]?)
    case departure(reason: String)
    case navigationFailed
    case reveal
    case hold(active: Bool)
    case gloss(indices: [Int])
    case translation(state: String)
    case lookup(id: UUID, key: String, index: Int?, sentence: Int?)
    case dismissLookup(id: UUID)
    case dictionary(expanded: Bool)
    case vocabulary(key: String, previous: WordCard.Status?, current: WordCard.Status, surface: String, meaningChanged: Bool)
    case imported(added: Int, updated: Int)
    case playback(id: UUID, target: String, automatic: Bool, provider: String, voice: String?, speed: String)
    case audio(id: UUID, state: String)
    case listeningPractice(book: String, chapter: Int, start: Int, end: Int, confirmed: Bool?)
    case practiceQuestion(state: String, key: String?)
    case practiceAnswer(choice: Int?, correct: Int, plays: Int, transcript: Bool)
    case practiceFlagged
    case practiceEnded(reason: String)
    case prompt(key: String, due: Bool)
    case reviewHelp(kind: String)
    case answerShown
    case graded(id: UUID, grade: VocabularyReviewGrade)
    case reviewEnded(reason: String)
}

public struct LearningEvent: Codable, Sendable {
    public let version: Int
    public let id: UUID
    public let session: UUID
    public let sequence: Int
    public let date: Date
    public let offsetMinutes: Int
    public let studyDay: Int
    public let elapsed: Double
    public let build: String
    public let visit: UUID?
    public let action: LearningAction

    public init(session: UUID, sequence: Int, date: Date, elapsed: Double, build: String,
                cutoff: StudyDayEnd, calendar: Calendar = .autoupdatingCurrent,
                visit: UUID?, action: LearningAction) {
        version = 1
        id = UUID()
        self.session = session
        self.sequence = sequence
        self.date = date
        self.elapsed = elapsed
        self.build = build
        self.visit = visit
        self.action = action
        offsetMinutes = calendar.timeZone.secondsFromGMT(for: date) / 60
        let day = calendar.dateComponents([.year, .month, .day], from: cutoff.studyDate(containing: date, calendar: calendar))
        studyDay = (day.year ?? 0) * 10000 + (day.month ?? 0) * 100 + (day.day ?? 0)
    }

    public static func key(_ value: String, salt: UUID) -> String {
        let key = SymmetricKey(data: Data(salt.uuidString.utf8))
        return Data(HMAC<SHA256>.authenticationCode(for: Data(value.utf8), using: key).prefix(16)).base64EncodedString()
    }
}
