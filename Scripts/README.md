# Dictionary & Frequency Build Scripts

These Python 3 scripts (standard library only) regenerate the bundled data files in `Sources/JlangReader/Dictionary/`. Exact upstream URLs, release versions, and SHA-256 checksums are documented in [../Sources/JlangReader/Dictionary/NOTICE.txt](../Sources/JlangReader/Dictionary/NOTICE.txt).

All scripts refuse to overwrite an existing output file (`FileExistsError`), so write to a fresh path or remove the previous artifact first.

## 1. Main dictionary (`Polish.sqlite`)

Builds the Wiktionary (Kaikki) + SGJP fallback lookup database:

```bash
python3 Scripts/build_dictionary.py \
  kaikki.org-dictionary-Polish.jsonl.gz \
  Sources/JlangReader/Dictionary/Polish.sqlite \
  --sgjp sgjp-20261213.tab.gz
```

## 2. Review grammar (`PolishGrammar.sqlite`)

Indexes SGJP grammatical tags linked to `Polish.sqlite` entry IDs:

```bash
python3 Scripts/build_review_grammar.py \
  Sources/JlangReader/Dictionary/Polish.sqlite \
  sgjp-20261213.tab.gz \
  Sources/JlangReader/Dictionary/PolishGrammar.sqlite
```

## 3. Exact-form fiction frequencies (`PolishFictionFrequency.sqlite`)

Indexes KWJP lowercase fiction per-million frequencies:

```bash
python3 Scripts/build_fiction_frequency.py \
  kwjp100-slowa-orth_lc-fikcja.csv.gz \
  Sources/JlangReader/Dictionary/PolishFictionFrequency.sqlite
```

## 4. Ambiguous-gloss lemma prior (`GlossFrequencies.plist`)

Aggregates KWJP fiction lemma counts for competing dictionary readings in `Polish.sqlite`:

```bash
python3 Scripts/build_gloss_frequencies.py \
  kwjp100-slowa-lemma-fikcja.csv.gz \
  Sources/JlangReader/Dictionary/Polish.sqlite \
  Sources/JlangReader/Dictionary/GlossFrequencies.plist
```
