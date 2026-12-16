"""Summarize one jlang JSONL export or whole-app ZIP without unpacking books."""
import argparse
from collections import Counter, defaultdict
from datetime import datetime, timezone, timedelta
import hashlib
import json
from pathlib import Path
from statistics import median
import zipfile


def week(row):
    zone = timezone(timedelta(minutes=row["offsetMinutes"]))
    return datetime.fromtimestamp(row["date"] / 1000, zone).strftime("%G-W%V")


def describe(samples):
    return {key: {"median": median(values), "n": len(values)}
            for key, values in samples.items() if values}


def rate(numerator, denominator):
    return round(numerator / denominator, 4) if denominator else None


class Group:
    """Counts are visits. Listening rates use completed first plays only."""

    def __init__(self):
        self.counts = Counter()
        self.times = defaultdict(list)

    def report(self):
        c = self.counts
        return {
            "counts": c,
            "visible_translation_rate": rate(c["translations"], c["completed"]),
            "translated_after_listening_rate": rate(c["translated_after_listening"], c["completed_first_listens"]),
            "confirmed_replay_before_text_rate": rate(c["replayed_before_text"], c["completed_first_listens"]),
            "seconds": describe(self.times),
        }


class Visit:
    def __init__(self, rows):
        self.rows = sorted(rows, key=lambda row: row["sequence"])
        self.indices = defaultdict(list)
        self.data = []
        for i, row in enumerate(self.rows):
            kind, data = next(iter(row["action"].items()))
            self.indices[kind].append(i)
            self.data.append(data)

    def first(self, kind):
        return self.data[self.indices[kind][0]] if self.indices[kind] else {}

    def matching(self, kind, key, value):
        return [i for i in self.indices[kind] if self.data[i][key] == value]

    def interrupted(self, start, end):
        gaps = (self.indices["idle"] + self.matching("scene", "active", False)
                + self.matching("context", "visible", False))
        return any(start <= i <= end for i in gaps)

    def seconds(self, start, end):
        return self.rows[end]["elapsed"] - self.rows[start]["elapsed"]


class ReadingWindow:
    """Restrict UI actions to the presentation. Snapshots and stop events can arrive late."""

    def __init__(self, v):
        self.start = v.indices["presentation"][0]
        exits = [i for i in v.indices["departure"] if i > self.start]
        self.end = exits[0] if exits else len(v.rows)
        self.completed = bool(exits and v.data[self.end]["reason"] in ("advance", "finish", "automatic"))
        self.interrupted = v.interrupted(self.start, self.end)

        def within(indices):
            return [i for i in indices if self.start < i < self.end]

        self.playback = within(v.indices["playback"])
        self.listens = [i for i in self.playback if v.data[i]["target"] == "listening"]
        self.translations = within(v.matching("translation", "state", "visible"))
        self.glosses = within(v.indices["gloss"])
        self.lookups = within(v.indices["lookup"])
        self.reveals = within(v.indices["reveal"])
        holds = within(v.matching("hold", "active", True))
        # Holding after a permanent reveal requests glosses on already-visible text.
        boundary = self.reveals[0] if self.reveals else self.end
        self.peeks = [i for i in holds if i < boundary] if v.first("presentation")["hidden"] else []
        self.help_at = self.translations + self.glosses + self.lookups + self.reveals + holds

    def audio_label(self, v):
        if self.listens:
            request = v.data[self.listens[0]]
            return request["provider"] + " / " + request["speed"]
        return " + ".join(sorted({v.data[i]["target"] for i in self.playback})) or "silent"


