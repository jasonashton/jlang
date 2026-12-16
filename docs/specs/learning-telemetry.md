# Learning telemetry

Local event collection, validation and export format.

## What we want to learn

Start with a question we cannot answer today. When a sentence contains only familiar Polish words, how often does the learner seek help, what kind, and at what point in the sentence or playback? Preserve enough detail to later investigate case endings, word order and who did what to whom. A reveal can mean curiosity, confirmation or confusion. Only an explicit comprehension task can tell us whether the learner got the roles right.

Collect the sequence of meaningful learning actions, including opportunities where no help was used. Keep normal reading uninterrupted. Defer exercises, proficiency scores, recommendations and a new dashboard until we can validate the data.

## 1. Add a local event journal and one complete reader path

Keep [study totals](../../Sources/JlangReader/Study/StudyHistoryStore.swift), [vocabulary](../../Sources/JlangReader/Vocabulary/VocabularyStore.swift) and [FSRS history](../../Sources/JlangReader/Review/VocabularyReview.swift) authoritative. Existing totals cannot reconstruct historical attempts. Start at a recorded collection date.

- Add a typed event model and a dedicated writer actor in JlangReader. Use a separate writable SQLite database under Application Support/jlang. The [dictionary connection](../../Sources/JlangReader/Persistence/SQLiteDatabase.swift) stays read-only. Index by session, content and time. Keep event-specific fields in a versioned payload.
- Assign an event UUID, schema version, app build, UTC time, local study day and offset, session ID, sequence and monotonic elapsed time at capture. Order before async dispatch. Use a new presentation ID per visit, including backtracking. Carry the originating ID through asynchronous work. Distinguish app sessions, reader visits and individual playbacks.
- First vertical slice — show a sentence, open a translation, dismiss it and advance. Emit presentation start, help requested, help visible, help hidden and presentation end. Also capture a visit with no requests. Reconstruct both after relaunch.
- Write small batches off the UI thread with unique event IDs for retry. Flush on navigation, background and session end. Bound the queue, count dropped events and surface storage failures in diagnostics. Leave interrupted visits incomplete, never infer success. Reading, study credit and reviews must still work if the journal is unavailable.
- Proposed defaults — collect locally from upgrade, retain until cleared, expose collection status, size, pause, delete and user-initiated JSONL export. Exclude the journal from cloud backup by default. Keep secrets, free-form notes, raw audio, translated text and book contents out of events. Use local content IDs and token positions. Derive grammar annotations locally while the book is available. After book removal, keep only previously captured features and opaque references. Explain that exports can reveal study routines.

## 2. Cover the learning interactions

| Surface and integration point | Capture |
| --- | --- |
| [App lifecycle](../../App/App/JlangApp.swift), [study timing](../../App/Stats/StudyModel.swift) | Foreground, interruption, return, modal coverage, idle intervals, study-day cutoff and changes to learning settings. Separate elapsed, active, audio, loading and help-visible intervals. Overlapping intervals must not double active time. |
| [Navigation](../../App/App/LibraryModel.swift), [reader](../../App/Reading/ReadingView.swift) | Book ID, parsed content revision, chapter and sentence range, page versus sentence, mode, initial text visibility, first visit versus revisit, advance, back, jump, close, finish, automatic advance and failed movement. Record a page as a range. Never assign its full duration to each sentence. |
| [Vocabulary at presentation](../../Sources/JlangReader/Library/LibraryStore.swift) | Snapshot token count and per-position status, prior encounters and prior review availability before crediting this passage. Retain repeated tokens. Distinguish Known, Learning, encountered, unseen, ignored and unavailable. Mark missing data explicitly. Keep the snapshot stable when the learner later edits a card. |
| [Translations](../../App/Reading/SentenceTranslator.swift), [reader controls](../../App/Reading/PaginatedReadingView.swift) | Temporary hold versus toggle, inline gloss versus full translation, Polish reveal, request, visible result, dismissal, unavailable, failure, cancellation, latency, token span and duration. Cached results count only when displayed. Prefetch and SwiftUI redraws are never learner actions. |
| [Word cards](../../App/Reading/WordCardView.swift), [library model](../../App/App/LibraryModel.swift) | Token position, card open and close, dictionary or inflection inspection, audio, meaning selection, committed status changes with old and new values, source surface, manual versus bulk import. Track a lookup even without a save. |
| [Speech](../../App/Audio/PolishSpeech.swift), [chapter playback](../../App/Audio/ChapterAudioController.swift) | Playback ID, word/sentence/chapter/review target, provider, voice ID, rate, manual versus automatic trigger, request, actual start where observable, pause, resume, completion, stop reason, failure category and replay. Track text visibility changes during playback. Keep unknown start times unknown. Exclude voice previews from practice. |
| [Review](../../App/Review/WordReviewView.swift) | Prompt presented, example and audio use, time to reveal, reveal to grade, skip or abandon, and committed review event ID. Link to existing grades, due dates and scheduler states. Keep failed saves and repeated taps out of graded totals. |

