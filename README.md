# jlang

An iOS app and Swift package for learning Polish through reading EPUB books, tracking word-form vocabulary, listening to Polish audio, and reviewing words with FSRS-6 spaced repetition.

## Project layout

- **`Sources/JlangReader/`** — Core Swift package (`iOS 17+`, `macOS 14+`), testable via `swift test`:
  - `Library/` — `Book`, `EPUB` parser, `BookCatalogStore`, `BookMetadataLookup` (Open Library), and the `LibraryStore` actor coordinator.
  - `Vocabulary/` — `WordCard`, `WordForms`, `ReadingVocabulary`, `VocabularyStore`, `LingQImport`, `BookVocabularyCoverage`, and `BookCoverageStore`.
  - `Language/` — `PolishDictionary`, `PolishFictionFrequency`, and `SentenceAlignment` (Apple Translation inline gloss alignment).
  - `Review/` — FSRS-6 `VocabularyReview` models and `VocabularyReviewStore`.
  - `Study/` — `StudyClock`, `StudyDayEnd`, `ActiveStudyHistory`, `StudyHistoryStore`, `StudyStatistics`, and `ReadingTimeEstimate`.
  - `Catalog/` — `WolneLektury` catalog client and `WolneLekturyLabels`.
  - `Audio/` — `ElevenLabsClient` HTTP client and error handling.
  - `Persistence/` — `SQLiteDatabase` (reusable read-only connections) and `JSONFileStore` (atomic JSON persistence).
  - `Utilities/` — `DataTransport`, `PaginationSearch`, whitespace/Polish search helpers, and `runDetached`.
  - `Dictionary/` — Bundled Polish dictionary, grammar, and fiction-frequency assets (see [NOTICE.txt](Sources/JlangReader/Dictionary/NOTICE.txt)).
- **`App/`** — SwiftUI iOS app organized by feature (`App/`, `Design/`, `Library/`, `Reading/`, `Vocabulary/`, `Review/`, `WolneLektury/`, `Audio/`, `Stats/`, `Settings/`), linked to `jlang.xcodeproj` via Xcode synchronized folders.
- **`Tests/JlangReaderTests/`** — Unit tests covering EPUB parsing, library storage and migrations, vocabulary, gloss alignment, book coverage, LingQ import, active study, FSRS review, Open Library lookup, Wolne Lektury, and ElevenLabs.
- **`Scripts/`** — Python scripts to rebuild the bundled SQLite and plist dictionary assets (see [Scripts/README.md](Scripts/README.md)).
- **`docs/` & `GLOSSARY.md`** — Domain glossary ([GLOSSARY.md](GLOSSARY.md)), feature specs ([docs/specs/](docs/specs/)), and research notes ([docs/research/](docs/research/)).

## Building and testing

Run the core package test suite (macOS):

```bash
swift test
```

Build the iOS app for Simulator:

```bash
xcodebuild -project jlang.xcodeproj -scheme jlang -destination 'generic/platform=iOS Simulator' build
```

Optional local EPUB audits (skipped by default):

```bash
JLANG_TEST_EPUBS=/path/to/epubs swift test --filter GlossAuditTests
JLANG_GLOSS_AUDIT=/path/to/epubs JLANG_GLOSS_OUTPUT=/tmp/gloss-audit swift test --filter GlossAuditTests
```

## On-device storage

User data lives in `Application Support/jlang/`:

- `library.json` — Imported book metadata and current reading positions.
- `study-activity.json` — Reading word/sentence totals, reading pace, encountered word counts, and carried-over LingQ streak.
- `active-study.json` — Daily active study time, goal, and study-day cutoff.
- `word-cards.json` — Saved word forms, meanings, statuses, learning milestones, and source sentences.
- `vocabulary-reviews.json` — FSRS-6 review schedules and replayable event logs.
- `book-vocabulary-coverage-v1.json` — Cached known-word percentages per book.
- `wolne-lektury-word-frequencies/` — Cached exact-form frequency maps for checked Wolne Lektury titles.
- `<book-id>/` — Archived `original.epub`, parsed `text.json`, `cover`, and cached `word-frequencies-v1.json`.

## Third-party data and licenses

- **Wiktionary (via Kaikki)** — CC BY-SA 4.0
- **SGJP (Grammatical Dictionary of Polish)** — BSD-style license
- **KWJP (Corpus of Contemporary Polish)** — CC BY 4.0
- **swift-fsrs** — MIT ([Sources/JlangReader/Licenses/swift-fsrs.txt](Sources/JlangReader/Licenses/swift-fsrs.txt))
- **ZIPFoundation** — MIT

Full attribution and dataset checksums are recorded in [Sources/JlangReader/Dictionary/NOTICE.txt](Sources/JlangReader/Dictionary/NOTICE.txt).
