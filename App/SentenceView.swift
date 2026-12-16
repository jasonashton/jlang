import JlangReader
import SwiftUI
import Translation

struct SelectedWordGloss: PreferenceKey, Equatable {
    let id: UUID
    let text: String

    static var defaultValue: SelectedWordGloss? { nil }

    static func reduce(value: inout SelectedWordGloss?, nextValue: () -> SelectedWordGloss?) {
        value = nextValue() ?? value
    }
}

struct PaginatedReadingView: View {
    let book: Book
    let speech: PolishSpeech
    let chapterAudioState: ChapterAudioState
    let toggleChapterListening: () -> Void
    let position: ReadingPosition
    let showsPage: Bool
    let listeningTarget: PolishSpeech.Target?
    let isSentenceHidden: Bool
    let isHolding: Bool
    let revealSentence: () -> Void
    let listeningTouchSurface: ReadingTouchSurface?
    let isBusy: Bool
    let isFinished: Bool
    let typography: ReaderTypography
    let highlightsUnknownWords: Bool
    let wordMarks: [String: WordMark]
    let glosses: [String: ReadingVocabulary]
    let selectedWord: ReaderWord?
    let move: (ReadingPosition, Range<Int>?) -> Void
    let finish: (Range<Int>) -> Void
    let openWord: (ReaderWord) -> Void
    let studyInteraction: () -> Void
    let prepare: (ArraySlice<String>) async -> Void

    @ScaledMetric(relativeTo: .footnote) private var pageFooterHeight = 44
    @ScaledMetric(relativeTo: .body) private var translationHeight = 96
    @State private var pagination: Pagination?
    @State private var prefetched: PreparedTranslation?

    private var chapter: Chapter { book.chapters[position.chapter] }

