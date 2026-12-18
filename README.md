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

User data starts in `Application Support/jlang/`. After a restore, `Application Support/jlang-installation.json` selects the active and previous library directories. The active directory contains these files.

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

## Listening practice

Open Library → Study → Listening practice and choose a book. Each session samples up to five short passages from anywhere before your bookmark, including skipped pages. Finished books use the whole book. Listening keeps your place.

Play the Polish audio first. Your selected voice provider handles playback, so choosing ElevenLabs sends passage text to that service. Questions use Apple’s on-device Polish-to-English translation and English Foundation Models on iOS 26.4 or later. Enable Apple Intelligence and download both translation languages when prompted. The model generates three options and a supporting quote. A second session checks the shuffled choices. Generation can fail or make mistakes. Use “Question seems wrong” to exclude a result, or replay and read the Polish transcript without a question.

## Learning data

Settings → Data → Learning data controls the local journal. Collection starts enabled and retains events until cleared. Pausing or clearing the journal preserves your library, vocabulary, study totals and FSRS history. The journal lives in `telemetry/events.sqlite` under the active directory. It is excluded from system backup and included as JSONL in whole-app ZIPs. The app does not send these events to an analytics service.

Choose **Prepare export**, then **Share JSONL file** to save a copy. The file contains study times, book fingerprints, reading positions, possible grammatical forms, review state, and coded word and family identifiers. Treat it as private. To summarize it locally with Python 3, run `python3 Scripts/summarize_learning.py /path/to/export.jsonl`. See the [event format and interpretation](docs/specs/learning-telemetry.md#export-format) and [passive report guide](Scripts/learning-report.md) for details.

## Backup & Restore

In **Settings → Data → Backup & Restore**, choose **Export Backup** and then **Share or save ZIP** for a portable archive. For Personal Team builds, use `-xcconfig PersonalTeam.xcconfig` when building with Xcode’s command line. Choose **Choose Backup Folder** and select a private iCloud Drive folder to save immediately and once per local day while the app is open. **Back Up Now** saves another copy on demand. Keep the small `jlang-folder-*.txt` file in place. It helps prevent writes to a different folder with the same name. If access fails, use **Reconnect or Change Folder**. **Disconnect Folder** stops future saves without deleting existing files. A successful write only confirms that the folder accepted the ZIP. Verify its arrival in Finder.

In builds signed with the iCloud Documents capability, **Back Up Now** saves a dated ZIP under **iCloud Drive → jlang → Backups**. Automatic backups are opt-in and run daily while the app is active. jlang checks pending uploads and retries a reported upload failure after at least an hour. A handoff to Drive can precede upload. Check upload status and make sure the file is available in Finder before retiring the old phone. Retain an independent copy and remove unwanted generations in Files or Finder. Every archive includes the full library, so storage grows with each backup.

On a new installation choose **Restore a backup** from the empty library, or open Backup & Restore on an existing installation. Select the ZIP, inspect the preview and confirm replacement. A restore keeps one previous library on the device for switching back. The next restore replaces that rollback slot. If the active directory goes missing, jlang reopens the previous library when available. If the library selection is unreadable, jlang offers to restore a ZIP and preserves unidentified files. Restoring turns off automatic backup until you enable it again. A new installation may need downloaded voices and an ElevenLabs API key.

ZIP files are unencrypted. They contain the original books, parsed text, covers, reading progress, vocabulary, FSRS schedules and grades, study history, portable settings and learning events. They omit Keychain credentials, the local word hashing secret, cloud permissions and derived caches. Word hashes from before a restore remain in the history but new hashes start a separate series. Clearing local learning data does not erase existing ZIPs or the previous library. Only restore files you trust. Checksums detect damage, not authorship.

On the Mac, mark the folder **Keep Downloaded**. Run the following from the repository with one archive. The script verifies the journal checksum and reads only the manifest and learning events.

```sh
python3 Scripts/summarize_learning.py "/path/to/jlang-backup.zip"
```

For device builds, associate the iCloud Documents container `iCloud.com.jasonashton.jlang` with the app ID on the signing team. The target uses automatic signing. Verify Drive upload and retrieval on a signed device with iCloud Drive enabled under the same Apple Account as the Mac. Local ZIP export and import also work offline.
