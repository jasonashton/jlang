# jlang

jlang supports learning Polish through reading, listening, and tracking vocabulary.

## Reading modes

**Sentence mode**

A reading mode that presents one sentence at a time with optional sentence translation, Polish audio, and chapter autoplay.

**Listen & Read**

A sentence-by-sentence reading mode that automatically plays Polish audio for each sentence while displaying the Polish text.

**Listen & Reveal**

A sentence-by-sentence listening mode that automatically plays Polish audio while blurring the text until the learner taps to reveal it (or holds to preview inline word glosses).

**Page mode**

A paginated reading mode that fits as many sentences as possible onto the current viewport.

**Chapter mode**

A continuously scrolling reading mode that displays a full chapter paragraph by paragraph.

## Language & vocabulary

**Word gloss**

A short meaning for a word as used in the sentence being read, shown inline while holding on the reading surface.

**Sentence translation**

A rendering of the entire sentence in the learner’s translation language (English).

**Sentence alignment**

Mapping word occurrences in a Polish sentence onto translated spans produced by on-device translation so ambiguous or missing dictionary entries can still show an inline **Word gloss**.

**Word form**

The form of a word as it appears in a sentence. For example, *pies* and *psa* are different forms of the same Polish word. jlang tracks vocabulary per inflected word form.

**Dictionary entry**

An underlying word and its related **Word forms**, listed under a headword such as *pies*.

**Encounter**

An occurrence of a **Word form** presented to the learner while reading.

**Unencountered word**

A **Word form** with no recorded **Encounter** or learner-set status.

**Learning word**

A **Word form** the learner has marked for continued study. Displayed with a thick accent underline while reading.

**Known word**

A **Word form** the learner has marked as Known (stored internally as status `.learned`). In the interface both origins show as Known, while on the reading page they are distinguished by how the learner reached Known:

- **Learned through study** (`wasLearning == true` / `KnownOrigin.learnedThroughStudy`): a **Word form** that was previously marked **Learning** and later marked Known. Shown on the reading page with a dotted accent underline.
- **Already known** (`KnownOrigin.alreadyKnown`): a previously unencountered or unmarked **Word form** marked Known right away because the learner already knew it or found it obvious. Shown unmarked on the reading page.

**Ignored word**

A **Word form** the learner excludes from vocabulary practice, known-word coverage, and review, often because it is a proper name or outside Polish.

**Word card**

The vocabulary details for a **Word form**, including its saved optional custom meaning, status, source sentence, and dictionary entries.

**Importance**

A ranking score for **Word forms** combining how often the learner has seen the form while reading, how often it appears across their imported library, and its frequency per million words in Polish fiction (KWJP).

**Book vocabulary coverage**

The percentage of non-ignored **Word form** occurrences in a book (local or from **Wolne Lektury**) that the learner has marked as **Known words**.

**Wolne Lektury**

The free Polish public-domain library catalog browsable directly inside jlang for filtering, checking **Book vocabulary coverage**, and importing EPUBs.

**Imported phrase**

A multiword expression imported from LingQ with its meaning and known status. (Creating new saved phrases directly in-app is planned for later.)

## Study, pace & review

**Words read**

The word occurrences in passages the learner completes, including rereads.

**Reading pace**

Timed words-per-minute speed measured during silent Sentence and Page reading, used to estimate reading time remaining in the current chapter and book.

**Words added**

Word forms saved for study for the first time by marking them **Learning** or saving a custom meaning.

**Words learned**

Word forms previously saved for study that the learner marks **Known** for the first time after saving them.

**New known words**

Word forms the learner marks **Known** for the first time, either directly or after studying them.

**Active day**

A local calendar day on which the learner records study time, reads words, or makes new vocabulary progress.

**Study day**

The period between consecutive occurrences of the learner’s daily cutoff (**Study day ends**). It is named after the date on which it starts.

**Vocabulary review**

A scheduled FSRS-6 attempt to recall the meaning of a **Word form** and grade the result (**Forgot** → Again, **Recalled** → Good).

**Review schedule**

The due time and replayable review history for a **Word form** in vocabulary review. A learner can mark the form as a **Known word** and continue reviewing it as scheduled.

**Active study time**

Time spent reading or doing **Vocabulary reviews** in the foreground, confirmed by interactions close enough together to show continued study.

**Daily study goal**

The amount of active study time the learner aims to complete to earn streak credit for the day.

**Current streak**

Consecutive days with earned streak credit through today or yesterday.

**Polish audio**

On-demand or automatic Polish text-to-speech playback for words and sentences, powered by either Apple’s system voices or a user-configured ElevenLabs voice.

## Backup and restore

**Backup**

A dated ZIP containing the learner’s library, vocabulary, reviews, study progress, preferences and learning history.

**Restore**

Replacement of local jlang data with the contents of a verified **Backup**. The previous library stays available until the next restore.
