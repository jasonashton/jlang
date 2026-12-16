import Foundation
import FSRS

/// Learner's self-reported recall outcome for a vocabulary review prompt.
public enum VocabularyReviewGrade: String, Codable, Sendable {
    case forgot, recalled

    var rating: Rating { self == .forgot ? .again : .good }
}

/// A reviewable Polish word form and its currently scheduled state.
public struct VocabularyReviewCard: Equatable, Hashable, Sendable {
    public let spelling: String
    public let meaning: String
    public let headword: String?
    public let due: Date?
    let lastEventID: UUID?
}

/// An enrolled or candidate review card paired with its vocabulary status.
public struct VocabularyReviewItem: Identifiable, Sendable {
    public let card: VocabularyReviewCard
    public let status: WordCard.Status
    public var id: String { card.spelling }
}

/// Summary of graded review answers recorded during the current study day.
public struct VocabularyReviewProgress: Equatable, Sendable {
    public let reviewed: Int
    public let recalled: Int

    public var recallRate: Double? {
        reviewed == 0 ? nil : Double(recalled) / Double(reviewed)
    }
}

/// Supporting grammar and example sentence shown alongside a review card.
public struct VocabularyReviewDetails: Sendable {
    public let headword: String?
    public let partOfSpeech: String?
    public let inflections: [String]
    public let example: VocabularySource?
}

/// Persisted FSRS-6 review schedules and replayable event history.
struct VocabularyReviewHistory: Codable, Sendable {
    static let currentSchemaVersion = 2
    static let defaultSchedulerVersion = "swift-fsrs 6.0.0 / FSRS-6"

    struct Event: Codable, Equatable, Sendable {
        let id: UUID
        let date: Date
        let grade: VocabularyReviewGrade
        let due: Date
        let previousState: CardState?
        let previousDue: Date?
        let elapsedDays: Double?
        let scheduledDays: Double?
        let resultingState: CardState?
        let promptVersion: Int?

        init(
            id: UUID, date: Date, grade: VocabularyReviewGrade, due: Date,
            previousState: CardState? = nil, previousDue: Date? = nil,
            elapsedDays: Double? = nil, scheduledDays: Double? = nil,
            resultingState: CardState? = nil, promptVersion: Int? = 1
        ) {
            self.id = id
            self.date = date
            self.grade = grade
            self.due = due
            self.previousState = previousState
            self.previousDue = previousDue
            self.elapsedDays = elapsedDays
            self.scheduledDays = scheduledDays
            self.resultingState = resultingState
            self.promptVersion = promptVersion
        }
    }

    struct Entry: Codable, Sendable {
        let meaning: String
        let headword: String?
        var state: Card
        var events: [Event] = []

        func card(for spelling: String) -> VocabularyReviewCard {
            VocabularyReviewCard(spelling: spelling, meaning: meaning, headword: headword,
                                 due: state.due, lastEventID: events.last?.id)
        }
    }

    var schemaVersion: Int
    let schedulerVersion: String
    let parameters: FSRSParameters
    var entries: [String: Entry] = [:]

    enum CodingKeys: String, CodingKey {
        case schemaVersion, schedulerVersion, parameters, entries
    }

    init() {
        schemaVersion = Self.currentSchemaVersion
        schedulerVersion = Self.defaultSchedulerVersion
        parameters = FSRSParameters(requestRetention: 0.9, w: FSRSDefaults.defaultWv6, enableFuzz: false,
                                    enableShortTerm: true, learningSteps: ["1m", "10m"], relearningSteps: ["10m"])
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let version = try values.decode(String.self, forKey: .schedulerVersion)
        guard version == Self.defaultSchedulerVersion else {
            throw VocabularyReviewError.unsupportedSchedulerVersion(version)
        }
        let decodedSchema = try values.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 1
        guard decodedSchema <= Self.currentSchemaVersion else {
            throw VocabularyReviewError.unsupportedSchedulerVersion("schema v\(decodedSchema)")
        }
        schemaVersion = decodedSchema
        schedulerVersion = version
        parameters = try values.decode(FSRSParameters.self, forKey: .parameters)
        entries = try values.decode([String: Entry].self, forKey: .entries)
    }

    /// Replays all recorded events for `entry` from an empty card using `parameters`.
    func replay(_ entry: Entry) throws -> Card? {
        guard let first = entry.events.first else { return nil }
        let scheduler = FSRS(parameters: parameters)
        var card = FSRSDefaults().createEmptyCard(now: first.date)
        for event in entry.events {
            card = try scheduler.next(card: card, now: event.date, grade: event.grade.rating).card
        }
        return card
    }
}

public enum VocabularyReviewError: LocalizedError, Equatable, Sendable {
    case cardChanged
    case notDue
    case dailyLimitReached
    case unsupportedSchedulerVersion(String)

    public var errorDescription: String? {
        switch self {
        case .cardChanged: "This review card changed. Reopen it to continue."
        case .notDue: "This word is scheduled for a later review."
        case .dailyLimitReached: "You’ve reached today’s new-card limit."
        case .unsupportedSchedulerVersion(let version): "Unsupported review scheduler format: \(version)."
        }
    }
}
