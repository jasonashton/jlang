"""Build the bundled Polish–English lookup index from Kaikki and optional SGJP data."""

import argparse
from collections import defaultdict
import gzip
import json
from pathlib import Path
import re
import sqlite3
import unicodedata


SGJP_PARTS = {
    "subst": "noun", "depr": "noun",
    "adj": "adj", "adja": "adj", "adjp": "adj", "adjc": "adj",
    "adv": "adv", "num": "num", "numcol": "num",
    "ppron12": "pron", "ppron3": "pron", "siebie": "pron",
    "prep": "prep", "conj": "conj", "comp": "conj", "qub": "particle", "interj": "intj",
    "fin": "verb", "bedzie": "verb", "aglt": "verb", "praet": "verb",
    "impt": "verb", "imps": "verb", "inf": "verb", "pcon": "verb",
    "pant": "verb", "ger": "verb", "pact": "verb", "ppas": "verb",
}


def key(word):
    return unicodedata.normalize("NFC", word.strip().lower())


def index_sgjp(db, source, entry_ids):
    exact_spellings = {spelling for (spelling,) in db.execute("SELECT DISTINCT spelling FROM forms")}
    batch = set()
    unresolved = set()
    insert = "INSERT OR IGNORE INTO sgjp_forms (spelling, entry_id) VALUES (?, ?)"
    with gzip.open(source, "rt", encoding="utf-8") as records:
        dictionary_id = next(records).strip()
        if not dictionary_id.startswith("#!DICT-ID pl.sgjp.sgjp-"):
            raise ValueError(f"Expected an SGJP archive, received {dictionary_id!r}")
        for line in records:
            columns = line.rstrip("\n").split("\t")
            if len(columns) < 4 or line.startswith("#"):
                continue
            form, lemma, tag, name_type = columns[:4]
            part = SGJP_PARTS.get(tag.partition(":")[0])
            if part is None or name_type not in ("", "nazwa_pospolita"):
                continue
            spelling = key(form)
            if spelling in exact_spellings or not spelling:
                continue
            entry_id = entry_ids.get((key(lemma.partition(":")[0]), part))
            if entry_id is None:
                unresolved.add(spelling)
                continue
            batch.add((spelling, entry_id))
            if len(batch) >= 10_000:
                db.executemany(insert, sorted(batch))
                batch.clear()
    db.executemany(insert, sorted(batch))
    # A single surviving gloss can hide other readings that lack a Wiktionary entry.
    mapped_spellings = {spelling for (spelling,) in db.execute("SELECT DISTINCT spelling FROM sgjp_forms")}
    db.executemany("UPDATE sgjp_forms SET allows_inline = 0 WHERE spelling = ?",
                   ((spelling,) for spelling in sorted(mapped_spellings & unresolved)))
    db.execute("""
        UPDATE sgjp_forms SET allows_inline = 0
        WHERE spelling IN (SELECT spelling FROM sgjp_forms GROUP BY spelling HAVING count(*) > 3)
    """)
    count, = db.execute("SELECT count(*) FROM sgjp_forms").fetchone()
    print(f"Indexed {count:,} fallback mappings from {dictionary_id.removeprefix('#!DICT-ID ')}")


def build(source, output, sgjp):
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
            CREATE TABLE sgjp_forms (
                spelling TEXT NOT NULL, entry_id INTEGER NOT NULL, allows_inline INTEGER NOT NULL DEFAULT 1,
                PRIMARY KEY (spelling, entry_id)
            ) WITHOUT ROWID;
        """)
        for entry_id, (entry_key, (headword, meanings)) in enumerate(entries.items(), start=1):
            db.execute("INSERT INTO entries VALUES (?, ?, ?, ?, ?)", (
                entry_id, headword, entry_key[1], "\n".join(meanings), reflexive_glosses.get(entry_key),
            ))
            variants = spellings[entry_key] | indirect_forms[entry_key]
            db.executemany("INSERT INTO forms VALUES (?, ?)", ((spelling, entry_id) for spelling in sorted(variants)))
        if sgjp:
            index_sgjp(db, sgjp, {entry_key: entry_id for entry_id, entry_key in enumerate(entries, start=1)})
        db.execute("ANALYZE")
    print(f"Wrote {len(entries):,} entries to {output}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", type=Path)
    parser.add_argument("output", type=Path)
    parser.add_argument("--sgjp", type=Path, help="Path to the SGJP tab.gz archive")
    args = parser.parse_args()
    build(args.source, args.output, args.sgjp)
