import Foundation
import Translation
import XCTest
@testable import JlangReader

// JLANG_GLOSS_AUDIT=/path/to/epubs JLANG_GLOSS_OUTPUT=/private/dir swift test --filter GlossAuditTests
// Optionally put word-cards.json in the input folder. Reports and replay data contain book text.
final class GlossAuditTests: XCTestCase {
    private struct TranslationSample: Codable {
        let english: String
        let aligned: [Int: String]
    }

    @available(macOS 26.4, iOS 26.4, *)
    func testEPUBGlossCoverage() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let path = env["JLANG_GLOSS_AUDIT"] else { throw XCTSkip("Set JLANG_GLOSS_AUDIT to an EPUB directory") }
        let root = URL(fileURLWithPath: path, isDirectory: true)
        let output = URL(fileURLWithPath: try XCTUnwrap(env["JLANG_GLOSS_OUTPUT"]), isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let urls = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension.lowercased() == "epub" }.sorted { $0.path < $1.path }
        XCTAssertFalse(urls.isEmpty)
        let cardsURL = root.appendingPathComponent("word-cards.json")
        let cards = try FileManager.default.fileExists(atPath: cardsURL.path)
            ? JSONDecoder().decode([String: WordCard].self, from: Data(contentsOf: cardsURL)) : [:]
        let limit = max(0, Int(env["JLANG_GLOSS_SAMPLE"] ?? "100") ?? 100)
        let session = TranslationSession(installedSource: Locale.Language(identifier: "pl"),
                                         target: Locale.Language(identifier: "en"))
        for url in urls {
            let book = try EPUB.read(from: url, fallbackTitle: url.lastPathComponent).book
            let sentences = book.chapters.flatMap(\.sentences)
            let forms = Set(sentences.flatMap { s in WordForms.ranges(in: s).map { WordForms.key(for: String(s[$0])) } })
            let lookup = PolishDictionary.meanings(forSpellings: forms)
            let vocabulary = Dictionary(uniqueKeysWithValues: forms.map {
                ($0, ReadingVocabulary(card: cards[$0] ?? WordCard(), meanings: lookup[$0] ?? []))
            })
            let report = output.appendingPathComponent(url.lastPathComponent)
            let cacheURL = report.appendingPathExtension("alignments.json")
            var cache = try FileManager.default.fileExists(atPath: cacheURL.path)
                ? JSONDecoder().decode([String: TranslationSample].self, from: Data(contentsOf: cacheURL)) : [:]
            let replay = !cache.isEmpty
            var rows = ["sentence\tindex\tform\tentries\tstatus\taligned\tfinal\tcontext\tresult"]
            var eligible = 0, missing = 0, sampled = 0, tested = 0, remaining = 0
            let step = max(1, sentences.count / max(1, limit))
            for (number, sentence) in sentences.enumerated() {
                let words = WordForms.ranges(in: sentence)
                var unresolved: [(Int, String, ReadingVocabulary)] = []
                for (index, range) in words.enumerated() {
                    let form = String(sentence[range])
                    let word = try XCTUnwrap(vocabulary[WordForms.key(for: form)])
                    guard word.card.status != .learned, word.card.status != .ignored else { continue }
                    eligible += 1
                    if word.wordGloss(in: sentence, words: words, at: index) == nil {
                        unresolved.append((index, form, word))
                    }
                }
                guard !unresolved.isEmpty else { continue }
                missing += unresolved.count
                if !replay, sampled < limit, number >= sampled * step, cache[sentence] == nil {
                    let alignment = SentenceAlignment(sentence)
                    let response = try await session.translate(alignment.source)
                    cache[sentence] = TranslationSample(english: response.targetText,
                        aligned: response.attributedTargetText.map(alignment.glosses) ?? [:])
                }
                let sample = limit > 0 && (replay || sampled < limit) ? cache[sentence] : nil
                var recovered: [Int: String] = [:]
                if let sample {
                    recovered = SentenceAlignment.supplement(sample.aligned, sentence: sentence,
                                                             translation: sample.english, vocabulary: vocabulary)
                    sampled += 1
                    tested += unresolved.count
                }
                for (index, form, word) in unresolved {
                    let final = word.wordGloss(in: sentence, words: words, at: index, alignedGloss: recovered[index])
                    if sample != nil && final == nil { remaining += 1 }
                    let entries = word.meanings.map { $0.headword + "/" + $0.partOfSpeech }.joined(separator: "|")
                    let context = sentence.components(separatedBy: .whitespacesAndNewlines).joined(separator: " ")
                    let result: String
                    if sample == nil { result = "untested" }
                    else if let final {
                        if WordForms.key(for: final) == WordForms.key(for: form) { result = "unchanged" }
                        else { result = sample?.aligned[index] == nil ? "recovered" : "aligned" }
                    } else { result = "missing" }
                    let fields = [String(number), String(index), form, entries, word.card.status.rawValue,
                                  sample?.aligned[index] ?? "", final ?? "", context, result]
                    rows.append(fields.joined(separator: "\t"))
                }
            }
            if !replay, limit > 0 { try JSONEncoder().encode(cache).write(to: cacheURL, options: .atomic) }
            try rows.joined(separator: "\n").write(to: report.appendingPathExtension("audit.tsv"),
                                                  atomically: true, encoding: .utf8)
            print("AUDIT \(book.title) — \(missing)/\(eligible) missing before translation, " +
                  "\(remaining)/\(tested) still missing in \(sampled) sampled sentences")
        }
    }

    func testSuppliedEPUBs() async throws {
        guard let path = ProcessInfo.processInfo.environment["JLANG_TEST_EPUBS"] else {
            throw XCTSkip("Set JLANG_TEST_EPUBS to validate local EPUBs.")
        }
        let directory = try TestFixtures.makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let roots = try FileManager.default.contentsOfDirectory(
            at: URL(fileURLWithPath: path, isDirectory: true),
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ).filter { $0.pathExtension.lowercased() == "epub" }
        XCTAssertFalse(roots.isEmpty)
        let store = LibraryStore(directory: directory.appendingPathComponent("library"))
        for root in roots {
            let session = try await store.importBook(from: root)
            XCTAssertGreaterThan(session.book.sentenceCount, 100)
            XCTAssertTrue(session.book.chapters.allSatisfy { !$0.sentences.isEmpty })
            XCTAssertFalse(session.entry.title.isEmpty)
            let chapterIndex = session.book.chapters.count / 2
            let chapter = session.book.chapters[chapterIndex]
            let target = ReadingPosition(chapter: chapterIndex, sentence: chapter.sentences.count / 2)
            _ = try await store.move(to: target)
            let restarted = LibraryStore(directory: directory.appendingPathComponent("library"))
            let restored = try await restarted.resume()
            XCTAssertEqual(restored?.entry.position, target)
            XCTAssertEqual(restored?.book.chapters[target.chapter].sentences[target.sentence], chapter.sentences[target.sentence])
        }
        let books = try await store.books()
        XCTAssertEqual(books.count, roots.count)
    }
}
