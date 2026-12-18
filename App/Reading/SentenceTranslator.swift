import JlangReader
import SwiftUI
@preconcurrency import Translation

enum TranslationPanel: Equatable {
    case hidden
    case working
    case result(String)
    case failed(String)

    var message: String? {
        switch self {
        case .hidden: nil
        case .working: "Translating…"
        case .result(let text), .failed(let text): text
        }
    }

    var buttonTitle: String {
        switch self {
        case .hidden: "Translate"
        case .working: "Translating…"
        case .result: "Hide"
        case .failed: "Retry"
        }
    }
}

struct PreparedTranslation {
    let source: String
    let text: String
    let aligned: [Int: String]
}

@available(iOS 18.0, *)
struct SentenceTranslator<Content: View>: View {
    @Environment(LibraryModel.self) private var library
    let sentence: String
    let next: String?
    @Binding var prefetched: PreparedTranslation?
    let vocabulary: [String: ReadingVocabulary]
    @ViewBuilder let content: (TranslationPanel, [Int: String], @escaping () -> Void) -> Content

    @State private var origin: UUID?
    @State private var panel = TranslationPanel.hidden
    @State private var cached: PreparedTranslation?
    @State private var configuration: TranslationSession.Configuration?

    private let source = Locale.Language(identifier: "pl")
    private let target = Locale.Language(identifier: "en")

    private struct Availability: Equatable {
        let visit: UUID?
        let cached: Bool
    }

    var body: some View {
        let preview = cached.map {
            SentenceAlignment.supplement($0.aligned, sentence: sentence, translation: $0.text, vocabulary: vocabulary)
        } ?? [:]
        content(panel, preview, toggle)
            .onChange(of: Availability(visit: library.telemetry.reading, cached: cached != nil), initial: true) { _, value in
                guard let visit = value.visit else { return }
                #if targetEnvironment(simulator)
                let state = "simulatorUnavailable"
                #else
                let state = value.cached ? "cached" : "uncached"
                #endif
                library.telemetry.recorder.record(.translationOption(state: state), visit: visit)
            }
            .onChange(of: panel) { _, new in
                let state: String
                switch new {
                case .hidden: state = "hidden"
                case .working: state = "loading"
                case .result: state = "visible"
                case .failed: state = "failed"
                }
                library.telemetry.recorder.record(.translation(state: state), visit: origin)
            }
            .onDisappear {
                if panel == .working {
                    library.telemetry.recorder.record(.translation(state: "cancelled"), visit: origin)
                }
            }
            .task(id: panel) {
                #if !targetEnvironment(simulator)
                guard #available(iOS 26.4, *), panel == .hidden, cached == nil else { return }
                // Installed-only sessions cannot prompt for language downloads while reading.
                let session = TranslationSession(installedSource: source, target: target)
                if let prefetched, prefetched.source == sentence {
                    cached = prefetched
                } else {
                    guard let result = try? await translateAligned(sentence, using: session), !Task.isCancelled else { return }
                    cached = result
                }
                // Keep only the next result. Never apply a late response to a different sentence.
                if let next, !Task.isCancelled,
                   let result = try? await translateAligned(next, using: session), !Task.isCancelled {
                    prefetched = result
                }
                #endif
            }
            .translationTask(configuration) { session in
                guard panel == .working else { return }
                do {
                    let result: PreparedTranslation
                    if #available(iOS 26.4, *) {
                        result = try await translateAligned(sentence, using: session)
                    } else {
                        let text = try await session.translate(sentence).targetText
                        result = PreparedTranslation(source: sentence, text: text, aligned: [:])
                    }
                    guard !Task.isCancelled else { return }
                    cached = result
                    panel = .result(result.text)
                } catch {
                    guard !Task.isCancelled else { return }
                    switch error {
                    case TranslationError.unsupportedSourceLanguage, TranslationError.unsupportedTargetLanguage,
                         TranslationError.unsupportedLanguagePairing:
                        library.telemetry.recorder.record(.translationOption(state: "unsupported"), visit: origin)
                        panel = .failed("Polish–English translation is unavailable on this device.")
                    default:
                        panel = .failed("Translation couldn’t finish. Try again to download any missing languages.")
                    }
                }
            }
    }

    @available(iOS 26.4, *)
    private func translateAligned(_ sentence: String, using session: TranslationSession) async throws -> PreparedTranslation {
        let alignment = SentenceAlignment(sentence)
        let response = try await session.translate(alignment.source)
        try Task.checkCancellation()
        let aligned = response.attributedTargetText.map(alignment.glosses) ?? [:]
        return PreparedTranslation(source: sentence, text: response.targetText, aligned: aligned)
    }

    private func toggle() {
        switch panel {
        case .result:
            panel = .hidden
        case .working:
            return
        case .hidden, .failed:
            origin = library.telemetry.reading
            library.telemetry.log(.translation(state: cached == nil ? "requested" : "cached"))
            if let cached {
                panel = .result(cached.text)
                return
            }
            #if targetEnvironment(simulator)
            panel = .failed("Sentence translation needs a physical iPhone.")
            #else
            panel = .working
            if configuration == nil {
                configuration = .init(source: source, target: target)
            } else {
                configuration?.invalidate()
            }
            #endif
        }
    }
}
