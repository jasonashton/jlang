import Foundation

enum PolishFictionFrequency {
    private static let database = SQLiteDatabase.bundled(resource: "PolishFictionFrequency")

    private static let lemmaCounts: [String: Int] = {
        guard let url = Bundle.module.url(forResource: "GlossFrequencies", withExtension: "plist",
                                          subdirectory: "Dictionary"),
              let data = try? Data(contentsOf: url) else { return [:] }
        return (try? PropertyListDecoder().decode([String: Int].self, from: data)) ?? [:]
    }()

    // A weak prior for the time before alignment arrives. A missing count is
    // unknown, not evidence that the other reading wins.
    static func likelyEntry(_ entries: [DictionaryMeaning], spelling: String) -> DictionaryMeaning? {
        guard entries.count == 2, entries[0].headword != entries[1].headword else { return nil }
        func count(_ entry: DictionaryMeaning) -> Int? {
            lemmaCounts["\(entry.headword)/\(entry.partOfSpeech)"]
        }
        guard let first = count(entries[0]), let second = count(entries[1]),
              max(first, second) >= 100, max(first, second) >= 10 * min(first, second) else { return nil }
        let winner = entries[first > second ? 0 : 1]
        let other = entries[first > second ? 1 : 0]
        // Whole-verb counts inflate participles and verbal nouns. Never
        // displace an exact headword with a more common inflection.
        guard winner.partOfSpeech != "verb", other.headword != spelling else { return nil }
        return winner
    }

    static func rates(for spellings: Set<String>) throws -> [String: Double] {
        guard !spellings.isEmpty, let database else { return [:] }
        return try database.read { connection in
            let statement = try connection.prepare("SELECT per_million FROM frequencies WHERE spelling = ?")
            var rates: [String: Double] = [:]
            for spelling in spellings.sorted() {
                try Task.checkCancellation()
                statement.reset()
                try statement.bind(spelling, at: 1)
                if statement.step() {
                    rates[spelling] = statement.double(at: 0)
                }
            }
            return rates
        }
    }
}
