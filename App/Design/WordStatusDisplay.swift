import JlangReader

extension WordCard.Status {
    var displayLabel: String {
        switch self {
        case .learning: "Learning"
        case .learned: "Known"
        case .ignored: "Ignored"
        case .unencountered, .encountered: "Unmarked"
        }
    }

    var systemImage: String? {
        switch self {
        case .learning: "bookmark"
        case .learned: "checkmark"
        case .ignored: "minus.circle"
        case .unencountered, .encountered: nil
        }
    }
}
