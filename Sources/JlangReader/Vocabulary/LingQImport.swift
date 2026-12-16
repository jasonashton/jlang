import Foundation

/// Parser for LingQ vocabulary CSV, Cards JSON, Known Words JSON, and study-stats exports.
public struct LingQImport: Sendable {
    public enum CSVStatus: String, CaseIterable, Sendable {
        case unspecified, learning, learned, known

        fileprivate var status: Status {
            switch self {
            case .unspecified: .unspecifiedLearning
            case .learning: .learning
            case .learned: .learned
            case .known: .known
            }
        }
    }

    // Specific card or filtered CSV statuses take precedence over aggregate exports.
    enum Status: Int, Sendable {
        case unspecifiedLearning, unspecifiedKnown, learning, learned, known

        var isExplicit: Bool { rawValue >= Self.learning.rawValue }
        var knownOrigin: SavedVocabularyEntry.KnownOrigin? {
            switch self {
            case .unspecifiedLearning, .learning: nil
            case .unspecifiedKnown: .unrecorded
            case .learned: .learnedThroughStudy
            case .known: .alreadyKnown
            }
        }
    }

    public struct Entry: Sendable, Identifiable {
        public let term: String
        public let meanings: [String]
        let status: Status
        public var known: Bool { knownOrigin != nil }
        public var knownOrigin: SavedVocabularyEntry.KnownOrigin? { status.knownOrigin }

        public var id: String { WordForms.key(for: term) }
        public var isPhrase: Bool { term.contains(" ") }

        var card: WordCard {
            var card = WordCard(meaning: meanings.joined(separator: "\n"), status: known ? .learned : .learning)
            if !known || status == .learned { card.wasLearning = true }
            return card
        }

        func merging(_ other: Self) -> Self {
            var seen = Set<String>()
            return Self(term: term, meanings: (meanings + other.meanings).filter { seen.insert($0).inserted },
                        status: status.rawValue >= other.status.rawValue ? status : other.status)
        }
    }

    public let entries: [Entry]
    public let streakDays: Int?
    public let skippedRecords: Int
    public let hasPartialCards: Bool

    public static func read(from urls: [URL], csvStatus: CSVStatus = .unspecified) throws -> Self {
        var entries: [String: Entry] = [:]
        var streakDays: Int?
        var skipped = 0
        var expected = 0
        var cardIDs = Set<Int>()
        var cardTerms = Set<String>()
        for url in urls {
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            let file: File
            do {
                file = try File(data: Data(contentsOf: url), extension: url.pathExtension.lowercased(), csvStatus: csvStatus)
            } catch {
                throw ImportError.file(url.lastPathComponent, error.localizedDescription)
            }
            if let count = file.streak {
                if let streakDays, streakDays != count { throw ImportError.conflictingStreaks }
                streakDays = count
            }
            skipped += file.skipped
            expected = max(expected, file.cardCount)
            cardIDs.formUnion(file.cardIDs)
            cardTerms.formUnion(file.cardTerms)
            for entry in file.entries {
                entries[entry.id] = entries[entry.id]?.merging(entry) ?? entry
            }
        }
        return Self(entries: entries.values.sorted { $0.term.localizedStandardCompare($1.term) == .orderedAscending },
                    streakDays: streakDays, skippedRecords: skipped,
                    hasPartialCards: expected > max(cardIDs.count, cardTerms.count))
    }

    public static func validStreak(_ days: Int) -> Bool { (1...36_600).contains(days) }

    public enum ImportError: LocalizedError {
        case unsupported
        case invalidCSV
        case file(String, String)
        case conflictingStreaks
        case invalidStreak

        public var errorDescription: String? {
            switch self {
            case .unsupported: "Choose a LingQ vocabulary CSV, cards JSON, Known Words JSON, or study-stats JSON."
            case .invalidCSV: "The CSV contains an incomplete row or an unclosed quoted field."
            case .file(let name, let message): "\(name) — \(message)"
            case .conflictingStreaks: "The selected files contain different streak counts. Select one study-stats file."
            case .invalidStreak: "Enter a streak of 1 to 36,600 days ending today or yesterday."
            }
        }
    }

    private struct File {
        var entries: [Entry] = []
        var streak: Int?
        var skipped = 0
        var cardCount = 0
        var cardIDs: [Int] = []
        var cardTerms: [String] = []

        init(data: Data, extension ext: String, csvStatus: CSVStatus) throws {
            if ext == "csv" || (ext == "txt" && String(data: data, encoding: .utf8)?
                .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{FEFF}")))
                .hasPrefix("term,") == true) {
                try readCSV(data, status: csvStatus.status)
                return
            }

            let decoder = JSONDecoder()
            if let stats = try? decoder.decode(StreakFile.self, from: data) {
                guard stats.streakDays == 0 || LingQImport.validStreak(stats.streakDays) else {
                    throw ImportError.invalidStreak
                }
                streak = stats.streakDays
            } else if let page = try? decoder.decode(CardPage.self, from: data) {
                cardCount = page.count
                addCards(page.results)
            } else if let words = try? decoder.decode([KnownWord].self, from: data) {
                for word in words {
                    if word.language == "pl" {
                        add(word.word, meanings: [], status: .unspecifiedKnown)
                    } else {
                        skipped += 1
                    }
                }
            } else if let cards = try? decoder.decode([Card].self, from: data) {
                addCards(cards)
            } else {
                throw ImportError.unsupported
            }
        }

