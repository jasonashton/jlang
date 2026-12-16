"""Index KWJP fiction headword counts for competing dictionary readings."""

import argparse
import csv
from collections import Counter
import gzip
import plistlib
from pathlib import Path
import sqlite3

from build_dictionary import SGJP_PARTS, key


def build(source, dictionary, output):
    if output.exists():
        raise FileExistsError(output)
    counts = Counter()
    with gzip.open(source, "rt", encoding="utf-8-sig", newline="") as data:
        rows = csv.reader(data)
        if next(rows)[:3] != ["", "", "freq"]:
            raise ValueError("Expected the KWJP lemma frequency list")
        for lemma, tag, count, *_ in rows:
            part = SGJP_PARTS.get(tag)
            if part in {"noun", "verb", "adj", "adv"}:
                counts[key(lemma), part] += int(float(count))

    with sqlite3.connect(dictionary.resolve().as_uri() + "?mode=ro", uri=True) as db:
        entries = db.execute("""
            SELECT DISTINCT headword, part FROM entries JOIN forms ON entries.id = forms.entry_id
            WHERE spelling IN (SELECT spelling FROM forms GROUP BY spelling HAVING count(*) = 2)
        """)
        rates = {f"{word}/{part}": counts[word, part] for word, part in entries if counts[word, part]}
    output.write_bytes(plistlib.dumps(rates, fmt=plistlib.FMT_BINARY))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", type=Path)
    parser.add_argument("dictionary", type=Path)
    parser.add_argument("output", type=Path)
    args = parser.parse_args()
    build(args.source, args.dictionary, args.output)
