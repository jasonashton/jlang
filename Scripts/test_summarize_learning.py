import hashlib
import json
from pathlib import Path
import tempfile
import unittest
import zipfile

from Scripts.summarize_learning import summarize, summarize_file


def sentence(mode="Sentence", location=0):
    return ("presentation", dict(book="book", chapter=0, start=location, end=location + 1,
                                 revision="r", hidden=mode == "Listen & Reveal", mode=mode))


def tokens(*statuses):
    return ("familiarity", {"tokens": [dict(key="word", status=s) for s in statuses]})


def play(identifier, target="listening"):
    return ("playback", dict(id=identifier, target=target, provider="Apple", speed="Normal"))


def audio(identifier, state):
    return ("audio", dict(id=identifier, state=state))


def rows(*actions, visit="v", day=0):
    return [dict(id=f"{visit}-{i}", visit=visit, sequence=i, elapsed=i, version=1,
                 session="s", date=1736121600000 + day * 86400000, offsetMinutes=0,
                 action={kind: data}) for i, (kind, data) in enumerate(actions)]


LISTEN = sentence("Listen & Reveal")
START = [LISTEN, play("a"), audio("a", "started")]
FINISH = audio("a", "completed")
TRANSLATE = ("translation", {"state": "visible"})
ADVANCE = ("departure", {"reason": "advance"})
HOLD = ("hold", {"active": True})
REVEAL = ("reveal", {})
KNOWN = tokens("learned")
BREAK = ("scene", {"active": False})