        private mutating func addCards(_ cards: [Card]) {
            for card in cards {
                if let pk = card.pk { cardIDs.append(pk) }
                cardTerms.append(WordForms.key(for: Self.normalized(card.term)))
                let hints = card.hints ?? []
                let meanings = hints.filter { $0.locale == "en" } + hints.filter { $0.locale != "en" }
                add(card.term, meanings: meanings.map(\.text), status: card.importStatus)
            }
        }

        private mutating func add(_ raw: String, meanings: [String], status: Status) {
            let term = Self.normalized(raw)
            guard !WordForms.ranges(in: term).isEmpty else { skipped += 1; return }
            let cleaned = meanings.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            var seen = Set<String>()
            entries.append(.init(term: term, meanings: cleaned.filter { !$0.isEmpty && seen.insert($0).inserted },
                                 status: status))
        }

        private static func normalized(_ text: String) -> String {
            text.collapsedWhitespace
        }

        private mutating func readCSV(_ data: Data, status: Status) throws {
            guard let csv = String(data: data, encoding: .utf8) else { throw ImportError.unsupported }
            let rows = try CSV.rows(csv)
            let names = rows.first?.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() } ?? []
            guard let term = names.firstIndex(of: "term") else { throw ImportError.unsupported }
            let meanings = names.indices.filter { index in
                let name = names[index]
                return name == "meaning" || (name.hasPrefix("meaning") && Int(name.dropFirst(7)) != nil)
            }
            for row in rows.dropFirst() where row.contains(where: { !$0.isEmpty }) {
                guard row.indices.contains(term) else { throw ImportError.invalidCSV }
                let available = meanings.filter { row.indices.contains($0) }
                let english = available.filter { index in
                    let languageColumn = "meaninglanguage" + names[index].dropFirst(7)
                    guard let column = names.firstIndex(of: languageColumn), row.indices.contains(column) else {
                        return false
                    }
                    return row[column].lowercased() == "en"
                }
                let ordered = english + available.filter { !english.contains($0) }
                add(row[term], meanings: ordered.map { row[$0] }, status: status)
            }
        }
    }

    private struct KnownWord: Decodable { let word: String; let language: String }
    private struct StreakFile: Decodable { let streakDays: Int }
    private struct CardPage: Decodable { let count: Int; let results: [Card] }
    private struct Card: Decodable {
        struct Hint: Decodable { let locale: String; let text: String }

        let pk: Int?
        let term: String
        let hints: [Hint]?
        let importStatus: Status

        private enum CodingKeys: String, CodingKey {
            case pk, term, status, hints
            case extendedStatus = "extended_status"
        }

        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            pk = try values.decodeIfPresent(Int.self, forKey: .pk)
            term = try values.decode(String.self, forKey: .term)
            let status = try values.decodeIfPresent(Int.self, forKey: .status)
            hints = try values.decodeIfPresent([Hint].self, forKey: .hints)
            let extended = try values.decodeIfPresent(Int.self, forKey: .extendedStatus)
            // The cards API uses zero-based levels. Its extra field distinguishes level 4 from the checkmark.
            switch (status ?? -1, extended) {
            case (0...2, _): importStatus = .learning
            case (3, 3): importStatus = .known
            case (3, 0), (3, 1): importStatus = .learned
            case (3, nil) where values.contains(.extendedStatus): importStatus = .learned
            case (3, _): importStatus = .unspecifiedKnown
            default: importStatus = .unspecifiedLearning
            }
        }
    }

    private enum CSV {
        static func rows(_ csv: String) throws -> [[String]] {
            var characters = csv.drop(while: { $0 == "\u{FEFF}" }).makeIterator()
            var rows: [[String]] = []
            var row: [String] = []
            var field = ""
            var quoted = false
            var quoteClosed = false
            while let character = characters.next() {
                if quoted {
                    if character == "\"" {
                        quoted = false
                        quoteClosed = true
                    } else {
                        field.append(character)
                    }
                } else {
                    switch character {
                    case "\"" where quoteClosed:
                        field.append(character)
                        quoted = true
                        quoteClosed = false
                    case "\"" where field.isEmpty:
                        quoted = true
                    case ",":
                        row.append(field)
                        field = ""
                        quoteClosed = false
                    case "\n", "\r", "\r\n":
                        row.append(field)
                        rows.append(row)
                        row = []
                        field = ""
                        quoteClosed = false
                    default:
                        guard !quoteClosed, character != "\"" else { throw ImportError.invalidCSV }
                        field.append(character)
                    }
                }
            }
            guard !quoted else { throw ImportError.invalidCSV }
            if !row.isEmpty || !field.isEmpty || quoteClosed {
                rows.append(row + [field])
            }
            return rows
        }
    }
}

/// Counts of new, updated, and unchanged entries produced by previewing or applying a `LingQImport`.
public struct LingQImportSummary: Sendable, Equatable {
    public internal(set) var new = 0
    public internal(set) var updated = 0
    public internal(set) var unchanged = 0
}

/// A multiword expression imported from LingQ.
public struct ImportedPhrase: Identifiable, Sendable {
    public let id: String
    public let card: WordCard
}
