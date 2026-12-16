import Foundation
import JlangReader

@Observable
@MainActor
final class ChapterAudioController {
    private struct Playback {
        let id = UUID()
        let chapter: Int
        var isPaused = false
    }

    private let speech: PolishSpeech
    private var playback: Playback?
    @ObservationIgnored var currentSession: (() -> ReadingSession?)?
    @ObservationIgnored var isBusy: (() -> Bool)?
    @ObservationIgnored var onAdvance: ((ReadingPosition) async -> Void)?

    var state: ChapterAudioState {
        guard let playback else { return .idle }
        return playback.isPaused ? .paused : .playing
    }

    init(speech: PolishSpeech) {
        self.speech = speech
    }

    func toggle() {
        guard isBusy?() != true, let session = currentSession?() else { return }
        switch state {
        case .idle:
            playback = Playback(chapter: session.entry.position.chapter)
            playCurrentSentence(session: session)
        case .playing:
            playback?.isPaused = true
            if !speech.pause(.readingChapter) {
                speech.stop(.readingChapter, reportsCancellation: false)
            }
        case .paused:
            playback?.isPaused = false
            if !speech.resume(.readingChapter) {
                playCurrentSentence(session: session)
            }
        }
    }

    func stop() {
        playback = nil
        speech.stop(.readingChapter)
    }

    func willMove(to position: ReadingPosition) {
        guard let playback else { return }
        if position.chapter == playback.chapter {
            speech.stop(.readingChapter, reportsCancellation: false)
        } else {
            stop()
        }
    }

    func didMove(to position: ReadingPosition) {
        guard let playback, !playback.isPaused else { return }
        if let session = currentSession?(), session.entry.position == position {
            playCurrentSentence(session: session, automatic: true)
        } else {
            stop()
        }
    }

    private func playCurrentSentence(session: ReadingSession, automatic: Bool = false) {
        guard let playback else { return }
        let position = session.entry.position
        let sentence = session.book.chapters[position.chapter].sentences[position.sentence]
        speech.stop(.readingChapter, reportsCancellation: false)
        speech.play(.readingChapter, text: sentence, automatic: automatic) { [weak self] finished in
            guard let self, self.playback?.id == playback.id else { return }
            if finished {
                Task { await self.advanceAfterListening(from: position, playbackID: playback.id) }
            } else {
                self.stop()
            }
        }
    }

    private func advanceAfterListening(from position: ReadingPosition, playbackID: UUID) async {
        guard let session = currentSession?(), session.entry.position == position, isBusy?() != true,
              speech.playing != .readingChapter,
              let playback, playback.id == playbackID, !playback.isPaused else { return }
        guard let next = session.book.position(after: position, withinChapter: true) else {
            stop()
            return
        }
        await onAdvance?(next)
    }
}