class History:
    def __init__(self):
        self.opportunities = Counter()
        self.visible = Counter()
        self.modes = defaultdict(set)
        self.ranges = defaultdict(set)
        self.visible_locations = set()

    def observe(self, p, tokens, window):
        book = (p["book"], p["chapter"])
        mode = p["mode"]
        location = (book, p["start"], p["end"], p["revision"])
        previous = self.modes[location]
        prior = previous - {mode}
        prior_visible = location in self.visible_locations
        keys = {t["key"] for t in tokens or []}
        self.opportunities.update(keys)
        if mode in ("Page", "Chapter"):
            self.ranges[book].add((p["start"], p["end"], mode))
        else:
            # Page and chapter revisions hash different text. Track overlap as
            # context only, without assuming every sentence was actually read.
            prior.update(m for a, b, m in self.ranges[book] if a <= p["start"] < b)
            if not p["hidden"] or window.peeks or window.reveals:
                self.visible_locations.add(location)
                self.visible.update(keys)
        encounter = "repeat" if mode in previous else "after_other_mode" if prior else "first"
        previous.add(mode)
        return encounter, tuple(sorted(prior)), prior_visible


def listening(visit, window):
    """Match lifecycle events to an individual request before comparing times."""
    result = Counter(temporary_text_access=int(bool(window.peeks)),
                     permanent_reveal=int(bool(window.reveals)))
    requests = window.listens
    end = window.end
    translations = window.translations
    if not requests:
        result["no_listening_request"] += 1
        return result
    request_index = {visit.data[i]["id"]: i for i in requests}
    states = {}
    for i in requests:
        states[visit.data[i]["id"]] = defaultdict(list)
    for i in visit.indices["audio"]:
        event = visit.data[i]
        if event["id"] in states and request_index[event["id"]] < i:
            if i >= end and event["state"] in ("started", "completed"):
                continue
            states[event["id"]][event["state"]].append(i)
    for play in states.values():
        result["failed_plays"] += int(bool(play["failed"] or play["missingVoice"]))
        result["stopped_plays"] += int(bool(play["stopped"] or play["cancelled"] or play["interrupted"]))
    first = states[visit.data[requests[0]]["id"]]
    if not first["completed"] or first["completed"][0] >= end:
        result["first_play_unconfirmed"] += 1
        return result
    finish = first["completed"][0]
    result["completed_first_listens"] += 1
    reveal = min([end] + window.peeks + window.reveals)
    result["held_before_completion"] = int(any(i < finish for i in window.peeks))
    result["revealed_before_completion"] = int(any(i < finish for i in window.reveals))
    result["text_before_completion"] += int(reveal < finish)
    if translations:
        shown = translations[0]
        if shown > finish:
            result["translated_after_listening"] += 1
        elif shown < requests[0] or (first["started"] and shown < first["started"][0]):
            result["translated_before_listening"] += 1
        elif first["started"]:
            result["translated_during_listening"] += 1
        else:
            result["translated_before_completion_unknown_start"] += 1

    # A completion establishes audible playback even when no start callback arrived.
    # A start alone doesn't establish that the learner heard the whole replay.
    for i in requests[1:]:
        if i <= finish:
            continue
        if i >= reveal:
            break
        result["replay_requested_before_text"] = 1
        replay = states[visit.data[i]["id"]]
        if any(i < j < reveal for j in replay["started"]):
            result["replay_started_before_text"] = 1
        if any(i < j < reveal for j in replay["completed"]):
            result["replay_completed_before_text"] = 1
    result["replayed_before_text"] = int(bool(result["replay_started_before_text"]
                                                or result["replay_completed_before_text"]))
    result["advanced_without_help"] += int(window.completed and not window.help_at and len(requests) == 1)
    return result


def familiarity(tokens):
    if not tokens:
        return "missing", "missing"
    length = "1-5" if len(tokens) <= 5 else "6-12" if len(tokens) <= 12 else "13+"
    outside = sum(t["status"] not in ("learned", "ignored") for t in tokens)
    bucket = "2+" if outside >= 2 else str(outside)
    if any(t["status"] == "ignored" for t in tokens):
        bucket += " + ignored"
    return length, bucket


