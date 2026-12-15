import Foundation
import FSRS

public enum VocabularyReviewGrade: String, Codable, Sendable {
    case forgot, recalled

    var rating: Rating { self == .forgot ? .again : .good }
}

public struct VocabularyReviewCard: Equatable, Sendable {
    public let spelling: String
    public let meaning: String
    public let headword: String?
    public let due: Date?
    let lastEventID: UUID?
}

public struct VocabularyReviewItem: Identifiable, Sendable {
    public let card: VocabularyReviewCard
    public let status: WordCard.Status
    public var id: String { card.spelling }
}

public struct VocabularyReviewProgress: Equatable, Sendable {
    public let reviewed: Int
    public let recalled: Int

    public var recallRate: Double? {
        reviewed == 0 ? nil : Double(recalled) / Double(reviewed)
    }
}

public struct VocabularyReviewDetails: Sendable {
    public let headword: String?
    public let partOfSpeech: String?
    public let inflections: [String]
    public let example: VocabularySource?
}

struct VocabularyReviewHistory: Codable {
    struct Event: Codable {
        let id: UUID
        let date: Date
        let grade: VocabularyReviewGrade
        let due: Date
    }

    struct Entry: Codable {
        let meaning: String
        let headword: String?
        var state: Card
        var events: [Event] = []

        func card(for spelling: String) -> VocabularyReviewCard {
            VocabularyReviewCard(spelling: spelling, meaning: meaning, headword: headword,
                                 due: state.due, lastEventID: events.last?.id)
        }
    }

    let schedulerVersion = "swift-fsrs 6.0.0 / FSRS-6"
    let parameters: FSRSParameters
    var entries: [String: Entry] = [:]

    enum CodingKeys: String, CodingKey {
        case schedulerVersion, parameters, entries
    }

    init() {
        parameters = FSRSParameters(requestRetention: 0.9, w: FSRSDefaults.defaultWv6, enableFuzz: false,
                                    enableShortTerm: true, learningSteps: ["1m", "10m"], relearningSteps: ["10m"])
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        guard try values.decode(String.self, forKey: .schedulerVersion) == schedulerVersion else {
            throw CocoaError(.fileReadUnknown)
        }
        parameters = try values.decode(FSRSParameters.self, forKey: .parameters)
        entries = try values.decode([String: Entry].self, forKey: .entries)
    }
}

enum VocabularyReviewError: LocalizedError {
    case cardChanged, notDue, dailyLimitReached

    var errorDescription: String? {
        switch self {
        case .cardChanged: "This review card changed. Reopen it to continue."
        case .notDue: "This word is scheduled for a later review."
        case .dailyLimitReached: "You’ve reached today’s new-card limit."
        }
    }
}
