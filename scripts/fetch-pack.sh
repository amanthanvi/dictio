#!/bin/sh
# Downloads the built dictionary for the edition in data/edition.env.
set -eu
cd "$(dirname "$0")/.."
. data/edition.env
mkdir -p build
if [ -f build/en.dictio ] && echo "$PACK_SHA256  build/en.dictio" | shasum -a 256 -c - >/dev/null 2>&1; then
  echo "build/en.dictio is edition $EDITION"
  exit 0
fi
if [ "$PACK_PUBLISHED" = no ]; then
  echo "Building edition $EDITION from pinned sources."
  exec scripts/build-pack.sh --verify
fi
pack=$(mktemp build/en.dictio.XXXXXX)
trap 'rm -f "$pack"' EXIT
scripts/download.sh en.dictio "$pack"
echo "$PACK_SHA256  $pack" | shasum -a 256 -c - > /dev/null
mv "$pack" build/en.dictio
echo "build/en.dictio is edition $EDITION"