def exposure_bucket(n):
    return "0" if n == 0 else "1-4" if n < 5 else "5+"


def review(v, counts, times, history, grades, reviews):
    prompt = v.first("prompt")
    start = v.indices["prompt"][0]
    counts["prompts"] += 1
    if not v.indices["graded"]:
        counts["ungraded"] += 1
        counts["ungraded_due" if prompt["due"] else "ungraded_browsing"] += 1
        return
    grade = v.first("graded")["grade"]
    counts[grade] += 1
    counts["graded"] += 1
    bucket = exposure_bucket(history.opportunities[prompt["key"]])
    visible = exposure_bucket(history.visible[prompt["key"]])
    grades[bucket][grade] += 1
    end = v.indices["graded"][0]
    reveal = v.indices["answerShown"][0] if v.indices["answerShown"] else None
    aided = any(start < i < (reveal if reveal is not None else end)
                for i in v.indices["reviewHelp"] + v.indices["playback"])
    group = (week(v.rows[start]), "due" if prompt["due"] else "not due",
             "aid recorded" if aided else "no recorded aid", bucket, visible)
    reviews[group][grade] += 1
    if reveal is None or not start < reveal < end or v.interrupted(start, end):
        counts["excluded_review_timing"] += 1
        return
    times["prompt_to_reveal"].append(v.seconds(start, reveal))
    times["reveal_to_grade"].append(v.seconds(reveal, end))


