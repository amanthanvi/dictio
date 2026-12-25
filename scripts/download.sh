#!/bin/sh
# Downloads one file from the dictionary release: download.sh <name> <to>
# Falls back to the GitHub CLI, which can also read a private repository.
set -eu
cd "$(dirname "$0")/.."
. data/edition.env
curl -fsSL -o "$2" "$RELEASES/data-$EDITION/$1" 2>/dev/null ||
  gh release download "data-$EDITION" --pattern "$1" --output "$2" --clobber
