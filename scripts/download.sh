#!/bin/sh
# Downloads one file from the dictionary release: download.sh <name> <to>
# Falls back to the GitHub CLI, which can also read a private repository.
set -eu
cd "$(dirname "$0")/.."
. data/edition.env
release=data-$EDITION
if [ "$1" = words.jsonl.zst ]; then release=data-$SOURCE_EDITION; fi
curl -fsSL -o "$2" "$RELEASES/$release/$1" 2>/dev/null ||
  gh release download "$release" --pattern "$1" --output "$2" --clobber
