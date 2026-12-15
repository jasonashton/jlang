"""Build the bundled Polish–English lookup index from Kaikki's Polish JSONL.gz."""

import argparse
from collections import defaultdict
import gzip
import json
from pathlib import Path
import re
import sqlite3
import unicodedata


def key(word):
    return unicodedata.normalize("NFC", word.strip().lower())


def build(source, output):
    entries = {}
    reflexive_glosses = {}
    spellings = defaultdict(set)
    indirect_forms = defaultdict(set)
    ignored_tags = {"table-tags", "no-table-tags", "inflection-template"}

    with gzip.open(source, "rt", encoding="utf-8") as records:
        for line in records:
            record = json.loads(line)
            word = record.get("word", "").strip()
            part = record.get("pos")
            if not word or not part or record.get("lang_code") != "pl":
                continue
            entry_key = (key(word), part)
            for sense in record.get("senses", []):
                if sense.get("form_of"):
                    for root in sense["form_of"]:
                        if root.get("word"):
                            indirect_forms[(key(root["word"]), part)].add(key(word))
                    continue
                if sense.get("alt_of") or "form-of" in sense.get("tags", []):
                    continue
                for gloss in sense.get("glosses", []):
                    gloss = " ".join(gloss.split())
                    gloss = re.split(r" \(| \[", gloss, maxsplit=1)[0].rstrip(" ,;")
                    if not gloss:
                        continue
                    headword, meanings = entries.setdefault(entry_key, (word, []))
                    if len(meanings) < 24 and gloss not in meanings:
                        meanings.append(gloss)
                    if part == "verb" and "reflexive" in sense.get("tags", []):
                        reflexive_glosses.setdefault(entry_key, gloss)

            if entry_key in entries:
                spellings[entry_key].add(key(word))
                for form in record.get("forms", []):
                    value = form.get("form", "").strip()
                    if value and value not in {"-", "—"} and not ignored_tags.intersection(form.get("tags", [])):
                        spellings[entry_key].add(key(value))

    output.parent.mkdir(parents=True, exist_ok=True)
    if output.exists():
        raise FileExistsError(output)
    with sqlite3.connect(output) as db:
        db.executescript("""
            CREATE TABLE entries (
                id INTEGER PRIMARY KEY,
                headword TEXT NOT NULL,
                part TEXT NOT NULL,
                gloss TEXT NOT NULL,
                reflexive_gloss TEXT
            );
            CREATE TABLE forms (
                spelling TEXT NOT NULL, entry_id INTEGER NOT NULL,
                PRIMARY KEY (spelling, entry_id)
            ) WITHOUT ROWID;
        """)
        for entry_id, (entry_key, (headword, meanings)) in enumerate(entries.items(), start=1):
            db.execute("INSERT INTO entries VALUES (?, ?, ?, ?, ?)", (
                entry_id, headword, entry_key[1], "\n".join(meanings), reflexive_glosses.get(entry_key),
            ))
            variants = spellings[entry_key] | indirect_forms[entry_key]
            db.executemany("INSERT INTO forms VALUES (?, ?)", ((spelling, entry_id) for spelling in sorted(variants)))
        db.execute("ANALYZE")
    print(f"Wrote {len(entries):,} entries to {output}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", type=Path)
    parser.add_argument("output", type=Path)
    args = parser.parse_args()
    build(args.source, args.output)
