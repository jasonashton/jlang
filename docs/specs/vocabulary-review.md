# Vocabulary review

[GitHub tracking issue](https://github.com/jasonashton/jlang/issues/12) · [Spaced-repetition research](../research/spaced-repetition.md)

## Problem

jlang tracks which Polish words the learner encounters and marks Learning or Known. The learner wants a short daily review session that prioritizes useful words and revisits them as recall changes.

## User experience

- Open **Review** to start a session or browse enrolled words. The list shows each word’s vocabulary status and next review date, with a **Mark Known** action.
- Work through due cards first. When those are cleared, jlang offers up to five new cards per study day by default. The limit is adjustable in Settings. Multiple sessions share that day’s budget, and unused places expire at the cutoff.
- Draw new cards from eligible Learning words in descending Importance, including LingQ imports. Use a dictionary meaning when the learner has supplied no custom meaning. Prefer the sentence where the learner saved the word. Otherwise, look for the exact form in the imported books. When the intended headword or meaning is ambiguous, defer automatic enrollment until the learner selects from the dictionary senses.
- Show the exact Polish word form, its dictionary headword when identified, and a book sentence when available. Offer on-demand Polish audio for the word and available sentence. Reveal the meaning after the recall attempt, then allow **Forgot** or **Recalled**.
- **Mark Known** updates vocabulary status and its normal stats. The enrolled card retains its history and next due date and reappears when due. A review grade updates the schedule. Known status changes through the learner’s vocabulary actions.
- Credit confirmed active review time toward the existing daily study goal and streak, using the configured **Study day ends** cutoff.

## Scheduling and storage

- Use pinned Swift FSRS-6 with explicit default weights and 90% desired retention. Start with 1-minute and 10-minute learning steps and a 10-minute relearning step. Use the scheduler’s timestamp policy for due times and jlang’s local cutoff for admission and study credit.
- Link each scheduled card to a stable word form and meaning. Persist each grade and resulting state atomically with a stable event identifier. Store the grade, review time, scheduler configuration, and resulting due time for replay and later calibration.
- Map **Forgot** to Again and **Recalled** to Good.

## Build order and acceptance checks

1. **Review one real word.** Prove reveal, grading, a saved due date, and persistence after relaunch. Exercise the public review store from Swift tests with a fixed clock and independently sourced scheduler fixtures.
2. **Study a daily queue and browse enrolled words.** Builds on the first slice. Verify Importance ordering, due reviews getting priority, one budget across sessions, and no accrued new cards after days away. Mark an enrolled word Known from the list and verify it still appears when due with its prior history. Verify a failed recall leaves its vocabulary status Known.
3. **Show book context and play Polish audio.** Builds on the daily queue. Verify saved-sentence preference, exact-form search, cards without context, and deferral of ambiguous candidates. Check reveal, grading, and audio on iPhone.
4. **Count active review time toward the streak.** Builds on the daily queue. Verify reading and review time contribute to the same goal, idle time earns zero credit, and confirmed time across the cutoff is split correctly.
