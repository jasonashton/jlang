import AVFoundation
import JlangReader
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

    var multiplier: Float {
        switch self {
        case .verySlow: 0.65
        case .slow: 0.82
        case .normal: 1
        case .fast: 1.17
        case .veryFast: 1.33
        }
    }

    var rate: Float {
        min(AVSpeechUtteranceMaximumSpeechRate,
            max(AVSpeechUtteranceMinimumSpeechRate, AVSpeechUtteranceDefaultSpeechRate * multiplier))
    }
}

enum PolishVoiceProvider: String, CaseIterable {
    case apple = "Apple"
    case elevenLabs = "ElevenLabs"
}

@MainActor
@Observable
final class PolishSpeech: NSObject, AVSpeechSynthesizerDelegate {
    enum Target: Equatable {
        case sentence
        case listeningSentence(ReaderMode, ReadingPosition)
        case readingChapter
        case word(UUID)
        case reviewWord
        case reviewSentence
        case preview
        case applePreview
        case elevenLabsPreview
    }

    static let voiceKey = "polishSpeechVoice"
    static let speedKey = "polishSpeechSpeed"
    static let providerKey = "polishVoiceProvider"

    private(set) var voices: [AVSpeechSynthesisVoice] = []
    private(set) var playing: Target?
    private(set) var isLoading = false
    private var failure: (target: Target, message: String)?

    @ObservationIgnored private let elevenLabs = ElevenLabsPlayback()
    @ObservationIgnored private var usesElevenLabs = false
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

    func toggle(_ target: Target, text: String) {
        if playing == target {
            stop(target)
        } else {
            play(target, text: text)
        }
    }

    func play(_ target: Target, text: String, completion: ((Bool) -> Void)? = nil) {
        stop()
        failure = nil
        let defaults = UserDefaults.standard
        let speed = defaults.string(forKey: Self.speedKey).flatMap(SpeechSpeed.init(rawValue:)) ?? .normal
        let provider = defaults.string(forKey: Self.providerKey).flatMap(PolishVoiceProvider.init(rawValue:)) ?? .apple
        if target == .elevenLabsPreview || (target != .applePreview && provider == .elevenLabs) {
            usesElevenLabs = true
            playing = target
            isLoading = true
            self.completion = completion
            elevenLabs.play(text: text, speed: speed, onReady: { [weak self] in self?.isLoading = false }) { [weak self] result in
                guard let self else { return }
                let callback = clearPlayback()
                switch result {
                case .success:
                    callback?(true)
                case .failure(let error):
                    failure = (target, error.localizedDescription)
                    callback?(false)
                }
            }
            return
        }

        if voices.isEmpty { refreshVoices() }
        let identifier = defaults.string(forKey: Self.voiceKey)
        guard let voice = voices.first(where: { $0.identifier == identifier }) ?? voices.first else {
            failure = (target, "Download a Polish voice in iPhone Settings under Accessibility → Read & Speak → Voices.")
            completion?(false)
            return
        }
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = voice
        utterance.rate = speed.rate
        utteranceID = ObjectIdentifier(utterance)
        self.completion = completion
        playing = target
        synthesizer.speak(utterance)
    }

    func pause(_ target: Target) -> Bool {
        guard playing == target else { return false }
        if usesElevenLabs {
            elevenLabs.pause()
            return true
        }
        return synthesizer.pauseSpeaking(at: .immediate)
    }

    func resume(_ target: Target) -> Bool {
        guard playing == target else { return false }
        if usesElevenLabs {
            elevenLabs.resume()
            return true
        }
        return synthesizer.continueSpeaking()
    }

    func stop(_ target: Target? = nil, reportsCancellation: Bool = true) {
        guard let playing, target == nil || playing == target else { return }
        let wasElevenLabs = usesElevenLabs
        let callback = clearPlayback()
        if wasElevenLabs {
            elevenLabs.stop()
        } else {
            synthesizer.stopSpeaking(at: .immediate)
        }
        if reportsCancellation { callback?(false) }
    }

    func resetElevenLabsAudio() {
        if usesElevenLabs { stop() }
        elevenLabs.clearCache()
    }

    func errorMessage(for target: Target) -> String? {
        failure?.target == target ? failure?.message : nil
    }

    func dismissError(for target: Target) {
        if failure?.target == target { failure = nil }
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
        usesElevenLabs = false
        isLoading = false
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

    var body: some View {
        let playing = speech.playing == target
        let loading = playing && speech.isLoading
        Button {
            onInteraction?()
            speech.toggle(target, text: text)
        } label: {
            let label = Label(loading ? "Cancel voice request" : playing ? "Stop speech" : title,
                              systemImage: loading ? "ellipsis" : playing ? "stop.fill" : "speaker.wave.2")
            if showsTitle {
                label
            } else {
                label.labelStyle(.iconOnly)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
        }
        .modifier(SpeechPlaybackAlert(speech: speech, target: target))
        .onDisappear {
            speech.stop(target)
            speech.dismissError(for: target)
        }
    }
}

struct SpeechPlaybackAlert: ViewModifier {
    let speech: PolishSpeech
    let target: PolishSpeech.Target

    func body(content: Content) -> some View {
        content.alert("Polish audio", isPresented: Binding(
            get: { speech.errorMessage(for: target) != nil },
            set: { if !$0 { speech.dismissError(for: target) } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(speech.errorMessage(for: target) ?? "")
        }
    }
}
