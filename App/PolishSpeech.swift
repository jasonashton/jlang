import AVFoundation
import SwiftUI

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
        let wasPlaying = playing == target
        stop()
        guard !wasPlaying else { return true }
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
        playing = target
        synthesizer.speak(utterance)
        return true
    }

    func stop(_ target: Target? = nil) {
        guard let playing, target == nil || playing == target else { return }
        self.playing = nil
        utteranceID = nil
        synthesizer.stopSpeaking(at: .immediate)
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        clearPlayback(ObjectIdentifier(utterance))
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        clearPlayback(ObjectIdentifier(utterance))
    }

    private nonisolated func clearPlayback(_ id: ObjectIdentifier) {
        Task { @MainActor [weak self] in
            guard let self, utteranceID == id else { return }
            playing = nil
            utteranceID = nil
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
