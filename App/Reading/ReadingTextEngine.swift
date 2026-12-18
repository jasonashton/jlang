import JlangReader
import SwiftUI
import UIKit

private extension NSAttributedString.Key {
    static let readerWord = Self("jlang.readerWord")
    static let readerSentence = Self("jlang.readerSentence")
}

struct ReaderWord: Identifiable {
    let id = UUID()
    let form: String
    let anchor: CGRect
    let textViewID: UUID
    let range: NSRange
    let sentenceIndex: Int
    let tokenIndex: Int?
    let sentence: String
}

enum WordMark: Equatable {
    case unknown, learning, previouslyLearning, plain

    /// Maps a vocabulary card to its inline page marking:
    /// - `learning`: thick accent underline
    /// - `previouslyLearning`: dotted accent underline for words learned through study
    /// - `plain`: unmarked for ignored words and already-known words
    /// - `nil`: falls back to the reader's unknown-word highlight setting
    init?(card: WordCard) {
        switch card.status {
        case .unencountered, .encountered: return nil
        case .ignored: self = .plain
        case .learning: self = .learning
        case .learned: self = card.wasLearning == true ? .previouslyLearning : .plain
        }
    }
}

struct ReaderTypography: Equatable {
    let size: CGFloat
    let lineSpacing: CGFloat
    let font: BookFont

    private var attributes: [NSAttributedString.Key: Any] {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = lineSpacing
        style.paragraphSpacing = 14
        return [
            .font: font.uiFont(size: size),
            .paragraphStyle: style,
            .foregroundColor: UIColor(Paper.ink)
        ]
    }

    func text(
        from sentences: ArraySlice<String>, startingParagraphs: Set<Int>, highlighted: Int? = nil,
        withWords: Bool
    ) -> NSAttributedString {
        let text = NSMutableAttributedString()
        let attributes = self.attributes
        for index in sentences.indices {
            if index != sentences.startIndex {
                let separator = startingParagraphs.contains(index) ? "\n" : " "
                text.append(NSAttributedString(string: separator, attributes: attributes))
            }
            let sentence = sentences[index]
            let fragment = NSMutableAttributedString(string: sentence, attributes: attributes)
            if highlighted == index {
                fragment.addAttribute(.backgroundColor, value: UIColor(Paper.accent).withAlphaComponent(0.12),
                                      range: NSRange(location: 0, length: fragment.length))
            }
            if withWords {
                fragment.addAttribute(.readerSentence, value: index, range: NSRange(location: 0, length: fragment.length))
                for range in WordForms.ranges(in: sentence) {
                    fragment.addAttribute(.readerWord, value: String(sentence[range]), range: NSRange(range, in: sentence))
                }
            }
            text.append(fragment)
        }
        return text
    }

    func makeMeasurer(width: CGFloat, height: CGFloat) -> PageMeasurer {
        PageMeasurer(typography: self, width: width, height: height)
    }
}

/// Reuses a single TextKit stack across pagination probes for a fixed page geometry.
final class PageMeasurer {
    private let typography: ReaderTypography
    private let height: CGFloat
    private let storage = NSTextStorage()
    private let manager = NSLayoutManager()
    private let container: NSTextContainer

