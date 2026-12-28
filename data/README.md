# The dictionary

`en.dictio` is one read-only file that both apps ship and read in place. `core/src/pack.rs` documents the format.

| Source | Used for | Licence |
| --- | --- | --- |
| English Wiktionary, extracted by [Wiktextract](https://github.com/tatuylonen/wiktextract) and published by [Kaikki](https://kaikki.org/dictionary/English/) | Meanings, examples, pronunciation, origins, related words | CC BY-SA 4.0 |
| [Open English WordNet 2025](https://en-word.net) | The Thesaurus section | CC BY 4.0 |
| [wordfreq 3.1.1](https://github.com/rspeer/wordfreq) | The order of suggestions | CC BY-SA 4.0 |

The built file is a derivative of Wiktionary, so it is licensed under CC BY-SA 4.0. That licence requires the file to be available to anyone who gets the app, without technical restrictions. The app's own code is separate work, under the MIT licence.

## Getting it

`scripts/fetch-pack.sh` verifies an existing `build/en.dictio` or installs a verified replacement. Until a new pack is published it rebuilds from the pinned source edition. A failed verification leaves the installed file untouched.

To build it yourself, run `scripts/build-pack.sh`. It fetches the inputs listed in `edition.env`, checks them, and writes the same file. It needs about 8 GB of memory.

## The app copy

The published file and its `PACK_SHA256` stay unchanged. Both mobile builds append the same two tables to a copy in their build directory. Together they add 4.75 MB in edition `2026-10-30.1`.

- The first table stores the opening definitions of about 8,200 common words together. Typing the first letter can otherwise require decompressing a separate block for each result. Ranking and pronunciation still come from the dictionary.
- The second groups words by ending, records which letters and letter pairs appear in each group of 128 headwords, and lists the most common spellings in rank order. A search like `*ology` checks groups of words with a shared ending. For a pattern like `*sh??ing`, the engine marks possible matches in a temporary bit set, then checks them in parallel against the spelling index. For `*mancy*`, the engine skips groups that lack a required pair and checks each candidate against the full pattern.

To reproduce the bundled resource from a verified download, run this at the repository root.

```sh
scripts/mobile-pack.sh build/mobile/en.dictio
scripts/check-quality.sh compare build/en.dictio build/mobile/en.dictio
```

The app copy begins with the complete original file. The build verifies the spelling table. The app checks each additional table on first use. Missing or damaged tables fall back to the original dictionary. No index is built on the phone.

To compare lookup times, run the same release binary against each file. The first-letter test opens a fresh dictionary for each letter of the alphabet. The operating system can still cache file pages. These measurements exclude the phone’s keyboard, layout and display.

```sh
cargo build --release --locked -p dictio-core --example try
target/release/examples/try build/en.dictio
target/release/examples/try build/mobile/en.dictio
```

## Changing the editorial rules

The rules are in `builder/src/edit.rs`: which meanings come first, which start folded, what counts as a mere form of another word. `builder/first.txt` names the opening meaning by hand for common words that Wiktionary starts with an old or narrow one. To see what a change does to particular words, without building the file:

```sh
cargo run --profile builder -p dictio-builder -- show ~/.cache/dictio/src run bank went
```

To search a built file from the terminal, or time lookups when no words are given:

```sh
cargo run --release --example try -p dictio-core -- build/en.dictio ephem "take o" '*ology'
```

## Making a new edition

1. Download the current English extract from Kaikki.
2. Run `dictio-builder distill <dump.jsonl> ~/.cache/dictio/src/words.jsonl`. This keeps only the fields the dictionary uses.
3. Record the input hashes and set `SOURCE_EDITION` to the release containing the source extract. For editorial-only revisions keep the previous source release. Set `EDITION` to the new identifier and `PACK_PUBLISHED=no`. Preserve the previous pack for comparison. Run `scripts/build-pack.sh`, record the SHA-256 and repeat with `scripts/build-pack.sh --verify`.
4. Check every entry in the file: `DICTIO_PACK=$PWD/build/en.dictio cargo test --release -p dictio-core -- --ignored`. Then run the iOS and Android tests, which look up real words in it.
5. Run `scripts/check-quality.sh compare old.dictio build/en.dictio --fail-on-regression`. Review added and missing words, changed answers, spelling order, sensitive labels, redirects and size. Confirm a Saved fixture from the previous edition reopens with every original spelling, including unavailable words.
6. Before distributing apps, publish `en.dictio` on the public `data-<edition>` release with CC BY-SA 4.0 attribution and the corresponding builder revision. Publish `words.jsonl.zst` for a new source edition. Verify a clean download before changing `PACK_PUBLISHED` to `yes`.

## Search answers

`builder/src/preview.rs` prepares the preview during the build. It follows short, unambiguous form chains and checks selected readings against their source senses. Shorter readings adapt the cited Wiktionary senses under the same licence. Full articles retain other meanings and usage labels. The tab-separated summary now pairs one part of speech or a form relationship with its explanation. The record layout is unchanged.

## What is left out

- Quotations from published works. Wiktionary quotes them under fair use, which does not carry over. Examples written by Wiktionary's editors are kept.
- Lists of translations, derived terms and cognates.
- Everything that is not English.
