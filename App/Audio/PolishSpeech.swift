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
    let telemetry: LearningTelemetry

    init(telemetry: LearningTelemetry) {
        self.telemetry = telemetry
        super.init()
        telemetry.speech = self
    }

    enum Target: Equatable {
        case sentence
        case listeningSentence(ReaderMode, ReadingPosition)
        case readingChapter
        case word(UUID)
        case reviewWord
        case practice
        case reviewSentence
        case preview
        case applePreview
        case elevenLabsPreview
    }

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

    @ObservationIgnored private var trace: (id: UUID, visit: UUID?)?

    private func beginTrace(_ target: Target, automatic: Bool, provider: PolishVoiceProvider,
                            voice: String?, speed: SpeechSpeed) {
        let kind: String
        switch target {
        case .sentence: kind = "sentence"
        case .listeningSentence: kind = "listening"
        case .readingChapter: kind = "chapter"
        case .word: kind = "word"
        case .reviewWord: kind = "reviewWord"
        case .practice: kind = "practice"
        case .reviewSentence: kind = "reviewSentence"
        case .preview, .applePreview, .elevenLabsPreview: return
        }
        let id = UUID()
        trace = (id, telemetry.visit)
        telemetry.log(.playback(id: id, target: kind, automatic: automatic, provider: provider.rawValue,
                                voice: voice.map { LearningEvent.key($0, salt: telemetry.recorder.salt) },
                                speed: speed.rawValue))
    }

    @ObservationIgnored private var spokenRanges: [NSRange] = []
    @ObservationIgnored private var spokenIndex: Int?

    func samplePosition(_ trigger: String) {
        guard let trace, trace.visit != nil, trace.visit == telemetry.visit else { return }
        let position = usesElevenLabs ? elevenLabs.position : nil
        telemetry.recorder.record(.audioPosition(id: trace.id, token: spokenIndex, seconds: position?.seconds,
                                                  duration: position?.duration, trigger: trigger), visit: trace.visit)
    }

    private func audio(_ state: String) {
        guard let trace else { return }
        telemetry.recorder.record(.audio(id: trace.id, state: state), visit: trace.visit)
    }

    func play(_ target: Target, text: String, automatic: Bool = false, completion: ((Bool) -> Void)? = nil) {
        stop()
        failure = nil
        let defaults = UserDefaults.standard
        let speed = defaults.string(forKey: AppStorageKeys.polishSpeechSpeed).flatMap(SpeechSpeed.init(rawValue:)) ?? .normal
        let provider = defaults.string(forKey: AppStorageKeys.polishVoiceProvider).flatMap(PolishVoiceProvider.init(rawValue:)) ?? .apple
        if target == .elevenLabsPreview || (target != .applePreview && provider == .elevenLabs) {
            beginTrace(target, automatic: automatic, provider: .elevenLabs,
                       voice: defaults.string(forKey: AppStorageKeys.elevenLabsVoiceID), speed: speed)
            usesElevenLabs = true
            playing = target
            isLoading = true
            self.completion = completion
            elevenLabs.play(text: text, speed: speed, onReady: { [weak self] playing in
                self?.isLoading = false
                self?.audio(playing ? "started" : "readyPaused")
                self?.samplePosition("ready")
            }) { [weak self] result in
                guard let self else { return }
                switch result {
                case .success: audio("completed")
                case .failure: audio("failed")
                }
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
        let identifier = defaults.string(forKey: AppStorageKeys.polishSpeechVoice)
        let selected = voices.first(where: { $0.identifier == identifier }) ?? voices.first
        beginTrace(target, automatic: automatic, provider: .apple, voice: selected?.identifier, speed: speed)
        guard let voice = selected else {
            audio("missingVoice")
            trace = nil
            failure = (target, "Download a Polish voice in iPhone Settings under Accessibility → Read & Speak → Voices.")
            completion?(false)
            return
        }
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = voice
        utterance.rate = speed.rate
        if trace != nil, telemetry.recorder.enabled {
            spokenRanges = WordForms.ranges(in: text).map { NSRange($0, in: text) }
        }
        utteranceID = ObjectIdentifier(utterance)
        self.completion = completion
        playing = target
        synthesizer.speak(utterance)
    }

    func pause(_ target: Target) -> Bool {
        guard playing == target else { return false }
        if usesElevenLabs {
            elevenLabs.pause()
            audio("paused")
            return true
        }
        let paused = synthesizer.pauseSpeaking(at: .immediate)
        if paused { audio("paused") }
        return paused
    }

    func resume(_ target: Target) -> Bool {
        guard playing == target else { return false }
        if usesElevenLabs {
            elevenLabs.resume()
            audio("resumed")
            return true
        }
        let resumed = synthesizer.continueSpeaking()
        if resumed { audio("resumed") }
        return resumed
    }

    func stop(_ target: Target? = nil, reportsCancellation: Bool = true) {
        guard let playing, target == nil || playing == target else { return }
        samplePosition("stop")
        audio(reportsCancellation ? "stopped" : "interrupted")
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

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer,
                                      willSpeakRangeOfSpeechString range: NSRange,
                                      utterance: AVSpeechUtterance) {
        let id = ObjectIdentifier(utterance)
        Task { @MainActor [weak self] in
            guard let self, utteranceID == id else { return }
            spokenIndex = spokenRanges.firstIndex { NSIntersectionRange($0, range).length > 0 }
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didStart utterance: AVSpeechUtterance) {
        let id = ObjectIdentifier(utterance)
        Task { @MainActor [weak self] in
            guard let self, utteranceID == id else { return }
            audio("started")
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        endPlayback(ObjectIdentifier(utterance), finished: true)
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        endPlayback(ObjectIdentifier(utterance), finished: false)
    }

    private func clearPlayback() -> ((Bool) -> Void)? {
        trace = nil
        spokenIndex = nil
        spokenRanges = []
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
            audio(finished ? "completed" : "cancelled")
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
        content.errorAlert("Polish audio", message: Binding(
            get: { speech.errorMessage(for: target) },
            set: { if $0 == nil { speech.dismissError(for: target) } }
        ))
    }
}