    init(typography: ReaderTypography, width: CGFloat, height: CGFloat) {
        self.typography = typography
        self.height = height
        self.container = NSTextContainer(size: CGSize(width: width, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        manager.addTextContainer(container)
        storage.addLayoutManager(manager)
    }

    func fits(_ sentences: ArraySlice<String>, paragraphs: Set<Int>) -> Bool {
        let text = typography.text(from: sentences, startingParagraphs: paragraphs, withWords: false)
        storage.setAttributedString(text)
        manager.ensureLayout(for: container)
        return ceil(manager.usedRect(for: container).height) <= height
    }
}

struct TappableReadingText: UIViewRepresentable {
    @Environment(LibraryModel.self) private var library
    let sentences: ArraySlice<String>
    var startingParagraphs: Set<Int> = []
    var highlighted: Int?
    let typography: ReaderTypography
    var highlightsUnknownWords = true
    var wordMarks: [String: WordMark] = [:]
    var glosses: [String: ReadingVocabulary] = [:]
    var showGlosses = false
    var alignedGlosses: [Int: String] = [:]
    var selectedWord: ReaderWord?
    let openWord: (ReaderWord) -> Void

    func makeUIView(context: Context) -> ReaderTextContainer {
        let storage = NSTextStorage()
        let layout = ReaderLayoutManager()
        let container = NSTextContainer()
        storage.addLayoutManager(layout)
        layout.addTextContainer(container)
        let view = ReaderTextView(frame: .zero, textContainer: container)
        view.retainedStorage = storage
        view.isEditable = false
        view.isSelectable = false
        view.accessibilityElementsHidden = true
        view.isScrollEnabled = false
        view.backgroundColor = .clear
        view.textContainerInset = .zero
        view.textContainer.lineFragmentPadding = 0
        view.adjustsFontForContentSizeCategory = false
        view.setContentHuggingPriority(.defaultLow, for: .horizontal)
        return ReaderTextContainer(reader: view)
    }

    func updateUIView(_ container: ReaderTextContainer, context: Context) {
        let view = container.reader
        view.openWord = openWord
        let coordinator = context.coordinator
        let content = TextContent(sentences: sentences, startingParagraphs: startingParagraphs,
                                  highlighted: highlighted, typography: typography)
        let textChanged = coordinator.content != content
        if textChanged {
            coordinator.content = content
            view.sentences = sentences
            view.attributedText = typography.text(
                from: sentences, startingParagraphs: startingParagraphs, highlighted: highlighted, withWords: true
            )
            let storage = view.textStorage
            coordinator.words.removeAll(keepingCapacity: true)
            var elements = [ReaderTextElement(container: container, text: storage.string)]
            storage.enumerateAttribute(.readerWord, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
                guard let form = value as? String else { return }
                coordinator.words.append(.init(
                    key: WordForms.key(for: form), range: range,
                    background: storage.attribute(.backgroundColor, at: range.location, effectiveRange: nil) as? UIColor
                ))
                elements.append(ReaderTextElement(container: container, text: form, range: range))
            }
            container.accessibilityElements = elements
        }

        let defaultMark: WordMark = highlightsUnknownWords ? .unknown : .plain
        if textChanged || coordinator.wordMarks != wordMarks || coordinator.defaultMark != defaultMark {
            let storage = view.textStorage
            storage.beginEditing()
            for word in coordinator.words {
                let mark = wordMarks[word.key, default: defaultMark]
                guard textChanged || mark != coordinator.wordMarks[word.key, default: coordinator.defaultMark] else { continue }

                let background = mark == .unknown ? UIColor(Paper.unknownWord).withAlphaComponent(0.65) : word.background
                if let background {
                    storage.addAttribute(.backgroundColor, value: background, range: word.range)
                } else {
                    storage.removeAttribute(.backgroundColor, range: word.range)
                }

                switch mark {
                case .learning, .previouslyLearning:
                    let style: NSUnderlineStyle = mark == .learning ? .thick : [.single, .patternDot]
                    storage.addAttributes([.underlineStyle: style.rawValue, .underlineColor: UIColor(Paper.accent)],
                                          range: word.range)
                case .unknown, .plain:
                    storage.removeAttribute(.underlineStyle, range: word.range)
                    storage.removeAttribute(.underlineColor, range: word.range)
                }
            }
            storage.endEditing()
            coordinator.wordMarks = wordMarks
            coordinator.defaultMark = defaultMark
        }

        let layout = view.layoutManager as? ReaderLayoutManager
        layout?.selectWord(selectedWord?.textViewID == view.id ? selectedWord?.range : nil)
        let telemetry = library.telemetry
        let recorder = telemetry.recorder
        let visit = telemetry.reading
        if textChanged || coordinator.glosses != glosses || coordinator.alignedGlosses != alignedGlosses
            || coordinator.showGlosses != showGlosses || coordinator.visit != visit || coordinator.highlights != highlightsUnknownWords {
            coordinator.alignedGlosses = alignedGlosses
            coordinator.glosses = glosses
            coordinator.showGlosses = showGlosses
            coordinator.visit = visit
            coordinator.highlights = highlightsUnknownWords
            let tracking = visit != nil && recorder.enabled && !recorder.clearing
            let options = showGlosses || tracking ? previewGlosses() : []
            let start = sentences.startIndex
            if tracking {
                let ready = coordinator.words.allSatisfy { glosses[$0.key] != nil }
                let snapshot = GlossOptions(start: start, ready: ready, indices: options.map(\.index),
                                            sources: options.map(\.source), highlights: highlightsUnknownWords, visit: visit)
                if coordinator.options != snapshot {
                    coordinator.options = snapshot
                    recorder.record(.helpOptions(start: start, ready: ready, indices: snapshot.indices,
                                                 sources: snapshot.sources, highlights: highlightsUnknownWords), visit: visit)
                }
            }
            layout?.showGlosses(showGlosses ? options : []) { drawn in
                guard tracking, let visit, recorder.enabled, telemetry.reading == visit else { return }
                recorder.record(.renderedGloss(start: start, indices: drawn.map(\.index),
                                                sources: drawn.map(\.source)), visit: visit)
            }
        }
    }

    private func previewGlosses() -> [ReaderLayoutManager.Gloss] {
        var replacements: [ReaderLayoutManager.Gloss] = []
        var tokenOffset = 0
        var sentenceOffset = 0
        let singleSentenceAlignment = sentences.count == 1 ? alignedGlosses : [:]
        for sentenceIndex in sentences.indices {
            if sentenceIndex != sentences.startIndex {
                let separator = startingParagraphs.contains(sentenceIndex) ? "\n" : " "
                sentenceOffset += separator.utf16.count
            }
            let sentence = sentences[sentenceIndex]
            let words = WordForms.ranges(in: sentence)
            for index in words.indices {
                let range = words[index]
                let form = String(sentence[range])
                guard let vocabulary = glosses[WordForms.key(for: form)] else { continue }
                if let gloss = vocabulary.resolvedGloss(in: sentence, words: words, at: index,
                                                    alignedGloss: singleSentenceAlignment[index]) {
                    var location = NSRange(range, in: sentence)
                    location.location += sentenceOffset
                    replacements.append(.init(characters: location, text: gloss.text,
                                              index: tokenOffset + index, source: gloss.source))
                }
            }
            tokenOffset += words.count
            sentenceOffset += sentence.utf16.count
        }
        return replacements
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: ReaderTextContainer, context: Context) -> CGSize? {
        guard let width = proposal.width, width > 0 else { return nil }
        let size = uiView.reader.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
        return CGSize(width: width, height: ceil(size.height))
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    struct TextContent: Equatable {
        let sentences: ArraySlice<String>
        let startingParagraphs: Set<Int>
        let highlighted: Int?
        let typography: ReaderTypography
    }

    struct GlossOptions: Equatable {
        let start: Int
        let ready: Bool
        let indices: [Int]
        let sources: [String]
        let highlights: Bool
        let visit: UUID?
    }

    final class Coordinator {
        var options: GlossOptions?
        var showGlosses = false
        var highlights: Bool?
        var visit: UUID?
        struct WordRun {
            let key: String
            let range: NSRange
            let background: UIColor?
        }

        var content: TextContent?
        var words: [WordRun] = []
        var wordMarks: [String: WordMark] = [:]
        var glosses: [String: ReadingVocabulary] = [:]
        var alignedGlosses: [Int: String] = [:]
        var defaultMark = WordMark.unknown
    }
}

final class ReaderTextContainer: UIView {
    let reader: ReaderTextView

    init(reader: ReaderTextView) {
        self.reader = reader
        super.init(frame: .zero)
        addSubview(reader)
    }

    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        reader.frame = bounds
    }
}

final class ReaderTextView: UITextView {
    let id = UUID()
    var retainedStorage: NSTextStorage?
    var openWord: ((ReaderWord) -> Void)?
    var sentences: ArraySlice<String> = []

    @discardableResult
    func activate(at point: CGPoint) -> Bool {
        let manager = layoutManager
        manager.ensureLayout(for: textContainer)
        let index = manager.characterIndex(for: point, in: textContainer, fractionOfDistanceBetweenInsertionPoints: nil)
        guard index < textStorage.length else { return false }
        var range = NSRange()
        let value = textStorage.attribute(.readerWord, at: index, effectiveRange: &range)
        guard let form = value as? String, bounds(for: range).insetBy(dx: -1, dy: -1).contains(point) else {
            return false
        }
        activate(form: form, at: range)
        return true
    }

    func activate(form: String, at range: NSRange) {
        guard let index = textStorage.attribute(.readerSentence, at: range.location, effectiveRange: nil) as? Int,
              sentences.indices.contains(index) else { return }
        let localOffset = sentences.indices.prefix(while: { $0 < index }).reduce(0) { $0 + sentences[$1].utf16.count + 1 }
        let tokenIndex = WordForms.ranges(in: sentences[index]).firstIndex {
            NSRange($0, in: sentences[index]).location == range.location - localOffset
        }
        openWord?(ReaderWord(form: form, anchor: convert(bounds(for: range), to: nil), textViewID: id,
                             range: range, sentenceIndex: index, tokenIndex: tokenIndex, sentence: sentences[index]))
    }

    fileprivate func bounds(for range: NSRange) -> CGRect {
        let glyphs = layoutManager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        return layoutManager.boundingRect(forGlyphRange: glyphs, in: textContainer)
    }
}

private final class ReaderTextElement: UIAccessibilityElement {
    private weak var reader: ReaderTextView?
    private let range: NSRange?
    private let text: String

    init(container: ReaderTextContainer, text: String, range: NSRange? = nil) {
        reader = container.reader
        self.text = text
        self.range = range
        super.init(accessibilityContainer: container)
        accessibilityLabel = text
        accessibilityTraits = range == nil ? .staticText : .link
    }

    override var accessibilityFrameInContainerSpace: CGRect {
        get {
            guard let reader else { return .zero }
            guard let range else { return reader.bounds }
            guard NSMaxRange(range) <= reader.textStorage.length else { return .zero }
            return reader.bounds(for: range)
        }
        set { super.accessibilityFrameInContainerSpace = newValue }
    }

    override func accessibilityActivate() -> Bool {
        guard let reader, let range, NSMaxRange(range) <= reader.textStorage.length,
              reader.textStorage.attribute(.readerWord, at: range.location, effectiveRange: nil) as? String == text
        else { return false }
        reader.activate(form: text, at: range)
        return true
    }
}

private final class ReaderLayoutManager: NSLayoutManager {
    struct Gloss {
        let characters: NSRange
        let text: String
        let index: Int
        let source: String
    }

    private var drawn = Set<Int>()
    private var onDraw: (([Gloss]) -> Void)?
    private var glosses: [Gloss] = []
    private var selectedWord: NSRange?

    func showGlosses(_ glosses: [Gloss], onDraw: @escaping ([Gloss]) -> Void) {
        self.onDraw = onDraw
        drawn.removeAll()
        guard !self.glosses.isEmpty || !glosses.isEmpty else { return }
        self.glosses = glosses
        let length = textStorage?.length ?? 0
        invalidateDisplay(forCharacterRange: NSRange(location: 0, length: length))
    }

    func selectWord(_ range: NSRange?) {
        guard selectedWord != range else { return }
        let previous = selectedWord
        selectedWord = range
        let length = textStorage?.length ?? 0
        for word in [previous, range].compactMap({ $0 }) where NSMaxRange(word) <= length {
            invalidateDisplay(forCharacterRange: word)
        }
    }

    override func drawBackground(forGlyphRange range: NSRange, at origin: CGPoint) {
        super.drawBackground(forGlyphRange: range, at: origin)
        guard let selectedWord, let length = textStorage?.length, NSMaxRange(selectedWord) <= length,
              let container = textContainers.first else { return }
        let wordGlyphs = glyphRange(forCharacterRange: selectedWord, actualCharacterRange: nil)
        let visibleGlyphs = NSIntersectionRange(range, wordGlyphs)
        guard visibleGlyphs.length > 0 else { return }

        UIColor(Paper.accent).setStroke()
        enumerateEnclosingRects(forGlyphRange: visibleGlyphs,
                                withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0),
                                in: container) { rect, _ in
            let outline = rect.offsetBy(dx: origin.x, dy: origin.y).insetBy(dx: 0.75, dy: 0.75)
            let path = UIBezierPath(roundedRect: outline, cornerRadius: 4)
            path.lineWidth = 1.5
            path.stroke()
        }
    }

    override func drawGlyphs(forGlyphRange range: NSRange, at origin: CGPoint) {
        guard !glosses.isEmpty, let container = textContainers.first, let storage = textStorage,
              let context = UIGraphicsGetCurrentContext() else {
            super.drawGlyphs(forGlyphRange: range, at: origin)
            return
        }

        // The Polish glyphs still determine wrapping, word hit areas, and the height of the reader.
        var newlyDrawn: [Gloss] = []
        var nextGlyph = range.location
        for gloss in glosses where NSMaxRange(gloss.characters) <= storage.length {
            let glyphs = glyphRange(forCharacterRange: gloss.characters, actualCharacterRange: nil)
            guard glyphs.length > 0, glyphs.location >= nextGlyph, NSMaxRange(glyphs) <= NSMaxRange(range),
                  lineFragmentRect(forGlyphAt: glyphs.location, effectiveRange: nil).minY
                    == lineFragmentRect(forGlyphAt: NSMaxRange(glyphs) - 1, effectiveRange: nil).minY,
                  let original = storage.attribute(.font, at: gloss.characters.location, effectiveRange: nil) as? UIFont
            else { continue }
            let rect = boundingRect(forGlyphRange: glyphs, in: container).offsetBy(dx: origin.x, dy: origin.y)
            guard let drawing = glossDrawing(gloss.text, in: rect, font: original) else { continue }
            if nextGlyph < glyphs.location {
                super.drawGlyphs(forGlyphRange: NSRange(location: nextGlyph, length: glyphs.location - nextGlyph), at: origin)
            }
            context.saveGState()
            context.clip(to: rect)
            if drawing.wraps {
                drawing.text.draw(with: drawing.rect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], context: nil)
            } else {
                drawing.text.draw(at: drawing.rect.origin)
            }
            context.restoreGState()
            if drawn.insert(gloss.index).inserted { newlyDrawn.append(gloss) }
            nextGlyph = NSMaxRange(glyphs)
        }
        if !newlyDrawn.isEmpty { onDraw?(newlyDrawn) }
        if nextGlyph < NSMaxRange(range) {
            super.drawGlyphs(forGlyphRange: NSRange(location: nextGlyph, length: NSMaxRange(range) - nextGlyph), at: origin)
        }
    }

