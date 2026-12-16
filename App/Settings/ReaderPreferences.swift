import SwiftUI
import UIKit

enum AppAppearance: String, CaseIterable {
    case system = "System"
    case light = "Light"
    case dark = "Dark"

    var colorScheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }
}

enum ReaderMode: String, CaseIterable {
    case sentence = "Sentence"
    case listenAndRead = "Listen & Read"
    case listen = "Listen & Reveal"
    case page = "Page"
    case chapter = "Chapter"

    var autoplaysSentence: Bool { self == .listenAndRead || self == .listen }
}

enum BookFont: String, CaseIterable {
    case systemSerif = "System Serif"
    case georgia = "Georgia"
    case palatino = "Palatino"
    case systemSans = "System Sans"
    case systemRounded = "System Rounded"

    func uiFont(size: CGFloat) -> UIFont {
        let system = UIFont.systemFont(ofSize: size)
        var serif: UIFont {
            system.fontDescriptor.withDesign(.serif).map { UIFont(descriptor: $0, size: size) } ?? system
        }
        switch self {
        case .systemSerif:
            return serif
        case .georgia:
            return UIFont(name: "Georgia", size: size) ?? serif
        case .palatino:
            return UIFont(name: "Palatino-Roman", size: size) ?? serif
        case .systemSans:
            return system
        case .systemRounded:
            return system.fontDescriptor.withDesign(.rounded).map { UIFont(descriptor: $0, size: size) } ?? system
        }
    }
}

enum BookLineSpacing: String, CaseIterable {
    case compact = "Compact"
    case standard = "Standard"
    case relaxed = "Relaxed"

    var adjustment: CGFloat {
        switch self {
        case .compact: -3
        case .standard: 0
        case .relaxed: 5
        }
    }
}

struct ReaderPreferences: DynamicProperty {
    private static let defaultSentenceSize = 32
    private static let defaultPageSize = 22
    private static let defaultChapterSize = 20

    @AppStorage(AppStorageKeys.bookFont) var font = BookFont.systemSerif
    @AppStorage(AppStorageKeys.bookLineSpacing) var lineSpacing = BookLineSpacing.standard
    @AppStorage(AppStorageKeys.highlightUnknownWords) var highlightsUnknownWords = true
    @AppStorage(AppStorageKeys.sentenceTextSize) private var sentenceSize = Self.defaultSentenceSize
    @AppStorage(AppStorageKeys.pageTextSize) private var pageSize = Self.defaultPageSize
    @AppStorage(AppStorageKeys.chapterTextSize) private var chapterSize = Self.defaultChapterSize

    @ScaledMetric(relativeTo: .title) private var sentenceScale: CGFloat = 1
    @ScaledMetric(relativeTo: .body) private var pageScale: CGFloat = 1
    @ScaledMetric(relativeTo: .title3) private var chapterScale: CGFloat = 1

    func textSize(for mode: ReaderMode) -> Binding<Int> {
        switch mode {
        case .sentence, .listenAndRead, .listen: $sentenceSize
        case .page: $pageSize
        case .chapter: $chapterSize
        }
    }

    func typography(for mode: ReaderMode) -> ReaderTypography {
        let scale: CGFloat
        let spacing: CGFloat
        switch mode {
        case .sentence, .listenAndRead, .listen:
            scale = sentenceScale
            spacing = 7
        case .page:
            scale = pageScale
            spacing = 5
        case .chapter:
            scale = chapterScale
            spacing = 5
        }
        return ReaderTypography(size: CGFloat(textSize(for: mode).wrappedValue) * scale,
                                lineSpacing: spacing + lineSpacing.adjustment, font: font)
    }

    func reset() {
        font = .systemSerif
        lineSpacing = .standard
        highlightsUnknownWords = true
        sentenceSize = Self.defaultSentenceSize
        pageSize = Self.defaultPageSize
        chapterSize = Self.defaultChapterSize
    }
}