def summarize(events):
    visits = defaultdict(list)
    counts, positions = Counter(), Counter()
    history = History()
    groups, weekly = defaultdict(Group), defaultdict(Group)
    known, grades, reviews = defaultdict(Counter), defaultdict(Counter), defaultdict(Counter)
    times = defaultdict(list)
    sessions, ids = set(), set()
    coverage = Counter()
    modes, kinds = Counter(), Counter()
    for row in events:
        if row["version"] != 1:
            raise ValueError("Unsupported learning event version")
        if row["id"] in ids:
            coverage["duplicates"] += 1
            continue
        ids.add(row["id"])
        sessions.add(row["session"])
        kinds[next(iter(row["action"]))] += 1
        if row.get("visit"):
            visits[row["visit"]].append(row)
        else:
            coverage["without_visit"] += 1

    def visit_order(rows):
        anchor = next((r for r in rows if "presentation" in r["action"] or "prompt" in r["action"]), rows[0])
        return anchor["date"], anchor["sequence"]

    for rows in sorted(visits.values(), key=visit_order):
        v = Visit(rows)
        idx = v.indices
        requested = {v.data[i]["id"] for i in idx["playback"]}
        coverage["unmatched_audio_events"] += sum(v.data[i]["id"] not in requested for i in idx["audio"])
        if idx["prompt"]:
            review(v, counts, times, history, grades, reviews)
            continue
        if not idx["presentation"]:
            coverage["orphan_visits"] += 1
            continue
        window = ReadingWindow(v)
        start, end = window.start, window.end
        p = v.first("presentation")
        mode = p["mode"]
        modes[mode] += 1
        tokens = v.first("familiarity").get("tokens")
        encounter, prior, prior_visible = history.observe(p, tokens, window)
        counts["visits"] += 1
        counts["revisits"] += int(encounter == "repeat")
        counts["after_other_mode"] += int(encounter == "after_other_mode")
        if not window.completed:
            counts["incomplete_or_other_exit"] += 1
        if window.interrupted:
            counts["interrupted"] += 1
        if mode in ("Page", "Chapter"):
            continue

        length, bucket = familiarity(tokens)
        if not tokens:
            counts["missing_or_empty_snapshot"] += 1
        period = week(v.rows[start])
        audio = window.audio_label(v)
        key = (period, mode, p["book"], length, bucket, audio, encounter, prior, prior_visible)
        targets = [weekly[period, mode], groups[key]]
        visible = window.translations
        help_at = window.help_at
        if help_at:
            positions[f'{mode}/{p["book"]}/{p["chapter"]}/{p["start"]}'] += 1
        metrics = Counter(visits=1, interrupted=int(window.interrupted))
        durations = {}
        if help_at and not window.interrupted:
            durations["first_help"] = v.seconds(start, min(help_at))
        if p["hidden"]:
            metrics.update(listening(v, window))
        if window.completed:
            metrics["completed"] += 1
            metrics["translations"] += int(bool(visible))
            metrics["no_recorded_help"] += int(not help_at)
            metrics["gloss_only"] += int(bool(window.glosses) and not visible and not window.lookups
                                        and not window.peeks and not window.reveals)
            if mode == "Sentence" and tokens:
                # The study clock can span navigation. Clip intervals to this visit.
                active = sum(min(v.data[i]["seconds"], v.seconds(start, i))
                             for i in idx["study"] if start < i < end)
                if active > 0 and not window.playback and not window.interrupted:
                    durations["confirmed_study_per_word"] = active / len(tokens)
                    if not help_at:
                        durations["silent_unassisted_per_word"] = active / len(tokens)
                if bucket == "0":
                    counts["known_" + encounter] += 1
                    counts["translated_" + encounter] += int(bool(visible))
                    legacy = known[" / ".join((period, p["book"], length, audio, encounter))]
                    legacy.update(visits=1, translations=int(bool(visible)), gloss_only=metrics["gloss_only"])
                else:
                    counts["not_all_known"] += 1
        for target in targets:
            target.counts.update(metrics)
            for name, value in durations.items():
                target.times[name].append(value)
        for name, value in durations.items():
            if name != "first_help":
                times[name].append(value)
        counts.update({k: n for k, n in metrics.items() if k not in ("visits", "interrupted")})

    coverage.update(events=len(ids), sessions=len(sessions), presentations=counts["visits"],
                    prompts=counts["prompts"], graded=counts["graded"])
    return {
        "coverage": {**coverage, "by_mode": modes, "actions": kinds},
        "counts": counts, "known_sentence_groups": known,
        "weekly": [dict(week=w, mode=m, **g.report()) for (w, m), g in sorted(weekly.items())],
        "sentence_groups": [
            dict(week=w, mode=m, book=b, length=length, outside_known=bucket,
                 audio=a, encounter=e, prior_other_modes=list(prior), prior_visible_sentence=shown, **g.report())
            for (w, m, b, length, bucket, a, e, prior, shown), g in sorted(groups.items())],
        "seconds": describe(times),
        "repeated_help": {k: n for k, n in positions.most_common() if n > 1},
        "grades_by_prior_presentations": grades,
        "review_groups": [dict(week=w, due=d, help=h, prior_presentations=b, prior_visible_sentences=visible, grades=c)
                          for (w, d, h, b, visible), c in sorted(reviews.items())],
    }


def summarize_file(path):
    path = Path(path)
    if not zipfile.is_zipfile(path):
        with path.open(encoding="utf-8") as source:
            return summarize(json.loads(line) for line in source)
    with zipfile.ZipFile(path) as archive:
        journal = "Telemetry/events.jsonl"
        for name in ("manifest.json", journal):
            if archive.namelist().count(name) != 1:
                raise ValueError(f"Missing or duplicate {name}")
        manifest = json.loads(archive.read("manifest.json"))
        if manifest["version"] != 1:
            raise ValueError("Unsupported jlang backup version")
        digest = hashlib.sha256()

        def events():
            with archive.open(journal) as source:
                for line in source:
                    digest.update(line)
                    yield json.loads(line)

        result = summarize(events())
        if digest.hexdigest() != manifest["files"][journal]["sha256"]:
            raise ValueError("Learning history checksum mismatch")
        return result


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("export", type=Path)
    print(json.dumps(summarize_file(parser.parse_args().export), indent=2, sort_keys=True))
