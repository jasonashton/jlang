import JlangReader
import SwiftUI

private extension NSAttributedString.Key {
    static let readerWord = Self("jlang.readerWord")
}

struct ReaderWord: Identifiable {
    let id = UUID()
    let form: String
    let anchor: CGRect
    let textViewID: UUID
    let range: NSRange
}

enum WordMark: Equatable {
    case unknown, learning, previouslyLearning, plain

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
        withWords: Bool, glosses: [String: ReadingVocabulary] = [:]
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
                let words = WordForms.ranges(in: sentence)
                for offset in words.indices.reversed() {
                    let range = words[offset]
                    let form = String(sentence[range])
                    let location = NSRange(range, in: sentence)
                    if let vocabulary = glosses[WordForms.key(for: form)] {
                        let reflexive = [offset - 1, offset + 1].contains { neighbor in
                            guard words.indices.contains(neighbor), sentence[words[neighbor]].lowercased() == "się" else {
                                return false
                            }
                            let left = words[min(neighbor, offset)]
                            let right = words[max(neighbor, offset)]
                            return sentence[left.upperBound..<right.lowerBound].allSatisfy(\.isWhitespace)
                        }
                        if let gloss = vocabulary.wordGloss(for: form, hasAdjacentReflexivePronoun: reflexive) {
                            var style = fragment.attributes(at: location.location, effectiveRange: nil)
                            let original = font.uiFont(size: size)
                            let glossSize = max(11, size * 0.72)
                            style[.font] = original.fontDescriptor.withSymbolicTraits(.traitItalic)
                                .map { UIFont(descriptor: $0, size: glossSize) } ?? UIFont.italicSystemFont(ofSize: glossSize)
                            style[.readerWord] = form
                            fragment.replaceCharacters(in: location, with: NSAttributedString(string: gloss, attributes: style))
                            continue
                        }
                    }
                    fragment.addAttribute(.readerWord, value: form, range: location)
                }
            }
            text.append(fragment)
        }
        return text
    }

    func fits(_ sentences: ArraySlice<String>, paragraphs: Set<Int>, width: CGFloat, height: CGFloat) -> Bool {
        textHeight(for: sentences, paragraphs: paragraphs, width: width) <= height
    }

    func textHeight(for sentences: ArraySlice<String>, paragraphs: Set<Int>, width: CGFloat) -> CGFloat {
        let text = self.text(from: sentences, startingParagraphs: paragraphs, withWords: false)
        let storage = NSTextStorage(attributedString: text)
        let manager = NSLayoutManager()
        let container = NSTextContainer(size: CGSize(width: width, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        manager.addTextContainer(container)
        storage.addLayoutManager(manager)
        manager.ensureLayout(for: container)
        return ceil(manager.usedRect(for: container).height)
    }
}

struct TappableReadingText: UIViewRepresentable {
    let sentences: ArraySlice<String>
    var startingParagraphs: Set<Int> = []
    var highlighted: Int?
    let typography: ReaderTypography
    var highlightsUnknownWords = true
    var wordMarks: [String: WordMark] = [:]
    var glosses: [String: ReadingVocabulary] = [:]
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
                                  highlighted: highlighted, typography: typography, glosses: glosses)
        let textChanged = coordinator.content != content
        if textChanged {
            coordinator.content = content
            view.attributedText = typography.text(
                from: sentences, startingParagraphs: startingParagraphs, highlighted: highlighted, withWords: true,
                glosses: glosses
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

                let background = mark == .unknown ? UIColor(Paper.unknownWord) : word.background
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
        let glosses: [String: ReadingVocabulary]
    }

    final class Coordinator {
        struct WordRun {
            let key: String
            let range: NSRange
            let background: UIColor?
        }

        var content: TextContent?
        var words: [WordRun] = []
        var wordMarks: [String: WordMark] = [:]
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
        openWord?(ReaderWord(form: form, anchor: convert(bounds(for: range), to: nil), textViewID: id, range: range))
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
    private var selectedWord: NSRange?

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
}

struct WordCardView: View {
    let word: ReaderWord
    let speech: PolishSpeech
    let lookup: ReadingVocabulary?
    let lookupError: String?
    let studyInteraction: () -> Void
    let save: (WordCard, String) async throws -> Void
    let close: () -> Void

    @State private var errorMessage: String?
    @State private var isSaving = false
    @State private var editingMeaning = false
    @State private var showsAllMeanings = false
    @State private var draft = ""

    private var card: WordCard? { lookup?.card }
    private var meanings: [DictionaryMeaning] { lookup?.meanings ?? [] }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text(word.form)
                    .font(.system(.headline, design: .serif))
                    .accessibilityIdentifier("wordCardForm")
                Spacer(minLength: 8)
                SpeechPlaybackButton(
                    speech: speech,
                    target: .word(word.id),
                    text: word.form,
                    title: "Speak word",
                    onInteraction: studyInteraction
                )
                .foregroundStyle(Paper.accent)
                .accessibilityIdentifier("speakWord")
                if let card {
                    Button {
                        draft = card.meaning
                        editingMeaning = true
                    } label: {
                        Image(systemName: "square.and.pencil")
                    }
                    .accessibilityLabel("Edit meaning")
                }
            }

            if let card {
                if !card.meaning.isEmpty {
                    Text(card.meaning).font(.subheadline)
                } else if !meanings.isEmpty {
                    if showsAllMeanings {
                        ScrollView {
                            meaningList(expanded: true)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .frame(height: 150)
                    } else {
                        meaningList(expanded: false)
                    }
                    HStack(alignment: .top) {
                        if let url = attributionURL {
                            Link("Wiktionary · CC BY-SA 4.0", destination: url)
                        }
                        Spacer(minLength: 5)
                        if meanings.count > 2 || meanings.contains(where: { $0.gloss.split(separator: "\n").count > 2 }) {
                            Button(showsAllMeanings ? "Fewer meanings" : "More meanings") {
                                showsAllMeanings.toggle()
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(Paper.accent)
                        }
                    }
                    .font(.caption2)
                } else {
                    Text("No dictionary meaning found.")
                        .font(.subheadline)
                        .foregroundStyle(Paper.secondary)
                }

                HStack(spacing: 8) {
                    statusButton("Ignored", icon: "nosign", status: .ignored, current: card)
                    statusButton("Learning", icon: "book", status: .learning, current: card)
                    statusButton("Known", icon: "checkmark", status: .learned, current: card)
                }
                .disabled(isSaving)
            } else if lookupError == nil {
                Text("Looking up…")
                    .font(.subheadline)
                    .foregroundStyle(Paper.secondary)
            }

            if let errorMessage = errorMessage ?? lookupError {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundStyle(Paper.secondary)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .foregroundStyle(Paper.ink)
        .tint(Paper.accent)
        .accessibilityIdentifier("wordCard")
        .alert("Edit meaning", isPresented: $editingMeaning) {
            TextField("Meaning", text: $draft)
            Button("Cancel", role: .cancel) {}
            Button("Save") {
                guard var card else { return }
                card.meaning = draft.trimmingCharacters(in: .whitespacesAndNewlines)
                persist(card, dismiss: false)
            }
        }
    }

    private var attributionURL: URL? {
        guard let headword = meanings.first?.headword else { return nil }
        var url = URLComponents()
        url.scheme = "https"
        url.host = "en.wiktionary.org"
        url.path = "/wiki/\(headword)"
        url.fragment = "Polish"
        return url.url
    }

    private func meaningList(expanded: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(meanings.prefix(expanded ? meanings.count : 2)) { meaning in
                VStack(alignment: .leading, spacing: 2) {
                    let glosses = meaning.gloss.split(separator: "\n")
                    Text(glosses.prefix(expanded ? glosses.count : 2).joined(separator: " · "))
                        .font(.subheadline)
                        .lineLimit(expanded ? nil : 3)
                    if meanings.count > 1 || WordForms.key(for: word.form) != WordForms.key(for: meaning.headword) {
                        Text("\(meaning.headword) · \(meaning.partOfSpeech)")
                            .font(.caption2)
                            .foregroundStyle(Paper.secondary)
                    }
                }
            }
        }
    }

    private func statusButton(_ label: String, icon: String, status: WordCard.Status, current: WordCard) -> some View {
        let selected = current.status == status
        return Button {
            var updated = current
            updated.status = status
            persist(updated, dismiss: true)
        } label: {
            Image(systemName: icon)
                .font(.body.weight(.semibold))
                .frame(width: 44, height: 44)
                .foregroundStyle(selected ? Paper.accentInk : Paper.ink)
                .background(selected ? Paper.accent : Paper.surface, in: Circle())
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func persist(_ updated: WordCard, dismiss: Bool) {
        guard !isSaving else { return }
        isSaving = true
        errorMessage = nil
        Task {
            defer { isSaving = false }
            do {
                try await save(updated, word.form)
                if dismiss { close() }
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}
