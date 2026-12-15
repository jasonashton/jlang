"""Build the exact-form frequency index from the KWJP lowercase fiction CSV."""

import argparse
import csv
import gzip
from pathlib import Path
import sqlite3
import unicodedata


def build(source, output):
    if output.exists():
        raise FileExistsError(output)

    with gzip.open(source, "rt", encoding="utf-8-sig", newline="") as data:
        rows = csv.reader(data)
        header = next(rows)
        if header[:3] != ["", "freq", "ipm"]:
            raise ValueError("Expected KWJP exact-form data with frequency and per-million columns")

        with sqlite3.connect(output) as db:
            db.execute("""
                CREATE TABLE frequencies (
                    spelling TEXT PRIMARY KEY, per_million REAL NOT NULL CHECK (per_million > 0)
                ) WITHOUT ROWID
            """)
            db.executemany(
                "INSERT INTO frequencies VALUES (?, ?)",
                ((unicodedata.normalize("NFC", row[0].lower()), float(row[2])) for row in rows),
            )
            count, = db.execute("SELECT count(*) FROM frequencies").fetchone()
    print(f"Indexed {count:,} Polish forms")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", type=Path)
    parser.add_argument("output", type=Path)
    args = parser.parse_args()
    build(args.source, args.output)
