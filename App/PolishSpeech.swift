import AVFoundation
import SwiftUI

enum ChapterAudioState {
    case idle, playing, paused

    var title: String {
        switch self {
        case .idle: "Play from here"
        case .playing: "Pause chapter audio"
        case .paused: "Resume chapter audio"
        }
    }

    var icon: String { self == .playing ? "pause.fill" : "play.fill" }
}

enum SpeechSpeed: String, CaseIterable {
    case verySlow = "Very slow"
    case slow = "Slow"
    case normal = "Normal"
    case fast = "Fast"
    case veryFast = "Very fast"

    var rate: Float {
        let multiplier: Float
        switch self {
        case .verySlow: multiplier = 0.65
        case .slow: multiplier = 0.82
        case .normal: multiplier = 1
        case .fast: multiplier = 1.17
        case .veryFast: multiplier = 1.33
        }
        return min(AVSpeechUtteranceMaximumSpeechRate,
                   max(AVSpeechUtteranceMinimumSpeechRate, AVSpeechUtteranceDefaultSpeechRate * multiplier))
    }
}

@MainActor
@Observable
final class PolishSpeech: NSObject, AVSpeechSynthesizerDelegate {
    enum Target: Equatable {
        case sentence
        case readingChapter
        case word(UUID)
        case reviewWord
        case reviewSentence
        case preview
    }

    static let voiceKey = "polishSpeechVoice"
    static let speedKey = "polishSpeechSpeed"

    private(set) var voices: [AVSpeechSynthesisVoice] = []
    private(set) var playing: Target?

    @ObservationIgnored private var utteranceID: ObjectIdentifier?
    @ObservationIgnored private var completion: ((Bool) -> Void)?
    @ObservationIgnored private lazy var synthesizer: AVSpeechSynthesizer = {
        let synthesizer = AVSpeechSynthesizer()
        synthesizer.delegate = self
        synthesizer.usesApplicationAudioSession = false
        return synthesizer
    }()

    func refreshVoices() {
        var polish = AVSpeechSynthesisVoice.speechVoices().filter {
            $0.language == "pl" || $0.language.hasPrefix("pl-")
        }
        if polish.isEmpty, let fallback = AVSpeechSynthesisVoice(language: "pl-PL") {
            polish = [fallback]
        }
        voices = polish.sorted {
            if $0.quality != $1.quality { return $0.quality.rawValue > $1.quality.rawValue }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    static func label(for voice: AVSpeechSynthesisVoice) -> String {
        let quality: String
        switch voice.quality {
        case .premium: quality = "Premium"
        case .enhanced: quality = "Enhanced"
        default: quality = "Standard"
        }
        return voice.name.localizedCaseInsensitiveContains(quality) ? voice.name : "\(voice.name) · \(quality)"
    }

    func toggle(_ target: Target, text: String) -> Bool {
        if playing == target {
            stop()
            return true
        }
        return play(target, text: text)
    }

    func play(_ target: Target, text: String, completion: ((Bool) -> Void)? = nil) -> Bool {
        stop()
        if voices.isEmpty { refreshVoices() }

        let defaults = UserDefaults.standard
        let identifier = defaults.string(forKey: Self.voiceKey)
        guard let voice = voices.first(where: { $0.identifier == identifier }) ?? voices.first else {
            return false
        }
        let speed = defaults.string(forKey: Self.speedKey).flatMap(SpeechSpeed.init(rawValue:)) ?? .normal
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = voice
        utterance.rate = speed.rate
        utteranceID = ObjectIdentifier(utterance)
        self.completion = completion
        playing = target
        synthesizer.speak(utterance)
        return true
    }

    func pause(_ target: Target) -> Bool {
        playing == target && synthesizer.pauseSpeaking(at: .immediate)
    }

    func resume(_ target: Target) -> Bool {
        playing == target && synthesizer.continueSpeaking()
    }

    func stop(_ target: Target? = nil, reportsCancellation: Bool = true) {
        guard let playing, target == nil || playing == target else { return }
        let callback = clearPlayback()
        synthesizer.stopSpeaking(at: .immediate)
        if reportsCancellation { callback?(false) }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        endPlayback(ObjectIdentifier(utterance), finished: true)
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        endPlayback(ObjectIdentifier(utterance), finished: false)
    }

    private func clearPlayback() -> ((Bool) -> Void)? {
        let callback = completion
        completion = nil
        playing = nil
        utteranceID = nil
        return callback
    }

    private nonisolated func endPlayback(_ id: ObjectIdentifier, finished: Bool) {
        Task { @MainActor [weak self] in
            guard let self, utteranceID == id else { return }
            clearPlayback()?(finished)
        }
    }
}

struct SpeechPlaybackButton: View {
    let speech: PolishSpeech
    let target: PolishSpeech.Target
    let text: String
    let title: String
    var showsTitle = false
    var onInteraction: (() -> Void)?
    @State private var showsMissingVoice = false

    var body: some View {
        let playing = speech.playing == target
        Button {
            onInteraction?()
            showsMissingVoice = !speech.toggle(target, text: text)
        } label: {
            let label = Label(playing ? "Stop speech" : title, systemImage: playing ? "stop.fill" : "speaker.wave.2")
            if showsTitle {
                label
            } else {
                label.labelStyle(.iconOnly)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
        }
        .alert("Polish voice unavailable", isPresented: $showsMissingVoice) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Download a Polish voice in iPhone Settings under Accessibility → Read & Speak → Voices, then try again.")
        }
        .onDisappear { speech.stop(target) }
    }
}