    var body: some View {
        if !showsPage, #available(iOS 18.0, *) {
            let next = book.position(after: position).map { book.chapters[$0.chapter].sentences[$0.sentence] }
            SentenceTranslator(
                sentence: chapter.sentences[position.sentence], next: next, prefetched: $prefetched, vocabulary: glosses
            ) { panel, aligned, toggle in
                reader(translation: panel, alignedGlosses: aligned, toggleTranslation: toggle)
                    .preference(key: SelectedWordGloss.self, value: selectedGloss(in: aligned))
            }
            .id(position)
        } else {
            reader(translation: .hidden, toggleTranslation: nil)
        }
    }

    private func selectedGloss(in aligned: [Int: String]) -> SelectedWordGloss? {
        guard let word = selectedWord, !aligned.isEmpty,
              word.sentence == chapter.sentences[position.sentence],
              let index = WordForms.ranges(in: word.sentence).firstIndex(where: {
                  NSRange($0, in: word.sentence) == word.range
              }), let text = aligned[index] else { return nil }
        return SelectedWordGloss(id: word.id, text: text)
    }

    private func reader(
        translation: TranslationPanel, alignedGlosses: [Int: String] = [:], toggleTranslation: (() -> Void)?
    ) -> some View {
        GeometryReader { geometry in
            let width = max(1, min(620, geometry.size.width - 48))
            let lastChapter = position.chapter + 1 == book.chapters.count
            let footerHeight = max(44, pageFooterHeight)
            let textHeight = max(1, geometry.size.height - footerHeight - 32)
            let metric = PageMetric(chapter: position.chapter, width: width, height: textHeight, typography: typography)
            let pages = pagination?.metric == metric ? pagination?.ranges : nil
            let pageIndex = pages?.firstIndex { $0.contains(position.sentence) }
            let page = pageIndex.flatMap { pages?[$0] }
            let range = page ?? position.sentence..<(position.sentence + 1)

            VStack(spacing: 0) {
                GeometryReader { bodyGeometry in
                    ScrollView {
                        let source = TappableReadingText(
                            sentences: chapter.sentences[range],
                            startingParagraphs: Set(chapter.paragraphStarts),
                            typography: typography,
                            highlightsUnknownWords: highlightsUnknownWords,
                            wordMarks: wordMarks,
                            glosses: glosses,
                            alignedGlosses: alignedGlosses,
                            selectedWord: selectedWord,
                            openWord: openWord
                        )
                        .blur(radius: isSentenceHidden && !isHolding ? max(12, typography.size * 0.35) : 0)
                        .accessibilityHidden(isSentenceHidden)
                        .allowsHitTesting(!isSentenceHidden)
                        .accessibilityIdentifier(showsPage ? "currentPage" : "currentSentence")
                        let viewportHeight = max(0, bodyGeometry.size.height - 32)
                        Group {
                            if showsPage {
                                source.frame(minHeight: viewportHeight, alignment: .top)
                            } else {
                                SentenceTextLayout(
                                    viewportHeight: viewportHeight,
                                    reservedTranslationHeight: toggleTranslation != nil || listeningTarget != nil ? translationHeight : 0
                                ) {
                                    source
                                    if isSentenceHidden {
                                        Text("Tap to reveal · Hold to translate")
                                            .font(.footnote)
                                            .foregroundStyle(Paper.secondary)
                                            .accessibilityLabel("Reveal sentence")
                                            .accessibilityHint("Touch and hold to preview translations")
                                            .accessibilityAddTraits(.isButton)
                                            .accessibilityAction { revealSentence() }
                                            .accessibilityIdentifier("revealSentence")
                                    } else if toggleTranslation != nil {
                                        translationSlot(translation)
                                    }
                                }
                            }
                        }
                        .frame(width: width)
                        .padding(.vertical, 16)
                        .frame(maxWidth: .infinity)
                    }
                    .id(range.lowerBound)
                    .scrollBounceBehavior(.basedOnSize)
                }
                .background { listeningTouchSurface.allowsHitTesting(false) }

                let canFinish = lastChapter && !isFinished && range.upperBound == chapter.sentences.count
                    && (!showsPage || page != nil)
                let canTurn = !isBusy && (!showsPage || pageIndex != nil)
                HStack(spacing: 4) {
                    Button {
                        turn(forward: false, range: range, pages: pages, pageIndex: pageIndex)
                    } label: {
                        turnIcon(forward: false)
                    }
                    .disabled(!canTurn || (position.chapter == 0 && range.lowerBound == 0))

                    progressLabel(pageIndex: pageIndex, pages: pages)
                        .font(.footnote.monospacedDigit())
                        .foregroundStyle(Paper.secondary)
                        .frame(maxWidth: .infinity, alignment: showsPage ? .center : .leading)
                        .accessibilityIdentifier(showsPage ? "pagePosition" : "sentencePosition")
                        .accessibilityAdjustableAction { direction in
                            switch direction {
                            case .increment: turn(forward: true, range: range, pages: pages, pageIndex: pageIndex)
                            case .decrement: turn(forward: false, range: range, pages: pages, pageIndex: pageIndex)
                            @unknown default: break
                            }
                        }

                    if !showsPage && listeningTarget == nil {
                        Button {
                            studyInteraction()
                            toggleChapterListening()
                        } label: {
                            let loading = speech.playing == .readingChapter && speech.isLoading
                                && chapterAudioState == .playing
                            Label(chapterAudioState.title, systemImage: loading ? "ellipsis" : chapterAudioState.icon)
                                .labelStyle(.iconOnly)
                                .frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                        }
                        .disabled(isBusy)
                        .accessibilityIdentifier("chapterListening")
                        .modifier(SpeechPlaybackAlert(speech: speech, target: .readingChapter))

                        SpeechPlaybackButton(
                            speech: speech,
                            target: .sentence,
                            text: chapter.sentences[position.sentence],
                            title: "Speak sentence",
                            onInteraction: studyInteraction
                        )
                        .accessibilityIdentifier("speakSentence")
                    }
                    if let listeningTarget {
                        SpeechPlaybackButton(
                            speech: speech,
                            target: listeningTarget,
                            text: chapter.sentences[position.sentence],
                            title: "Replay sentence",
                            onInteraction: studyInteraction
                        )
                        .accessibilityIdentifier("replayListeningSentence")
                    }

                    if let toggleTranslation {
                        Button {
                            studyInteraction()
                            toggleTranslation()
                        } label: {
                            footerLabel(translation.buttonTitle, systemImage: "translate")
                        }
                        .disabled(translation == .working || isSentenceHidden)
                        .accessibilityIdentifier("translateSentence")
                    }

                    Button {
                        turn(forward: true, range: range, pages: pages, pageIndex: pageIndex)
                    } label: {
                        if canFinish {
                            footerLabel("Finish book", systemImage: "checkmark")
                        } else {
                            turnIcon(forward: true)
                        }
                    }
                    .disabled(!canTurn || (lastChapter && isFinished && range.upperBound == chapter.sentences.count))
                }
                .buttonStyle(.plain)
                .foregroundStyle(Paper.accent)
                .frame(minHeight: footerHeight)
                .padding(.horizontal, 12)
                .background(Paper.surface)
            }
            .contentShape(Rectangle())
            .simultaneousGesture(DragGesture(minimumDistance: 24).onEnded { gesture in
                let width = gesture.translation.width
                let height = gesture.translation.height
                guard abs(width) > max(42, abs(height) * 1.3) else { return }
                turn(forward: width < 0, range: range, pages: pages, pageIndex: pageIndex)
            })
            .task(id: metric) {
                guard showsPage else { return }
                pagination = Pagination(metric: metric, ranges: paginate(metric: metric))
            }
            .task(id: chapter.sentences[prefetchRange(for: range, pages: pages, pageIndex: pageIndex)]) {
                await prepare(chapter.sentences[prefetchRange(for: range, pages: pages, pageIndex: pageIndex)])
            }
        }
    }

    private func turnIcon(forward: Bool) -> some View {
        let title = showsPage
            ? (forward ? "Next page" : "Previous page")
            : (forward ? "Next sentence" : "Previous sentence")
        return Label(title, systemImage: forward ? "chevron.right" : "chevron.left")
            .labelStyle(.iconOnly)
            .font(.body.weight(.medium))
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
    }

    private func footerLabel(_ title: String, systemImage: String) -> some View {
        ViewThatFits(in: .horizontal) {
            Text(title).fixedSize()
            Image(systemName: systemImage)
        }
        .font(.subheadline.weight(.semibold))
        .frame(minWidth: 44, minHeight: 44)
        .contentShape(Rectangle())
        .accessibilityLabel(title)
    }

    private func translationSlot(_ panel: TranslationPanel) -> some View {
        Text(panel.message ?? "")
            .font(.system(.body, design: .serif))
            .foregroundStyle(Paper.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("sentenceTranslation")
            .accessibilityHidden(panel == .hidden)
    }

    private func prefetchRange(
        for range: Range<Int>, pages: [Range<Int>]?, pageIndex: Int?
    ) -> Range<Int> {
        if let pages, let pageIndex {
            return pages[max(0, pageIndex - 1)].lowerBound..<pages[min(pageIndex + 1, pages.count - 1)].upperBound
        }
        return max(0, range.lowerBound - 1)..<min(chapter.sentences.count, range.upperBound + 3)
    }

    @ViewBuilder
    private func progressLabel(pageIndex: Int?, pages: [Range<Int>]?) -> some View {
        if showsPage && pageIndex == nil {
            Text("Page")
        } else {
            let current = (pageIndex ?? position.sentence) + 1
            let total = pages?.count ?? chapter.sentences.count
            let label = showsPage ? "Page \(current) of \(total)" : "Sentence \(current) of \(total)"
            ViewThatFits(in: .horizontal) {
                Text(label).fixedSize()
                Text("\(current) / \(total)")
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(label)
        }
    }

    private func turn(forward: Bool, range: Range<Int>, pages: [Range<Int>]?, pageIndex: Int?) {
        guard !isBusy, !showsPage || pageIndex != nil else { return }
        let target: ReadingPosition?
        if forward {
            let last = ReadingPosition(chapter: position.chapter, sentence: range.upperBound - 1)
            target = book.position(after: last)
            if target == nil, !isFinished {
                studyInteraction()
                finish(range)
            }
        } else if let pages, let pageIndex, pageIndex > 0 {
            target = ReadingPosition(chapter: position.chapter, sentence: pages[pageIndex - 1].lowerBound)
        } else {
            target = book.position(before: ReadingPosition(chapter: position.chapter, sentence: range.lowerBound))
        }
        if let target {
            studyInteraction()
            move(target, forward ? range : nil)
        }
    }

    private func paginate(metric: PageMetric) -> [Range<Int>] {
        let paragraphs = Set(chapter.paragraphStarts)
        let count = chapter.sentences.count
        var pages: [Range<Int>] = []
        var start = 0
        while start < count {
            var end = start + 1
            while end < count, metric.typography.fits(
                chapter.sentences[start...end], paragraphs: paragraphs, width: metric.width, height: metric.height
            ) {
                end += 1
            }
            pages.append(start..<end)
            start = end
        }
        return pages
    }

    private struct PageMetric: Equatable {
        let chapter: Int
        let width: CGFloat
        let height: CGFloat
        let typography: ReaderTypography
    }

    private struct Pagination {
        let metric: PageMetric
        let ranges: [Range<Int>]
    }
}

private struct SentenceTextLayout: Layout {
    var viewportHeight: CGFloat
    var reservedTranslationHeight: CGFloat

    private var spacing: CGFloat { reservedTranslationHeight > 0 ? 16 : 0 }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.replacingUnspecifiedDimensions().width
        let textProposal = ProposedViewSize(width: width, height: nil)
        let sourceHeight = subviews[0].sizeThatFits(textProposal).height
        let translationHeight = subviews.dropFirst().first?.sizeThatFits(textProposal).height ?? 0
        let end = translationOffset(after: sourceHeight) + translationHeight
        return CGSize(width: width, height: max(viewportHeight, end))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let textProposal = ProposedViewSize(width: bounds.width, height: nil)
        let sourceHeight = subviews[0].sizeThatFits(textProposal).height
        subviews[0].place(at: CGPoint(x: bounds.minX, y: bounds.minY + topInset(for: sourceHeight)),
                          anchor: .topLeading, proposal: textProposal)
        subviews.dropFirst().first?.place(
            at: CGPoint(x: bounds.minX, y: bounds.minY + translationOffset(after: sourceHeight)),
            anchor: .topLeading, proposal: textProposal
        )
    }

    private func topInset(for sourceHeight: CGFloat) -> CGFloat {
        // Keep the sentence in place when revealing a full translation.
        max(0, (viewportHeight - sourceHeight - spacing - reservedTranslationHeight) / 2)
    }

    private func translationOffset(after sourceHeight: CGFloat) -> CGFloat {
        topInset(for: sourceHeight) + sourceHeight + spacing
    }
}

private enum TranslationPanel: Equatable {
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

private struct PreparedTranslation {
    let source: String
    let text: String
    let aligned: [Int: String]
}

@available(iOS 18.0, *)
private struct SentenceTranslator<Content: View>: View {
    let sentence: String
    let next: String?
    @Binding var prefetched: PreparedTranslation?
    let vocabulary: [String: ReadingVocabulary]
    @ViewBuilder let content: (TranslationPanel, [Int: String], @escaping () -> Void) -> Content

    @State private var panel = TranslationPanel.hidden
    @State private var cached: PreparedTranslation?
    @State private var configuration: TranslationSession.Configuration?

    private let source = Locale.Language(identifier: "pl")
    private let target = Locale.Language(identifier: "en")

    var body: some View {
        let preview = cached.map {
            SentenceAlignment.supplement($0.aligned, sentence: sentence, translation: $0.text, vocabulary: vocabulary)
        } ?? [:]
        content(panel, preview, toggle)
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
