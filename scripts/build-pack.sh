#!/bin/sh
# Builds build/en.dictio from its sources. See data/README.md.
# Pass --draft for a faster, larger file while changing the editorial rules.
set -eu
cd "$(dirname "$0")/.."
. data/edition.env
sources=${DICTIO_SOURCES:-$HOME/.cache/dictio/src}
mkdir -p build "$sources/oewn" "$sources/wordfreq"

matches() { # file, expected hash
  [ -f "$1" ] && [ "$(shasum -a 256 "$1" | cut -d' ' -f1)" = "$2" ]
}

# Runs a command that writes to "$part", then keeps the file if its hash is
# right. A bad or half-finished file from an earlier run is replaced.
obtain() { # file, expected hash, command...
  file=$1 hash=$2
  shift 2
  if matches "$file" "$hash"; then return; fi
  part=$file.part
  "$@"
  if ! matches "$part" "$hash"; then
    echo "error: $(basename "$file") does not have the hash in data/edition.env" >&2
    exit 1
  fi
  mv "$part" "$file"
}

words() { scripts/download.sh words.jsonl.zst "$part.zst" && zstd -q -f -d --rm "$part.zst" -o "$part"; }
oewn() { curl -fsSL -o "$part" "$OEWN_URL"; }
wordfreq() {
  curl -fsSL -o "$part.whl" "$WORDFREQ_URL"
  unzip -p "$part.whl" wordfreq/data/large_en.msgpack.gz > "$part"
  rm "$part.whl"
}

obtain "$sources/words.jsonl" "$WORDS_SHA256" words
obtain "$sources/oewn/oewn-2025.xml.gz" "$OEWN_SHA256" oewn
obtain "$sources/wordfreq/large_en.msgpack.gz" "$WORDFREQ_SHA256" wordfreq

verify=no
if [ "${1:-}" = --verify ]; then verify=yes; shift; fi
pack=$(mktemp build/en.dictio.XXXXXX)
trap 'rm -f "$pack"' EXIT
cargo run --locked --profile builder -p dictio-builder -- build "$sources" "$EDITION" "$pack" "$@"
if [ "$verify" = yes ]; then
  echo "$PACK_SHA256  $pack" | shasum -a 256 -c - >/dev/null
fi
mv "$pack" build/en.dictio
shasum -a 256 build/en.dictio
