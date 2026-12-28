# Dictio Editorial Quality Benchmark Data

This directory holds the fixed, version-controlled evaluation set and representative search queries used by `core/examples/quality.rs` and `scripts/check-quality.sh` to benchmark a `.dictio` pack and compare editions.

The anchor expectations were drafted with model assistance. Treat these as regression checks. A failed keyword or part-of-speech check requires reviewing the dictionary article.

## Evaluation Set Design (~1,765 unique headwords)

Editorial anchors and machine-selected samples are stored separately and reported separately (`source=anchor` vs `source=machine`) so curated editorial checks never obscure broader population behavior.

| File | Provenance | Count | Purpose |
| --- | --- | --- | --- |
| `anchors.tsv` | `source=anchor` | 715 | Explicit anchors across 10 categories: `common`, `polyseme`, `technical`, `historic`, `sensitive`, `variant`, `everyday`, `slang`, `phrase`, `inflection`. Encodes testable opening expectations (`expect_pos`, `expect_any`, `forbid_any`) for curated editorial quality assertions. |
| `sampled.tsv` | `source=machine` | 1,050 | Deterministically rank-stratified sample drawn from edition `2026-10-30`, excluding `anchors.tsv`. Strata: `rank_top`, `rank_high`, `rank_mid`, `rank_low`, `rank_tail`, `phrase_sample`, `labeled_sample`, `alias_sample`. |
| `queries.tsv` | `source=anchor` | 105 | Representative `Pack::suggest` and `Pack::resolve` checks covering exact/case ranking, prefix typing, diacritics/punctuation folding, inflections, typos, wildcards, sensitive/crude demotion, and selected-text resolution. |

## Usage

Run directly via Cargo (set `CARGO_TARGET_DIR` if isolating build artifacts):

```sh
# Evaluate one pack (full-pack structural scan + eval set + queries)
cargo run --profile builder --example quality -p dictio-core -- \
  eval build/en.dictio

# Compare an old edition against a new edition
cargo run --profile builder --example quality -p dictio-core -- \
  compare build/old.dictio build/new.dictio --limit 25

# Emit compact capped JSON for automation (never commit large generated files)
cargo run --profile builder --example quality -p dictio-core -- \
  compare build/old.dictio build/new.dictio --format json --out /tmp/quality-diff.json

# Spot-check specific words
cargo run --profile builder --example quality -p dictio-core -- \
  inspect build/en.dictio tell run\ out democracy pussy

# Deterministically regenerate sampled.tsv from a reference pack
cargo run --profile builder --example quality -p dictio-core -- \
  sample build/en.dictio --data data/quality --count 1050 --out data/quality/sampled.tsv
```

Or use the convenience wrapper:

```sh
scripts/check-quality.sh eval build/en.dictio
scripts/check-quality.sh compare build/old.dictio build/new.dictio
```

## Preview Format Compatibility

`quality.rs` validates `Pack::record(id).preview()` against the single-TAB invariant across both preview generations:

- **Original format**: non-alias `pos1, pos2\tmeaning`; alias `\trelation` (e.g. `\tsimple past of go`).
- **New format**: non-alias `pos\tmeaning` (single opening POS); alias `relation\tmeaning` (e.g. `simple past of go\tTo move...`).

Unresolved and ambiguous aliases keep their relationship on the right. A word with an independent article can also show a form relationship on the left. The `@alias` checks distinguish a redirect from an independent entry even if the previews agree.

For forms with their own articles, require the opening part of speech and check the relationship and meaning separately. For example, `ran` must open as a verb, with `gloss:past of run;preview:move quickly`. The first check reads the article’s opening definition. The second reads only the meaning shown in results. This catches a preview that simply repeats the relationship.

Both packs in a comparison use the current engine. Use a separate engine baseline to compare algorithm changes. During `compare`, preview-format counts are reported separately from semantic first-meaning changes (derived from entry JSON), so an intentional preview-layout migration does not flood first-meaning diffs with false positives.

## Heuristic Review Candidates and Expected False Positives

Structural invariants (JSON validity, exact single-TAB preview, alias bit matching `see`, non-empty shown senses, unbroken `see`/`also` redirects) and curated expectations are high-signal checks. Review candidates are triage heuristics where false positives are expected:

- **`circular`**: Flags short openings reusing the exact headword or formulaic derivative patterns (`the act of ...`, `one who ...`, `in a ... manner`). *Expected false positives*: transparent morphological derivatives (`clearly`, `regulation`, `compiler`).
- **`incomplete_heading`**: Flags trailing colons/semicolons/commas, umbrella heading phrases (`Senses ...`, `Interrogative senses`, `Used other than figuratively or idiomatically`), dangling intro connectors (`such as`, `e.g.`), or dangling headings with empty subsenses. *Expected false positives*: occasional unusual Wiktionary phrasing ending in a connector.
- **`just_redirect_variant`**: Flags non-alias entries opening with bare variant/form/inflection/synonym/clipping pointers without an accompanying definition. *Expected false positives*: intentional own-page entries for clippings, abbreviations filed as nouns, or forms with legitimate own meanings whose Wiktionary ordering starts with the inflection note.
- **`overly_technical_or_long`**: Flags opening glosses over 180 characters / 32 words, or specialist domain labels on general/high-rank non-technical words. *Expected false positives*: genuinely detailed core definitions (`water`, `life`, `DNA`) or entries whose primary encyclopedic definition carries a science tag (`light` -> physics, `plant` -> botany).
- **`inappropriate_opening`**: Flags vulgar/offensive/slur/derogatory or obsolete/archaic/dated/slang opening labels where neutral senses may belong first, plus explicit/grim terms in non-sensitive openings. *Expected false positives*: inherently vulgar or mildly pejorative headwords (`fuck`, `wanker`, `noob`, `klutz`, `mansplain`) whose primary meaning is itself labeled vulgar or derogatory.
- **`duplicate_or_gloss`**: Flags duplicate normalized glosses within one POS, duplicate POS/redirect targets, raw wiki/HTML artifacts (`Wikipedia`, `{{`, `[[`, URLs), and unbalanced parentheses. *Expected false positives*: rare typographical symbols or legitimate nested editorial notes.
- **`label_issue`**: Flags malformed label punctuation, duplicate tokens inside a label, or unstripped grammar noise (`countable`, `transitive or intransitive`).
