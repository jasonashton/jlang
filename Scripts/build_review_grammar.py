"""Build review grammar from SGJP analyses linked to bundled dictionary entries."""

import argparse
import gzip
from pathlib import Path
import sqlite3

from build_dictionary import SGJP_PARTS, key


def build(dictionary, source, output):
    if output.exists():
        raise FileExistsError(output)
    with sqlite3.connect(dictionary.resolve().as_uri() + "?mode=ro", uri=True) as base:
        entries = {(key(lemma), part): entry for entry, lemma, part in
                   base.execute("SELECT id, headword, part FROM entries")}
    with sqlite3.connect(output) as db, gzip.open(source, "rt", encoding="utf-8") as records:
        if not next(records).startswith("#!DICT-ID pl.sgjp.sgjp-"):
            raise ValueError("Expected an SGJP archive")
        db.executescript("""
            CREATE TABLE tags (id INTEGER PRIMARY KEY, value TEXT NOT NULL);
            CREATE TABLE analyses (
                entry_id INTEGER NOT NULL, spelling TEXT NOT NULL, tag_id INTEGER NOT NULL,
                PRIMARY KEY (entry_id, spelling, tag_id)
            ) WITHOUT ROWID;
        """)
        tags = {}
        batch = []
        insert = "INSERT OR IGNORE INTO analyses VALUES (?, ?, ?)"
        for line in records:
            columns = line.rstrip("\r\n").split("\t")
            if len(columns) < 4 or line.startswith("#"):
                continue
            spelling, lemma, tag, name_type = columns[:4]
            part = SGJP_PARTS.get(tag.partition(":")[0])
            if part not in {"noun", "verb", "adj", "adv", "num", "pron"} or name_type not in ("", "nazwa_pospolita"):
                continue
            entry = entries.get((key(lemma.partition(":")[0]), part))
            if entry is None:
                continue
            tag_id = tags.setdefault(tag, len(tags) + 1)
            batch.append((entry, key(spelling), tag_id))
            if len(batch) >= 20_000:
                db.executemany(insert, batch)
                batch.clear()
        db.executemany(insert, batch)
        db.executemany("INSERT INTO tags VALUES (?, ?)", ((number, tag) for tag, number in tags.items()))
        db.commit()
        db.execute("VACUUM")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("dictionary", type=Path)
    parser.add_argument("sgjp", type=Path)
    parser.add_argument("output", type=Path)
    args = parser.parse_args()
    build(args.dictionary, args.sgjp, args.output)