class TelemetryTests(unittest.TestCase):
    def test_hold_is_first_help_and_not_an_unaided_advance(self):
        result = summarize(rows(*START, HOLD, ("hold", {"active": False}), FINISH, ADVANCE))
        self.assertEqual(result["weekly"][0]["seconds"]["first_help"], {"median": 3, "n": 1})
        self.assertEqual(result["counts"]["advanced_without_help"], 0)
        self.assertEqual(result["counts"]["text_before_completion"], 1)

    def test_visibility_relative_to_audio(self):
        for actions, phase in [
            ([LISTEN, play("a"), TRANSLATE, audio("a", "started"), FINISH], "before_listening"),
            ([*START, REVEAL, TRANSLATE, FINISH], "during_listening"),
            ([LISTEN, play("a"), TRANSLATE, FINISH], "before_completion_unknown_start"),
            ([*START, FINISH, TRANSLATE], "after_listening"),
        ]:
            with self.subTest(phase=phase):
                counts = summarize(rows(*actions, ADVANCE))["counts"]
                self.assertEqual(counts["translated_" + phase], 1)
                self.assertEqual(counts["translated_after_listening"], int(phase == "after_listening"))

    def test_only_listening_requests_count(self):
        result = summarize(rows(*START, FINISH, REVEAL, play("word", "word"),
                                audio("word", "failed"), audio("unknown", "stopped"), ADVANCE))
        self.assertEqual(result["counts"]["failed_plays"], 0)
        self.assertEqual(result["counts"]["stopped_plays"], 0)
        self.assertEqual(result["coverage"]["unmatched_audio_events"], 1)

    def test_replay_evidence_and_text_order(self):
        for events, started, completed in [
            ([audio("b", "failed")], 0, 0),
            ([audio("b", "stopped")], 0, 0),
            ([REVEAL, audio("b", "started")], 0, 0),
            ([audio("b", "started"), HOLD, audio("b", "completed")], 1, 0),
            ([audio("b", "completed")], 0, 1),
            ([audio("b", "started"), audio("b", "completed")], 1, 1),
        ]:
            with self.subTest(events=events):
                result = summarize(rows(*START, FINISH, play("b"), *events, ADVANCE))
                c = result["counts"]
                self.assertEqual(c["replay_requested_before_text"], 1)
                self.assertEqual(c["replay_started_before_text"], started)
                self.assertEqual(c["replay_completed_before_text"], completed)
                self.assertEqual(c["replayed_before_text"], int(started or completed))
                self.assertEqual(result["weekly"][0]["confirmed_replay_before_text_rate"], int(started or completed))

    def test_completion_after_departure_is_not_a_listen(self):
        result = summarize(rows(*START, ADVANCE, FINISH))
        self.assertEqual(result["counts"]["first_play_unconfirmed"], 1)
        self.assertIsNone(result["weekly"][0]["confirmed_replay_before_text_rate"])

    def test_mixed_familiarity_and_interrupted_timing(self):
        mixed = tokens("learning", *(["learned"] * 5))
        result = summarize(rows(sentence(), mixed, ("study", {"seconds": 9}), ADVANCE)
                           + rows(sentence(), mixed, BREAK, TRANSLATE, ("study", {"seconds": 1}),
                                  ADVANCE, visit="second", day=7))
        first, second = result["sentence_groups"]
        self.assertEqual((first["length"], first["outside_known"], first["encounter"]), ("6-12", "1", "first"))
        self.assertEqual(second["encounter"], "repeat")
        self.assertNotEqual(first["week"], second["week"])
        self.assertEqual([g["visible_translation_rate"] for g in result["weekly"]], [0, 1])
        self.assertEqual(first["seconds"]["silent_unassisted_per_word"]["median"], 2 / 6)
        self.assertEqual(second["seconds"], {})

    def test_missing_ignored_and_incomplete(self):
        result = summarize(rows(sentence(), ADVANCE) +
                           rows(sentence(location=1), tokens("ignored"), ADVANCE, visit="i") +
                           rows(sentence(location=2), tokens("learning", "unencountered"), visit="u"))
        groups = {g["outside_known"]: g for g in result["sentence_groups"]}
        self.assertEqual(set(groups), {"missing", "0 + ignored", "2+"})
        self.assertIsNone(groups["2+"]["visible_translation_rate"])
        self.assertEqual(result["counts"]["known_first"], 0)

    def test_prompt_uses_distinct_prior_visits_and_excludes_idle_time(self):
        prompt = ("prompt", dict(key="word", due=True))
        result = summarize(rows(sentence(), tokens(*(["learned"] * 6)), ADVANCE)
                           + rows(prompt, ("reviewHelp", {"kind": "example"}), BREAK,
                                  ("answerShown", {}), ("graded", {"grade": "recalled"}), visit="p"))
        self.assertEqual(result["grades_by_prior_presentations"]["1-4"]["recalled"], 1)
        self.assertEqual(result["review_groups"][0]["help"], "aid recorded")
        self.assertEqual(result["seconds"], {})

    def test_no_visits_duplicates_and_archive_integrity(self):
        scene = rows(BREAK, visit=None)
        result = summarize(scene + scene)
        self.assertEqual(result["coverage"]["events"], 1)
        self.assertEqual(result["coverage"]["duplicates"], 1)
        self.assertEqual(result["coverage"]["presentations"], 0)
        self.assertEqual(result["weekly"], [])
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "test.zip"
            payload = json.dumps(scene[0]).encode()
            name = "Telemetry/events.jsonl"
            for data in (payload, payload + b" "):
                with zipfile.ZipFile(path, "w") as archive:
                    archive.writestr(name, data)
                    digest = hashlib.sha256(payload).hexdigest()
                    archive.writestr("manifest.json", json.dumps(dict(version=1, files={name: dict(sha256=digest)})))
                if data == payload:
                    self.assertEqual(summarize_file(path), summarize(scene))
                else:
                    with self.assertRaisesRegex(ValueError, "checksum"):
                        summarize_file(path)

    def test_peeks_and_reveals_are_distinct_visit_counts(self):
        for events, peek, reveal in [([HOLD, HOLD], 1, 0), ([REVEAL, HOLD], 0, 1),
                                     ([HOLD, REVEAL], 1, 1)]:
            with self.subTest(events=events):
                result = summarize(rows(*START, *events, FINISH, ADVANCE))
                for c in [result["counts"], result["weekly"][0]["counts"], result["sentence_groups"][0]["counts"]]:
                    self.assertEqual((c["temporary_text_access"], c["permanent_reveal"]), (peek, reveal))
                    self.assertEqual((c["held_before_completion"], c["revealed_before_completion"]), (peek, reveal))
                self.assertNotIn("first_help", result["seconds"])

    def test_multiple_replays_count_once(self):
        for first in ("failed", "completed"):
            result = summarize(rows(*START, FINISH, play("b"), audio("b", first),
                                    play("c"), audio("c", "completed"), ADVANCE))
            self.assertEqual(result["counts"]["replayed_before_text"], 1)
            self.assertEqual(result["weekly"][0]["confirmed_replay_before_text_rate"], 1)

    def test_late_replay_and_text_do_not_extend_visit(self):
        for boundary in (REVEAL, HOLD):
            after = summarize(rows(*START, FINISH, boundary, play("b"), audio("b", "completed"), ADVANCE))
            self.assertEqual(after["counts"]["replay_requested_before_text"], 0)
            late = summarize(rows(play("early"), *START, FINISH, play("b"), ADVANCE,
                                  audio("b", "started"), audio("b", "completed"), boundary))
            self.assertEqual(late["counts"]["replayed_before_text"], 0)
            self.assertEqual(late["counts"]["replay_requested_before_text"], 1)
            self.assertEqual(late["counts"]["temporary_text_access"], 0)
            self.assertEqual(late["counts"]["permanent_reveal"], 0)
        stopped = summarize(rows(*START, FINISH, play("b"), ADVANCE, audio("b", "stopped")))
        self.assertEqual(stopped["counts"]["stopped_plays"], 1)

    def test_pace_and_gloss_use_only_in_visit_actions(self):
        study = ("study", {"seconds": 1})
        gloss = ("gloss", {"indices": [0]})
        silent = summarize(rows(play("early"), sentence(), KNOWN, study, study, ADVANCE,
                                play("late"), gloss, HOLD))
        self.assertEqual(silent["seconds"]["silent_unassisted_per_word"]["median"], 2)
        self.assertEqual(silent["counts"]["gloss_only"], 0)
        assisted = summarize(rows(sentence(), KNOWN, study, HOLD, ADVANCE))
        self.assertEqual(assisted["seconds"]["confirmed_study_per_word"]["median"], 1)
        self.assertNotIn("silent_unassisted_per_word", assisted["seconds"])
        self.assertEqual(assisted["counts"]["no_recorded_help"], 0)
        result = summarize(rows(sentence(), KNOWN, gloss, ADVANCE, ("lookup", {}), REVEAL))
        self.assertEqual(result["counts"]["gloss_only"], 1)
        for target in ("word", "sentence"):
            spoken = summarize(rows(sentence(), KNOWN, play("a", target), study, ADVANCE))
            self.assertEqual(spoken["seconds"], {})
            self.assertEqual(spoken["sentence_groups"][0]["audio"], target)

    def test_cross_mode_opportunities_and_visible_exposures(self):
        page = sentence("Page")
        page[1].update(end=8, revision="page")
        chapter = sentence("Chapter")
        chapter[1].update(end=25, revision="chapter")
        events = rows(page, KNOWN, ADVANCE, visit="page") + rows(chapter, ADVANCE, visit="chapter")
        events += rows(LISTEN, KNOWN, ADVANCE, visit="hidden")
        prompt = ("prompt", dict(key="word", due=True))
        grade = ("graded", dict(grade="recalled"))
        events += rows(prompt, ("answerShown", {}), grade, visit="review1")
        events += rows(sentence(), KNOWN, ADVANCE, visit="read", day=1)
        events += rows(sentence(), KNOWN, ADVANCE, visit="repeat", day=2)
        events += rows(prompt, ("answerShown", {}), grade, visit="review2", day=3)
        result = summarize(events)
        self.assertEqual(result["coverage"]["by_mode"]["Page"], 1)
        self.assertEqual(result["coverage"]["by_mode"]["Chapter"], 1)
        self.assertEqual(result["counts"]["visits"], 5)
        self.assertEqual(len(result["weekly"]), 2)
        reading = {g["encounter"]: g for g in result["sentence_groups"] if g["mode"] == "Sentence"}
        first = reading["after_other_mode"]
        self.assertEqual(first["prior_other_modes"], ["Chapter", "Listen & Reveal", "Page"])
        self.assertFalse(first["prior_visible_sentence"])
        self.assertTrue(reading["repeat"]["prior_visible_sentence"])
        self.assertEqual({g["prior_visible_sentences"] for g in result["review_groups"]}, {"0", "1-4"})
        self.assertEqual(result["grades_by_prior_presentations"]["1-4"]["recalled"], 2)

    def test_visible_listening_and_repeated_help_are_mode_specific(self):
        events = []
        for day, mode in enumerate(["Listen & Read", "Sentence", "Sentence"]):
            events += rows(sentence(mode), KNOWN, play(str(day)), TRANSLATE, ADVANCE, day=day, visit=str(day))
        result = summarize(reversed(events))
        self.assertEqual(result["repeated_help"], {"Sentence/book/0/0": 2})
        self.assertEqual(result["counts"]["completed_first_listens"], 0)
        self.assertEqual(result["counts"]["known_after_other_mode"], 1)
        self.assertEqual(result["counts"]["known_repeat"], 1)
        self.assertEqual(len(result["known_sentence_groups"]), 2)
        self.assertEqual(result["sentence_groups"][0]["encounter"], "first")

    def test_review_interruption_and_timing(self):
        prompt = ("prompt", dict(key="word", due=True))
        answer = ("answerShown", {})
        grade = ("graded", {"grade": "forgot"})
        for gap in [("idle", {"seconds": 70}), ("context", {"visible": False})]:
            result = summarize(rows(prompt, gap, answer, grade))
            self.assertEqual(result["seconds"], {})
            self.assertEqual(result["counts"]["excluded_review_timing"], 1)
        result = summarize(rows(prompt, answer, ("reviewHelp", {"kind": "example"}), grade)
                           + rows(prompt, visit="skip")
                           + rows(("prompt", dict(key="word", due=False)), visit="browse"))
        self.assertEqual(result["review_groups"][0]["help"], "no recorded aid")
        self.assertEqual(result["seconds"]["prompt_to_reveal"]["median"], 1)
        self.assertEqual(result["seconds"]["reveal_to_grade"]["median"], 2)
        self.assertEqual(result["counts"]["ungraded_due"], 1)
        self.assertEqual(result["counts"]["ungraded_browsing"], 1)

    def test_length_buckets_and_first_translation(self):
        long = tokens(*(["learned"] * 13))
        result = summarize(rows(sentence(), KNOWN, ADVANCE) +
                           rows(sentence(location=1), long, ADVANCE, visit="long"))
        self.assertEqual({g["length"] for g in result["sentence_groups"]}, {"1-5", "13+"})
        self.assertEqual(result["counts"]["known_first"], 2)
        listen = summarize(rows(LISTEN, TRANSLATE, play("a"), FINISH, TRANSLATE, ADVANCE))
        self.assertEqual(listen["counts"]["translated_before_listening"], 1)
        self.assertEqual(listen["counts"]["translated_after_listening"], 0)
        self.assertEqual(listen["weekly"][0]["translated_after_listening_rate"], 0)
