import Foundation
import JlangReader
import XCTest
import Translation

final class SentenceAlignmentTests: XCTestCase {
    @available(macOS 26.4, iOS 26.4, *)
    func testInstalledTranslationCarriesWordIdentifiers() async throws {
        let source = Locale.Language(identifier: "pl")
        let target = Locale.Language(identifier: "en")
        let status = await LanguageAvailability().status(from: source, to: target)
        guard status == .installed else { throw XCTSkip("Polish–English translation is not installed") }
        let session = TranslationSession(installedSource: source, target: target)
        let alignment = SentenceAlignment("Idź przodem.")
        let response = try await session.translate(alignment.source)
        let translated = try XCTUnwrap(response.attributedTargetText)
        let glosses = alignment.glosses(in: translated)
        XCTAssertNotNil(glosses[1], "Missing alignment in \(translated)")
    }

    func testAmbiguousFormWhileSentenceTranslationIsUnavailable() {
        let word = ReadingVocabulary(card: WordCard(status: .learning),
                                     meanings: PolishDictionary.meanings(for: "przechodnie"))
        XCTAssertEqual(word.wordGloss(for: "przechodnie"), "passer-by")
        XCTAssertEqual(word.wordGloss(for: "Przechodnie"), "passer-by")
        XCTAssertEqual(word.wordGloss(for: "przechodnie", alignedGloss: "passersby"), "passersby")
        XCTAssertEqual(word.wordGloss(for: "przechodnie", alignedGloss: "transitive"), "transitive")
    }

    func testSentenceEvidenceNeedsOneUnclaimedWholeWordAndOneSourceOccurrence() {
        let word = ReadingVocabulary(card: WordCard(), meanings: PolishDictionary.meanings(for: "śmieci"))
        func recover(_ text: String, source: String = "Wyrzuć śmieci.", links: [Int: String] = [:]) -> String? {
            let result = SentenceAlignment.supplement(links, sentence: source, translation: text,
                                                      vocabulary: ["śmieci": word])
            return word.wordGloss(for: "śmieci", alignedGloss: result[1])
        }
        XCTAssertEqual(recover("Take out the garbage."), "garbage")
        XCTAssertEqual(recover("Take out the garbage.", links: [1: "rubbish"]), "rubbish")
        XCTAssertNil(recover("Take out the garbage.", links: [0: "garbage"]))
        XCTAssertNil(recover("Trash and garbage."))
        XCTAssertNil(recover("The garbage in the garbage bin."))
        XCTAssertNil(recover("Take out the garbage.", source: "Wyrzuć śmieci, śmieci."))
        XCTAssertNil(recover("Trashcan."))
    }

    func testCorpusCannotOverrideExactHeadwordOrChooseBetweenUnrelatedSenses() {
        let data = ReadingVocabulary(card: WordCard(), meanings: PolishDictionary.meanings(for: "dane"))
        XCTAssertNil(data.wordGloss(for: "dane"))
        XCTAssertEqual(data.wordGloss(for: "dane", alignedGloss: "data"), "data")
        let sameLemma = ReadingVocabulary(card: WordCard(), meanings: PolishDictionary.meanings(for: "piec"))
        XCTAssertNil(sameLemma.wordGloss(for: "piec"))
    }

    func testAdverbWithCompetingAdjectiveForm() {
        let form = "pośpiesznie"
        let word = ReadingVocabulary(card: WordCard(status: .learning), meanings: PolishDictionary.meanings(for: form))
        XCTAssertEqual(word.wordGloss(for: form), "hurriedly")
        XCTAssertEqual(word.wordGloss(for: form, alignedGloss: "down"), "hurriedly")
        for (spelling, gloss) in [("często", "often"), ("wygodnie", "comfortably"), ("nagle", "suddenly")] {
            let lookup = ReadingVocabulary(card: WordCard(), meanings: PolishDictionary.meanings(for: spelling))
            XCTAssertEqual(lookup.wordGloss(for: spelling), gloss)
        }
    }

    func testRepeatedWordsKeepTheirOwnTranslationsAfterReordering() {
        let alignment = SentenceAlignment("Razem, razem!")
        let attributes = alignment.source.runs.map(\.attributes)
        var target = AttributedString("Together, ", attributes: attributes[2])
        target += AttributedString("this time!", attributes: attributes[0])
        XCTAssertEqual(alignment.glosses(in: target), [0: "this time", 1: "Together"])
    }

    func testMissingSplitAndSentenceWideAttributesAreSkipped() throws {
        let alignment = SentenceAlignment("Idź przodem.")
        let attributes = try XCTUnwrap(alignment.source.runs.first?.attributes)
        XCTAssertEqual(alignment.glosses(in: AttributedString("Go ahead.")), [:])
        var split = AttributedString("Go", attributes: attributes)
        split += AttributedString(" right ")
        split += AttributedString("ahead", attributes: attributes)
        XCTAssertEqual(alignment.glosses(in: split), [:])
        let whole = AttributedString("Please go on ahead.", attributes: attributes)
        XCTAssertEqual(alignment.glosses(in: whole), [:])
    }

    func testIncompleteDictionaryAnalysisUsesAvailableSentenceMeaning() {
        let form = "rozgniewanego"
        let meanings = PolishDictionary.meanings(for: form)
        XCTAssertFalse(meanings.isEmpty)
        let word = ReadingVocabulary(card: WordCard(status: .learning), meanings: meanings)
        XCTAssertNil(word.wordGloss(for: form))
        XCTAssertEqual(word.wordGloss(for: form, alignedGloss: "angry"), "angry")
    }

    func testMissingDictionaryEntryCanUseSentenceMeaningWithoutSavingIt() {
        let word = ReadingVocabulary(card: WordCard(), meanings: [])
        XCTAssertNil(word.wordGloss(for: "przodem"))
        XCTAssertEqual(word.wordGloss(for: "przodem", alignedGloss: "ahead"), "ahead")
        XCTAssertTrue(word.card.meaning.isEmpty)
    }

    func testAlignmentResolvesAmbiguityAndPreservesReaderChoices() {
        let meanings = PolishDictionary.meanings(for: "przodem")
        var word = ReadingVocabulary(card: WordCard(), meanings: meanings)
        XCTAssertNil(word.wordGloss(for: "przodem"))
        XCTAssertEqual(word.wordGloss(for: "przodem", alignedGloss: "ahead"), "ahead")
        word.card.meaning = "in front"
        XCTAssertEqual(word.wordGloss(for: "przodem", alignedGloss: "ahead"), "in front")
        for status in [WordCard.Status.learned, .ignored] {
            word.card.status = status
            XCTAssertNil(word.wordGloss(for: "przodem", alignedGloss: "ahead"))
        }
        let dog = ReadingVocabulary(card: WordCard(), meanings: PolishDictionary.meanings(for: "psa"))
        XCTAssertEqual(dog.wordGloss(for: "psa", alignedGloss: "the dog"), "dog")
    }
}