For later assessments, reserve a distinct attempt ID, item version, modality, tested relationship, cue, word order, first response, response time, confidence, help sequence and assisted response. A reading visit never becomes a graded attempt. Version derived grammatical analyses separately and flag ambiguous parses.

## 3. Validate the data before building on it

Deliver a local export with schema documentation and a reproducible summary of these first questions.

- Of completed first visits in visible sentence mode with every token explicitly Known at entry, how many displayed a full translation? Show numerator, denominator and excluded visits. Split by sentence length, book, audio use and week. Show gloss-only and repeat visits separately.
- Of hidden-text listening visits with a completed first play, how many replayed before revealing, revealed during playback, translated or advanced without help? Preserve action order. Report stopped and failed plays separately. These actions can overlap.
- Which sentence positions repeatedly attract help despite familiar vocabulary? Link back to source locally for inspection. Use these as candidates for fresh role-comprehension tests.
- How do active time per word, time to first help and later review outcomes vary with prior exposure? Compare similar materials and modes. Report sample sizes and missing data. Avoid causal claims.

**Acceptance checks**

1. With a fake clock and temporary database, verify event order, duplicate retries, interrupted visits, time-zone and study-day changes, schema upgrade, storage failure, pause, purge and export. Check exported fields against an allowlist.
2. Replay scripted sessions covering fast swipes, backtracking, redraws, cached and failed translations, hold release before completion, overlapping speech, late callbacks, backgrounding, page turns, abandoned reviews and grading retries. Assert exact summary counts and unchanged study totals and FSRS state with collection on and off.
3. Run `swift test` and build the iOS simulator target. Verify translation visibility on a physical iPhone because the simulator disables translation. Measure write latency, UI responsiveness and bytes per hour during a representative reading session. Check that a relaunch preserves committed events and a cleared journal stays empty.
4. Inspect an exported real session against a manual walkthrough before trusting trends. Only then choose which comprehension tests to add.

## Export format

Version 1 exports one JSON object per line in journal insertion order. [LearningEvent](../../Sources/JlangReader/Telemetry/LearningEvent.swift) defines the fields and [the summary script](../../Scripts/summarize_learning.py) reads them. Each object has a unique `id`, app-process `session`, increasing `sequence`, `build`, `version`, UTC `date` in milliseconds since 1970, `offsetMinutes`, `studyDay` as YYYYMMDD, monotonic `elapsed` seconds since session start, optional `visit`, and `action`. An action is an object with one key, for example `{"translation":{"state":"visible"}}`. Use IDs to join asynchronous results even if they arrive after departure. A crash can lose an uncommitted batch.

- A presentation uses an EPUB fingerprint, zero-based chapter and half-open sentence range. A familiarity snapshot stores tokens in order, including repeats. Status `learned` means Known. Missing snapshots are unavailable. Scrollable chapters have no inferred vocabulary exposure. A hold temporarily shows text in hidden listening mode. Gloss indices are zero-based across the rendered text block. Lookup indices are relative to their sentence. Word and voice keys are keyed hashes using a per-install random key rotated on clear. Text and audio are never copied into the journal.
- A playback request and its lifecycle events share a playback ID. A request alone does not establish that audio played. A review prompt and its aids share a visit. A successful grade carries the existing FSRS event UUID. Unanswered prompts include browsing. Study events report confirmed intervals in seconds. Idle events represent discarded gaps beyond the study clock threshold. Modal, scene, audio and help spans can overlap.
- Summaries count the first observed presentation of each location and revision, then revisits. Completion means forward advance, automatic advance or finish. A full translation counts only on visible result. Listening metrics require a completed first listening playback. Counts can overlap and absent counters mean zero. Group labels include local calendar week, book, length, audio request and repeat status. Review exposure buckets count preceding visits with matching token keys in this export. They cannot recover activity from before collection or during pauses.
- The app prepares a temporary copy for sharing. Leaving the data screen removes that copy. Clearing cannot retract an export saved elsewhere. The dropped-event count is process-local. This journal measures behavior. Grammatical annotations, comprehension assessments and automatic interventions remain future work.
