import Foundation
import JlangReader

@MainActor
enum BackupPreferences {
    private static let strings = [
        AppStorageKeys.appAppearance, AppStorageKeys.readingMode, AppStorageKeys.bookFont,
        AppStorageKeys.bookLineSpacing, AppStorageKeys.vocabularySort, AppStorageKeys.wolneLekturySort,
        AppStorageKeys.polishSpeechVoice, AppStorageKeys.polishSpeechSpeed, AppStorageKeys.polishVoiceProvider,
        AppStorageKeys.elevenLabsVoiceID
    ]
    private static let flags = [AppStorageKeys.highlightUnknownWords, "learningPaused"]
    private static let numbers = [AppStorageKeys.dailyNewReviewLimit: 0...50, AppStorageKeys.sentenceTextSize: 14...56,
                                  AppStorageKeys.pageTextSize: 14...56, AppStorageKeys.chapterTextSize: 14...56]

    static func snapshot() -> [String: String] {
        let defaults = UserDefaults.standard
        var values: [String: String] = [:]
        for key in strings + Array(numbers.keys) { values[key] = defaults.string(forKey: key) }
        for key in flags where defaults.object(forKey: key) != nil { values[key] = String(defaults.bool(forKey: key)) }
        return values
    }

    static func activate(_ installation: Installation) {
        let defaults = UserDefaults.standard
        let activation = installation.activation.uuidString
        guard installation.hasSelection, defaults.string(forKey: "appliedInstallation") != activation else { return }
        let values = installation.preferences
        for key in strings {
            let value = values[key].flatMap { raw -> String? in
                switch key {
                case AppStorageKeys.appAppearance: AppAppearance(rawValue: raw)?.rawValue
                case AppStorageKeys.readingMode: ReaderMode(rawValue: raw)?.rawValue
                case AppStorageKeys.bookFont: BookFont(rawValue: raw)?.rawValue
                case AppStorageKeys.bookLineSpacing: BookLineSpacing(rawValue: raw)?.rawValue
                case AppStorageKeys.polishVoiceProvider: PolishVoiceProvider(rawValue: raw)?.rawValue
                case AppStorageKeys.polishSpeechSpeed: SpeechSpeed(rawValue: raw)?.rawValue
                case AppStorageKeys.wolneLekturySort: WolneLekturySort(rawValue: raw)?.rawValue
                case AppStorageKeys.vocabularySort: ["A–Z", "Importance"].contains(raw) ? raw : nil
                default: raw
                }
            }
            defaults.set(value, forKey: key)
        }
        for key in flags { defaults.set(values[key].flatMap(Bool.init), forKey: key) }
        for (key, range) in numbers {
            let number = values[key].flatMap(Int.init).flatMap { range.contains($0) ? $0 : nil }
            defaults.set(number, forKey: key)
        }
        if values[AppStorageKeys.polishVoiceProvider] == PolishVoiceProvider.elevenLabs.rawValue,
           !ElevenLabsPlayback.hasCredentials {
            defaults.set(PolishVoiceProvider.apple.rawValue, forKey: AppStorageKeys.polishVoiceProvider)
        }
        defaults.removeObject(forKey: "automaticBackupAccount")
        defaults.removeObject(forKey: "learningSalt")
        defaults.set(activation, forKey: "appliedInstallation")
    }
}
