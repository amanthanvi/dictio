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
