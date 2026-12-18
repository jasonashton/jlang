import Foundation
import Observation
import JlangReader

@Observable @MainActor
final class LearningTelemetry {
    let recorder: LearningRecorder

    init(directory: URL) {
        recorder = LearningRecorder(directory: directory, build: Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "dev")
    }
    private(set) var reading: UUID?
    var review: UUID?
    var practice: UUID?
    var visit: UUID? { practice ?? review ?? reading }
    private var location: Location?
    private struct Location: Equatable {
        let book: String
        let chapter: Int
        let range: Range<Int>
        let mode: ReaderMode
    }

    func key(_ word: String) -> String {
        LearningEvent.key(WordForms.key(for: word), salt: recorder.salt)
    }

    weak var speech: PolishSpeech?

    func log(_ action: LearningAction) {
        guard recorder.enabled, !recorder.clearing else { return }
        switch action {
        case .hold(true): speech?.samplePosition("hold")
        case .reveal: speech?.samplePosition("reveal")
        case .lookup: speech?.samplePosition("lookup")
        case .translation("requested"), .translation("cached"): speech?.samplePosition("translation")
        case .navigation: speech?.samplePosition("navigation")
        default: break
        }
        recorder.record(action, visit: visit)
    }

    func end(_ reason: String) {
        if let reading { recorder.record(.departure(reason: reason), visit: reading) }
        location = nil
        reading = nil
        recorder.commit()
    }

    func present(_ session: ReadingSession, store: LibraryStore, mode: ReaderMode, page: Range<Int>? = nil,
                 hidden: Bool? = nil) {
        guard recorder.enabled, !recorder.clearing else { return }
        let position = session.entry.position
        let chapter = session.book.chapters[position.chapter]
        let range: Range<Int>
        switch mode {
        case .page:
            guard let page, page.contains(position.sentence) else { return }
            range = page
        case .chapter: range = chapter.sentences.indices
        default: range = position.sentence..<(position.sentence + 1)
        }
        let next = Location(book: session.entry.id, chapter: position.chapter, range: range, mode: mode)
        guard location != next else { return }
        if location != nil { end("layout") }
        let id = UUID()
        reading = id
        location = next
        let salt = recorder.salt
        let sentences = chapter.sentences[range]
        let revision = mode == .chapter ? session.entry.id : LearningEvent.key(sentences.joined(separator: "\n"), salt: salt)
        log(.presentation(book: session.entry.id, chapter: position.chapter, start: range.lowerBound,
                          end: range.upperBound, mode: mode.rawValue, hidden: hidden ?? (mode == .listen), revision: revision))
        if mode == .chapter || mode == .page {
            log(.translationOption(state: "noControl"))
        } else if #unavailable(iOS 18.0) {
            log(.translationOption(state: "noControl"))
        }
        // A scrollable chapter is not evidence that every word was seen.
        guard mode != .chapter else { return }
        let paragraphs = Set(chapter.paragraphStarts)
        log(.structureV1(sentences: sentences.indices.map {
            SentenceFeatures(sentences[$0], paragraphStart: paragraphs.contains($0))
        }))
        Task {
            let tokens = try? await store.exposureSnapshot(Array(sentences), salt: salt)
            guard recorder.salt == salt else { return }
            recorder.record(.familiarity(tokens: tokens), visit: id)
        }
    }

    func settings(_ study: StudyModel) {
        recorder.cutoff = study.studyDayEnd
        let defaults = UserDefaults.standard
        recorder.record(.settings(cutoff: study.studyDayEnd.minutesAfterMidnight, goal: study.studyGoal.rawValue,
                                  newLimit: defaults.object(forKey: AppStorageKeys.dailyNewReviewLimit) as? Int ?? 5,
                                  provider: defaults.string(forKey: AppStorageKeys.polishVoiceProvider) ?? PolishVoiceProvider.apple.rawValue,
                                  speed: defaults.string(forKey: AppStorageKeys.polishSpeechSpeed) ?? SpeechSpeed.normal.rawValue,
                                  mode: defaults.string(forKey: AppStorageKeys.readingMode) ?? ReaderMode.sentence.rawValue))
    }
}