    private func glossDrawing(
        _ gloss: String, in rect: CGRect, font original: UIFont
    ) -> (text: NSAttributedString, rect: CGRect, wraps: Bool)? {
        let minSize: CGFloat = 11
        let preferredSize = max(minSize, original.pointSize * 0.72)
        let width = rect.width - 1
        guard width > 0 else { return nil }
        let italic = original.fontDescriptor.withSymbolicTraits(.traitItalic)
        func text(_ string: String, size: CGFloat) -> NSAttributedString {
            let font = italic.map { UIFont(descriptor: $0, size: size) } ?? UIFont.italicSystemFont(ofSize: size)
            return NSAttributedString(string: string, attributes: [.font: font, .foregroundColor: UIColor(Paper.ink)])
        }

        let preferred = text(gloss, size: preferredSize)
        let shrinkToFit = preferredSize * width / max(1, preferred.size().width)
        if shrinkToFit >= minSize {
            let fitted = shrinkToFit >= preferredSize ? preferred : text(gloss, size: shrinkToFit)
            let height = ceil(fitted.size().height)
            return (fitted, CGRect(x: rect.minX, y: rect.midY - height / 2, width: rect.width, height: height), false)
        }

        // Use the original word's rectangle for wrapping or truncation, including the line height.
        let minimum = text(gloss, size: minSize)
        let firstCharacter = String(gloss.prefix(1))
        guard text(firstCharacter + "…", size: minSize).size().width <= rect.width else { return nil }
        let measured = minimum.boundingRect(with: CGSize(width: width, height: .greatestFiniteMagnitude),
                                            options: .usesLineFragmentOrigin, context: nil)
        let height = min(rect.height, ceil(measured.height))
        return (minimum, CGRect(x: rect.minX, y: rect.midY - height / 2, width: rect.width, height: height), true)
    }
}
